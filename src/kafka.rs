use crate::Result;
use rdkafka::{
    ClientConfig, Message, Offset, TopicPartitionList,
    consumer::{BaseConsumer, Consumer},
    error::KafkaError,
    message::Headers,
};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    time::{Duration, Instant},
};

const TIMEOUT: Duration = Duration::from_secs(5);
const PAGE: i64 = 50;

#[derive(Deserialize)]
pub struct Cluster {
    pub name: String,
    kafka: HashMap<String, String>,
}

impl Cluster {
    fn consumer(&self, group: &str) -> Result<BaseConsumer> {
        let mut config = ClientConfig::new();
        for (key, value) in &self.kafka {
            config.set(key, value);
        }
        // Offset queries need the real group ID. Never subscribe or commit as that group.
        config
            .set("group.id", group)
            .set("enable.auto.commit", "false")
            .set("enable.auto.offset.store", "false")
            .set("allow.auto.create.topics", "false")
            .set("enable.partition.eof", "true")
            .set("isolation.level", "read_committed")
            .set("auto.offset.reset", "error");
        Ok(config.create()?)
    }

    pub fn snapshot(&self) -> Result<Value> {
        let reader = self.consumer("relay-reader")?;
        let metadata = reader.fetch_metadata(None, TIMEOUT)?;
        let brokers: Vec<_> = metadata
            .brokers()
            .iter()
            .map(|b| {
                json!({
                    "id": b.id(), "host": b.host(), "port": b.port()
                })
            })
            .collect();
        let mut topics = Vec::new();
        let mut partitions = TopicPartitionList::new();
        let mut ends = HashMap::new();
        let mut warnings = Vec::new();
        for topic in metadata
            .topics()
            .iter()
            .filter(|t| !t.name().starts_with("__"))
        {
            let name = topic.name();
            if let Some(err) = topic.error() {
                warnings.push(format!("{name}: {err:?}"));
                continue;
            }
            let mut parts = Vec::new();
            for p in topic.partitions() {
                let id = p.id();
                partitions.add_partition(name, id);
                let mut low = None;
                let mut high = None;
                if p.leader() >= 0 && p.error().is_none() {
                    match reader.fetch_watermarks(name, id, TIMEOUT) {
                        Ok((start, end)) => {
                            low = Some(start);
                            high = Some(end);
                            ends.insert((name, id), end);
                        }
                        Err(err) => warnings.push(format!("{name} [{id}]: {err}")),
                    }
                }
                parts.push(json!({
                    "id": id, "leader": p.leader(), "replicas": p.replicas(),
                    "isr": p.isr(), "low": low, "high": high
                }));
            }
            topics.push(json!({"name": name, "partitions": parts}));
        }
        let mut groups = Vec::new();
        match reader.fetch_group_list(None, TIMEOUT) {
            Ok(list) => {
                for group in list.groups() {
                    let name = group.name();
                    let commits = self
                        .commits(name, &partitions, &ends)
                        .unwrap_or_else(|err| {
                            warnings.push(format!("{name}: {err}"));
                            Vec::new()
                        });
                    groups.push(json!({
                        "name": name, "state": group.state(), "members": group.members().len(),
                        "protocol": group.protocol(), "commits": commits
                    }));
                }
            }
            Err(err) => warnings.push(format!("Consumer groups: {err}")),
        }
        Ok(json!({
            "name": self.name, "brokers": brokers, "topics": topics,
            "groups": groups, "warnings": warnings
        }))
    }

    fn commits(
        &self,
        group: &str,
        partitions: &TopicPartitionList,
        ends: &HashMap<(&str, i32), i64>,
    ) -> Result<Vec<Value>> {
        let mut commits = Vec::new();
        if partitions.count() == 0 {
            return Ok(commits);
        }
        let offsets = self
            .consumer(group)?
            .committed_offsets(partitions.clone(), TIMEOUT)?;
        for part in offsets.elements() {
            part.error()?;
            if let Offset::Offset(current) = part.offset() {
                let key = (part.topic(), part.partition());
                let end = ends.get(&key);
                commits.push(json!({
                    "topic": key.0, "partition": key.1, "current": current,
                    "end": end, "lag": end.map(|&value| (value - current).max(0))
                }));
            }
        }
        Ok(commits)
    }

