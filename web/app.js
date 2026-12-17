'use strict'

const $ = selector => document.querySelector(selector)
const content = $('#content')
const dialog = $('dialog')
const pages = {overview: 'Overview', topics: 'Topics', groups: 'Consumer groups', messages: 'Messages'}
const esc = value => String(value).replace(/[&<>"']/g, c =>
  ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'}[c]))
const num = n => n == null ? '—' : n.toLocaleString()
const total = values => values.length && values.every(v => v != null) ? values.reduce((a,b) => a+b, 0) : null
const badge = (text, tone = 'ok') => `<span class="badge ${tone}">${esc(text)}</span>`
const empty = text => `<div class="empty">${esc(text)}</div>`
const active = p => p.leader >= 0 && p.high != null
const synced = p => active(p) && p.isr.length === p.replicas.length
const topicStatus = parts => !parts.every(active) ? badge('Unavailable','warn')
  : parts.every(synced) ? badge('In sync') : badge('Under-replicated','warn')
const groupStatus = g => badge(g.state || 'Unknown', g.state === 'Stable' ? 'ok' : 'warn')
const lag = commits => total(commits.map(c => c.lag))
const messageLink = (name, id) => '#messages?' + new URLSearchParams({topic:name, ...(id == null ? {} : {partition:id})})
const table = (labels, rows) => `<div class="scroll"><table><thead><tr>${labels.map(l => `<th>${l}</th>`).join('')}</tr></thead>
  <tbody>${rows.join('')}</tbody></table></div>`
let cluster, page, topic, batch, updated, pendingCluster, timer, request = 0
let interval = 30
const params = () => new URLSearchParams(location.hash.split('?')[1])

async function get(payload) {
  const reply = await window.webkit.messageHandlers.kafka.postMessage(payload)
  const data = JSON.parse(reply)
  if (data.error) throw new Error(data.error)
  return data
}

function topicOptions() {
  return cluster.topics.map(t => `<option ${t === topic ? 'selected' : ''}>${esc(t.name)}</option>`).join('')
}

function actions() {
  const timestamp = page === 'messages' ? currentBatch()?.updated : updated
  const time = timestamp ? `<span class="updated">Updated ${timestamp.toLocaleTimeString()}</span>` : ''
  const refresh = `<div class="refresh"><button title="Refresh now" aria-label="Refresh now" id="reload">${icon('refresh',16)}</button>
    <select aria-label="Auto-refresh" title="Auto-refresh" id="interval">
      ${[0,10,30,60].map(s => `<option value="${s}" ${interval === s ? 'selected' : ''}>${s ? s+'s' : 'Off'}</option>`).join('')}
    </select></div>`
  $('#actions').innerHTML = time + refresh + (page === 'messages' || !topic ? '' :
    `<a class="primary" href="${messageLink(topic.name)}">${icon('messages',17)}Browse messages</a>`)
  $('#reload').onclick = () => load(true)
  $('#interval').onchange = e => { interval = Number(e.target.value); schedule() }
}

function overview() {
  const previous = $('#map-group')?.value
  const parts = cluster.topics.flatMap(t => t.partitions)
  const commits = cluster.groups.flatMap(g => g.commits)
  const healthy = parts.filter(synced).length
  const kpi = (id,label,value,note,href) => `<a class="panel metric" href="${href}">
    <span class="symbol ${id}">${icon(id,21)}</span><div><span>${label}</span>
    <strong>${num(value)}</strong><small>${note}</small></div></a>`
  const cards = `<div class="metrics">
    ${kpi('brokers','Brokers',cluster.brokers.length,'View broker details','#brokers')}
    ${kpi('topics','Topics',cluster.topics.length,`${num(parts.length)} partitions`,'#topics')}
    ${kpi('partitions','In-sync partitions',healthy,`of ${parts.length} partitions`,'#topics')}
    ${kpi('lag','Consumer lag',lag(commits),`${commits.length} committed ${commits.length === 1 ? 'offset' : 'offsets'}`,'#groups')}
  </div>`
  content.innerHTML = cards + (topic ? mapPanel() : empty('No user topics found.')) + groupsPanel(true)
  if ($('#map-topic')) $('#map-topic').onchange = e => {
    topic = cluster.topics.find(t => t.name === e.target.value)
    overview()
    actions()
  }
  if ($('#map-group')) $('#map-group').onchange = e => drawMap(e.target.value)
  if (topic) {
    const selector = $('#map-group')
    if (selector && [...selector.options].some(o => o.value === previous)) selector.value = previous
    drawMap(selector?.value)
  }
}

function forTopic(group) {
  return group.commits.filter(c => c.topic === topic.name)
}

function mapPanel() {
  const groups = cluster.groups.filter(g => forTopic(g).length)
  return `<section class="panel"><div class="panel-head"><h2>Partition map</h2>
    <div class="legend"><span>Committed</span><span>No commit</span></div></div>
    <div class="map-scroll"><div class="map">
      <div class="node">
        <div class="node-title"><span class="symbol topics">${icon('topics')}</span>Topic</div>
        ${cluster.topics.length > 1 ? `<select id="map-topic" aria-label="Map topic">${topicOptions()}</select>`
          : `<a class="node-name" href="#topics?${new URLSearchParams({topic:topic.name})}">${esc(topic.name)}</a>`}
        <div class="node-info">${topicStatus(topic.partitions)} ${topic.partitions.length} partitions</div>
      </div>
      <div class="lines" id="left-lines"></div><div class="lanes"></div><div class="lines" id="right-lines"></div>
      <div class="node">
        <div class="node-title"><span class="symbol groups">${icon('groups')}</span>Consumer group</div>
        ${groups.length > 1 ? `<select id="map-group" aria-label="Map group">${groups.map(g => `<option>${esc(g.name)}</option>`).join('')}</select>`
          : groups.length ? `<a class="node-name" href="#groups">${esc(groups[0].name)}</a>` : '<strong>No commits</strong>'}
        <div class="node-info" id="group-info"></div>
      </div>
    </div></div></section>`
}

function drawMap(groupName) {
  const group = cluster.groups.find(g => groupName ? g.name === groupName : forTopic(g).length)
  const commits = group ? forTopic(group) : []
  $('#group-info').innerHTML = group ? `${groupStatus(group)} ${num(lag(commits))} lag` : 'For this topic'
  const parts = topic.partitions
  const paths = [], links = []
  $('.lanes').innerHTML = parts.map((p,i) => {
    const commit = commits.find(c => c.partition === p.id)
    const y = 100 * (i + .5) / parts.length
    const path = `<path class="${commit ? 'connected' : ''}" d="M0 50 C46 50 54 ${y} 100 ${y}"/>`
    paths.push(path)
    if (commit) links.push(path)
    const title = `Browse partition ${p.id} · ${commit ? 'Committed '+num(commit.current)+' · Lag '+num(commit.lag) : 'No committed offset'}`
    return `<a href="${messageLink(topic.name,p.id)}" class="lane ${commit ? 'committed' : ''}" title="${title}">
      <b>P${p.id}</b><span>End ${num(p.high)}</span>${icon('next',13)}</a>`
  }).join('')
  const lines = paths => `<svg viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true">${paths.join('')}</svg>`
  $('#left-lines').innerHTML = lines(paths)
  $('#right-lines').innerHTML = lines(links)
}

function groupsPanel(compact = false, filter = '') {
  const groups = cluster.groups.filter(g => g.name.toLowerCase().includes(filter))
  const rows = groups.map(g => `<tr>
    <td><button class="name" data-group="${cluster.groups.indexOf(g)}">${icon('groups')} ${esc(g.name)}</button></td>
    <td>${groupStatus(g)}</td><td>${num(g.members)}</td><td>${num(g.commits.length)}</td>
    <td>${num(lag(g.commits))}</td><td><button class="link" data-group="${cluster.groups.indexOf(g)}">View offsets ${icon('next',14)}</button></td></tr>`)
  return `<section class="panel"><div class="panel-head"><h2>Consumer groups <span class="count">${groups.length}</span></h2>
    ${compact ? '<a href="#groups" class="link">View all '+icon('arrow',15)+'</a>' : ''}</div>
    ${rows.length ? table(['Group ID','State','Members','Committed offsets','Total lag',''],rows) : empty('No consumer groups found.')}</section>`
}

function groupDetail(g) {
  const rows = []
  for (const t of cluster.topics) {
    const commits = g.commits.filter(c => c.topic === t.name)
    if (!commits.length) continue
    for (const p of t.partitions) {
      const c = commits.find(c => c.partition === p.id)
      rows.push(`<tr><td>${esc(t.name)}</td><td>${p.id}</td><td>${num(c?.current)}</td>
      <td>${num(p.high)}</td><td>${num(c?.lag)}</td></tr>`)
    }
  }
  detail(g.name, `<p>${groupStatus(g)} · ${num(g.members)} members · ${esc(g.protocol || 'No assignment strategy')}</p>
    ${rows.length ? table(['Topic','Partition','Committed','End','Lag'],rows) + '<p>— indicates no committed offset or unavailable data. Total lag includes only known commits.</p>' : empty('No committed offsets on visible topics.')}`)
}

function topicsPanel(filter) {
  const topics = cluster.topics.filter(t => t.name.toLowerCase().includes(filter))
  const expanded = new Map([...content.querySelectorAll('details')].map(d => [d.dataset.topic, d.open]))
  const isOpen = t => topics.length === 1 || (expanded.get(t.name) ?? (t === topic))
  return topics.map(t => `<details class="panel" data-topic="${esc(t.name)}" ${isOpen(t) ? 'open' : ''}>
    <summary><span class="name">${icon('next',15)}${icon('topics')}${esc(t.name)}</span> ${topicStatus(t.partitions)}</summary>
    ${table(['Partition','Leader','Replicas','In sync','Start offset','End offset',''], t.partitions.map(p => `<tr>
      <td>${p.id}</td><td>${p.leader === -1 ? '—' : p.leader}</td><td>${p.replicas.join(', ')}</td>
      <td>${p.isr.join(', ')}</td><td>${num(p.low)}</td><td>${num(p.high)}</td>
      <td><a class="link" href="${messageLink(t.name,p.id)}">Messages ${icon('next',14)}</a></td></tr>`))}
  </details>`).join('') || empty('No matching topics.')
}

function filterable(render, placeholder) {
  if (!$('#results')) content.innerHTML = `<label class="search">${icon('search')}<input type="search" placeholder="${placeholder}"></label><div id="results"></div>`
  const input = $('.search input')
  input.oninput = () => $('#results').innerHTML = render(input.value.toLowerCase())
  input.oninput()
}

function messageRequest() {
  const query = params()
  return {
    command: 'messages', topic: query.get('topic') ?? topic?.name,
    partition: query.has('partition') ? Number(query.get('partition')) : null,
    offset: query.has('offset') ? Number(query.get('offset')) : null
  }
}

function currentBatch() {
  if (!batch || !topic) return null
  const {topic:name, partition, offset} = messageRequest()
  if (name !== topic.name || partition != null && !topic.partitions.some(p => p.id === partition)) return null
  return batch.topic === name && batch.partition === partition && batch.offset === offset ? batch : null
}

function messageControls() {
  if (!topic) { content.innerHTML = empty('No user topics found.'); return }
  const query = params()
  const id = query.get('partition')
  const offset = query.get('offset')
  const existing = $('form.controls')
  if (!existing) content.innerHTML = `<form class="panel controls"></form>
    <section class="panel"><div class="panel-head"><h2>Messages <span class="count"></span></h2>
    <label class="search">${icon('search')}<input type="search" placeholder="Search keys and values"></label></div>
    <div id="results"></div><footer>Up to 50 records · ${offset == null ? 'Latest offsets' : 'From offset ' + esc(offset)} · Search covers loaded records only</footer></section>`
  if (!existing || !currentBatch()) messageResults(true)
  const form = $('form.controls')
  if (form.dataset.edited || form.contains(document.activeElement)) return
  form.innerHTML = `
    <label>Topic<select name="topic">${topicOptions()}</select></label>
    <label>Partition<select name="partition"><option value="">All partitions</option>
      ${topic.partitions.map(p => `<option value="${p.id}" ${String(p.id) === id ? 'selected' : ''}>Partition ${p.id}</option>`).join('')}</select></label>
    <label>Start offset<input type="number" min="0" name="offset" value="${esc(offset ?? '')}" placeholder="Latest" ${id == null ? 'disabled' : ''}></label>
    <button class="primary">Fetch messages</button>`
  const select = form.elements.partition
  const input = form.elements.offset
  form.elements.topic.onchange = () => {
    const target = cluster.topics.find(t => t.name === form.elements.topic.value)
    if (!target) return
    select.innerHTML = '<option value="">All partitions</option>' + target.partitions.map(p => `<option value="${p.id}">Partition ${p.id}</option>`).join('')
    select.onchange()
  }
  select.onchange = () => { input.disabled = !select.value; input.value = '' }
  form.oninput = () => { form.dataset.edited = 'yes' }
  form.onsubmit = e => {
    e.preventDefault()
    const url = messageLink(form.elements.topic.value, select.value || null) + (input.value ? '&offset='+encodeURIComponent(input.value) : '')
    if (url === location.hash) { delete form.dataset.edited; load(true) }
    else location.hash = url
  }
}

function messageResults(loading) {
  const records = currentBatch()?.records
  const search = $('.search input')
  $('.count').textContent = records?.length ?? '—'
  if (!records) {
    search.oninput = null
    $('#results').innerHTML = empty(loading ? 'Loading messages…' : 'Could not load messages.')
    return
  }
  search.oninput = () => {
    const filter = search.value.toLowerCase()
    const rows = records.flatMap((m,i) => {
      if (!`${m.key ?? ''} ${m.value ?? ''}`.toLowerCase().includes(filter)) return []
      return [`<tr data-message="${i}"><td><button data-message="${i}" class="link">${num(m.offset)}</button></td>
        <td>${m.partition}</td><td>${timestamp(m)}</td><td class="clip">${esc(m.key ?? '—')}</td>
        <td class="clip mono">${esc(m.value ?? 'null')}</td><td>${icon('next',15)}</td></tr>`]
    })
    $('#results').innerHTML = rows.length ? table(['Offset','Partition','Timestamp','Key','Value',''],rows) :
      empty(records.length ? 'No matching messages.' : 'No messages in this range.')
  }
  search.oninput()
}

function timestamp(m) {
  return m.time == null ? '—' : new Date(m.time).toLocaleString()
}

function messageDetail(m) {
  let value = m.value ?? 'null'
  try { value = JSON.stringify(JSON.parse(value),null,2) } catch {}
  detail(`Partition ${m.partition} · Offset ${m.offset}`, `<p>${esc(topic.name)} · ${timestamp(m)} · ${num(m.bytes)} bytes</p>
    <h3>Key</h3><pre>${esc(m.key ?? 'null')}</pre><h3>Value <button class="link" id="copy">${icon('copy',14)} Copy</button></h3>
    <pre>${esc(value)}</pre><h3>Headers</h3><pre>${m.headers.length ? esc(JSON.stringify(m.headers,null,2)) : 'No headers'}</pre>`)
  $('#copy').onclick = async e => {
    const button = e.currentTarget
    try { await navigator.clipboard.writeText(m.value ?? 'null'); button.textContent = 'Copied' }
    catch { button.textContent = 'Clipboard unavailable' }
  }
}

function detail(title, html) {
  dialog.innerHTML = `<div class="panel-head"><h2 id="detail-title">${esc(title)}</h2>
    <button aria-label="Close">${icon('close')}</button></div><div class="detail">${html}</div>`
  $('dialog button').onclick = () => dialog.close()
  dialog.showModal()
}

content.onclick = e => {
  const target = e.target.closest('[data-message],[data-group]')
  if (!target) return
  if (target.dataset.group != null) groupDetail(cluster.groups[target.dataset.group])
  else messageDetail(batch.records[target.dataset.message])
}

function schedule() {
  clearTimeout(timer)
  if (interval) timer = setTimeout(() => {
    if (document.hidden || dialog.open || connections.open || $('form[data-edited]') || content.contains(document.activeElement) && document.activeElement.matches('select,input')) schedule()
    else load(true)
  }, interval * 1000)
}

function renderCluster(selected) {
  topic = cluster.topics.find(t => t.name === selected) || cluster.topics[0]
  $('#notice').textContent = cluster.warnings.join(' · ')
  switch (page) {
    case 'overview': overview(); break
    case 'groups': filterable(f => groupsPanel(false,f),'Search consumer groups'); break
    case 'topics': filterable(topicsPanel,'Search topics'); break
    case 'brokers':
      content.innerHTML = '<section class="panel">' + table(['Broker ID','Host','Port','Leaders'],
        cluster.brokers.map(b => `<tr><td>${b.id}</td><td>${esc(b.host)}</td><td>${b.port}</td>
        <td>${cluster.topics.flatMap(t => t.partitions).filter(p => p.leader === b.id).length}</td></tr>`)) + '</section>'
      break
    case 'messages': messageControls(); break
  }
}

async function load(refresh = false) {
  const current = ++request
  clearTimeout(timer)
  const selected = params().get('topic')
  if (!refresh) {
    page = location.hash.slice(1).split('?')[0] || 'overview'
    if (![...Object.keys(pages),'brokers'].includes(page)) page = 'overview'
    const title = page === 'overview' ? 'Cluster overview' : pages[page] || 'Brokers'
    document.title = title + ' · Relay'
    $('h1').textContent = title
    $('nav').innerHTML = Object.entries(pages).map(([id,label]) => `<a href="#${id}" ${page === id ? 'aria-current="page"' : ''}>${icon(id,17)}${label}</a>`).join('')
    dialog.close()
    content.replaceChildren()
    if (cluster) {
      renderCluster(selected)
      actions()
    } else {
      content.innerHTML = empty('Loading…')
      $('#actions').innerHTML = ''
      $('#notice').textContent = ''
    }
  }
  $('#reload')?.classList.add('loading')
  try {
    // The Kafka worker is serial. Rapid navigation can share one snapshot.
    pendingCluster ??= get({command:'cluster'})
    const next = await pendingCluster
    if (current !== request) return
    pendingCluster = null
    cluster = next
    cluster.topics.sort((a,b) => a.name.localeCompare(b.name))
    for (const t of cluster.topics) t.partitions.sort((a,b) => a.id - b.id)
    $('#cluster').innerHTML = icon('cluster',15) + esc(cluster.name)
    $('#connection').innerHTML = badge('Connected')
    updated = new Date()
    renderCluster(selected || topic?.name)
    if (page === 'messages') {
      if (selected != null && selected !== topic?.name) throw new Error('Topic unavailable')
      if (topic) {
        const payload = messageRequest()
        const records = await get(payload)
        if (current !== request) return
        batch = {...payload, records, updated:new Date()}
        messageResults(false)
      }
    }
  } catch (error) {
    if (current !== request) return
    $('#notice').textContent = error.message || String(error)
    $('#connection').innerHTML = badge('Read failed','warn')
    if (!cluster) content.innerHTML = empty('Could not load cluster data. Check your connection in Connections.')
    else if (page === 'messages' && topic && !currentBatch()) messageResults(false)
  } finally {
    if (current === request) {
      pendingCluster = null
      actions()
      schedule()
    }
  }
}

window.onhashchange = () => load()
window.addEventListener('keydown', e => {
  if (!connections.open && e.metaKey && e.key === 'r') { e.preventDefault(); load(true) }
})
load()
