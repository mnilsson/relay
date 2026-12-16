mod kafka;

use kafka::Cluster;
use serde::Deserialize;
use serde_json::{Value, json};
use std::io::{self, BufRead, Write};

type Result<T> = std::result::Result<T, Box<dyn std::error::Error + Send + Sync>>;

#[derive(Deserialize)]
#[serde(tag = "command", rename_all = "lowercase")]
enum Request {
    Cluster,
    Messages {
        topic: String,
        partition: Option<i32>,
        offset: Option<i64>,
    },
}

fn handle(cluster: &Cluster, line: &str) -> Result<Value> {
    match serde_json::from_str(line)? {
        Request::Cluster => cluster.snapshot(),
        Request::Messages {
            topic,
            partition,
            offset,
        } => cluster.messages(&topic, partition, offset),
    }
}

fn main() -> Result<()> {
    // The desktop process sends the config once, then one JSON request per line.
    let mut lines = io::stdin().lock().lines();
    let config = lines.next().ok_or("Missing Kafka configuration")??;
    let cluster: Cluster = serde_json::from_str(&config)?;
    let mut out = io::stdout().lock();
    for line in lines {
        let response =
            handle(&cluster, &line?).unwrap_or_else(|err| json!({"error": err.to_string()}));
        writeln!(out, "{response}")?;
        out.flush()?;
    }
    Ok(())
}