    pub fn messages(
        &self,
        name: &str,
        partition: Option<i32>,
        offset: Option<i64>,
    ) -> Result<Value> {
        if offset.is_some() && partition.is_none() {
            return Err("Select one partition to read from an offset".into());
        }
        let reader = self.consumer("relay-reader")?;
        let metadata = reader.fetch_metadata(None, TIMEOUT)?;
        let topic = metadata
            .topics()
            .iter()
            .find(|t| t.name() == name && !name.starts_with("__"))
            .ok_or("Topic unavailable")?;
        let mut assignment = TopicPartitionList::new();
        let mut pending = HashMap::new();
        let mut records = Vec::new();
        for p in topic.partitions() {
            let id = p.id();
            if partition.is_some_and(|selected| selected != id) {
                continue;
            }
            let (low, high) = reader.fetch_watermarks(name, id, TIMEOUT)?;
            let (start, stop) = window(low, high, offset)?;
            if start < stop {
                assignment.add_partition_offset(name, id, Offset::Offset(start))?;
                pending.insert(id, stop);
            }
        }
        if partition.is_some_and(|id| !topic.partitions().iter().any(|p| p.id() == id)) {
            return Err("Unknown partition".into());
        }
        if !pending.is_empty() {
            reader.assign(&assignment)?;
        }
        let deadline = Instant::now() + TIMEOUT;
        while !pending.is_empty() && Instant::now() < deadline {
            match reader.poll(Duration::from_millis(200)) {
                None => continue,
                Some(Err(KafkaError::PartitionEOF(id))) => {
                    pending.remove(&id);
                }
                Some(Err(e)) => return Err(e.into()),
                Some(Ok(m)) => {
                    let id = m.partition();
                    let Some(&stop) = pending.get(&id) else {
                        continue;
                    };
                    if m.offset() + 1 >= stop {
                        pending.remove(&id);
                    }
                    if m.offset() >= stop {
                        continue;
                    }
                    let headers: Vec<_> = m
                        .headers()
                        .into_iter()
                        .flat_map(|h| h.iter())
                        .map(|h| json!([h.key, display(h.value)]))
                        .collect();
                    records.push(json!({
                        "partition": id, "offset": m.offset(), "time": m.timestamp().to_millis(),
                        "key": display(m.key()), "value": display(m.payload()), "headers": headers,
                        "bytes": m.payload().map_or(0, |p| p.len())
                    }));
                }
            }
        }
        if !pending.is_empty() {
            return Err("Message read timed out. Try a single partition.".into());
        }
        if partition.is_none() {
            records.sort_by_key(|r| std::cmp::Reverse(r["time"].as_i64()));
        } else if offset.is_none() {
            records.reverse();
        }
        records.truncate(PAGE as usize);
        Ok(json!(records))
    }
}

fn window(low: i64, high: i64, offset: Option<i64>) -> Result<(i64, i64)> {
    let start = offset.unwrap_or_else(|| low.max(high - PAGE));
    if !(low..=high).contains(&start) {
        return Err(format!("Offset must be between {low} and {high}").into());
    }
    Ok((start, high.min(start.saturating_add(PAGE))))
}

fn display(bytes: Option<&[u8]>) -> Option<String> {
    let bytes = bytes?;
    let limit = 32 * 1024;
    let mut text = match std::str::from_utf8(bytes) {
        Ok(s) => s[..s.floor_char_boundary(limit.min(s.len()))].to_owned(),
        Err(_) => format!(
            "0x{}",
            bytes
                .iter()
                .take(limit)
                .map(|b| format!("{b:02x}"))
                .collect::<String>()
        ),
    };
    if bytes.len() > limit {
        text.push_str("… [truncated]");
    }
    Some(text)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_only_retained_offsets_within_a_page() {
        assert_eq!(window(30, 30, None).unwrap(), (30, 30));
        assert_eq!(window(30, 50, None).unwrap(), (30, 50));
        assert_eq!(window(30, 200, None).unwrap(), (150, 200));
        assert_eq!(window(30, 200, Some(40)).unwrap(), (40, 90));
        assert!(window(30, 200, Some(29)).is_err());
    }

    #[test]
    fn distinguishes_tombstones_empty_strings_and_binary() {
        assert_eq!(display(None), None);
        assert_eq!(display(Some(b"")).as_deref(), Some(""));
        assert_eq!(display(Some(&[0xff, 0x00])).as_deref(), Some("0xff00"));
    }
}
