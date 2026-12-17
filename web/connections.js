'use strict'

const connections = $('#connections')
const profile = $('#profile')
const fields = profile.elements
const feedback = $('#feedback')
const nightlies = $('#include-nightlies')
const settingsRequest = body => window.webkit.messageHandlers.kafka.postMessage(body)
let profiles, selected, revision = 0

$('#manage').innerHTML = icon('cluster',16) + 'Connections'
$('#manage').onclick = openConnections
$('#close-settings').innerHTML = icon('close')
$('#close-settings').onclick = () => connections.close()
connections.onclose = () => {
  revision++
  profile.reset()
  $('#properties').replaceChildren()
  profiles = []
}

async function openConnections() {
  if (connections.open) return
  dialog.close()
  const settings = await settingsRequest({command:'settings'})
  profiles = settings.profiles
  nightlies.checked = settings.includeNightlies
  editProfile(profiles.length ? 0 : -1)
  connections.showModal()
  fields.label.focus()
}

nightlies.onchange = async () => {
  nightlies.disabled = true
  try {
    await settingsRequest({command:'setIncludeNightlies', enabled:nightlies.checked})
  } catch (error) {
    nightlies.checked = !nightlies.checked
    showFeedback(error.message || String(error))
  } finally {
    nightlies.disabled = false
  }
}

function updateFields() {
  const docker = fields.route.value === 'docker'
  $('#network-field').hidden = !docker
  fields.network.required = docker
  const sasl = fields.protocol.value.startsWith('SASL')
  $('#auth-fields').hidden = !sasl
  fields.username.required = fields.password.required = sasl
}

function clearFeedback() {
  revision++
  feedback.textContent = ''
  $('#test-profile').disabled = false
  $('#delete-profile').textContent = 'Remove'
}

function showFeedback(text, success = false) {
  feedback.textContent = text
  feedback.className = success ? 'success' : ''
}

function addProperty(key = '', value = '') {
  const row = document.createElement('div')
  row.className = 'property'
  row.innerHTML = `<input required aria-label="Property name" placeholder="Property" spellcheck="false">
    <input aria-label="Property value" placeholder="Value" spellcheck="false">
    <button type="button" aria-label="Remove property">${icon('close',16)}</button>`
  const [name, input, remove] = row.children
  name.value = key
  input.value = value
  name.oninput = () => { input.type = /password|secret|token/i.test(name.value) ? 'password' : 'text' }
  name.oninput()
  remove.onclick = () => { row.remove(); clearFeedback() }
  $('#properties').append(row)
  return name
}

function editProfile(index) {
  selected = index
  clearFeedback()
  const current = profiles[index]
  $('#profiles').innerHTML = profiles.map((p,i) => `<button type="button" aria-pressed="${i === index}">
    ${icon('cluster',16)}<span>${esc(p.name)}${i === 0 ? '<small>Active</small>' : ''}</span></button>`).join('')
  $('#profiles').querySelectorAll('button').forEach((button,i) => button.onclick = () => editProfile(i))
  $('#delete-profile').hidden = index <= 0
  $('#connect').textContent = index === 0 ? 'Save & reconnect' : current ? 'Connect' : 'Save & connect'
  const kafka = {...current?.kafka}
  function take(key, fallback = '') {
    const value = kafka[key] ?? fallback
    delete kafka[key]
    return value
  }
  fields.label.value = current?.name || ''
  fields.brokers.value = take('bootstrap.servers')
  fields.route.value = current?.dockerNetwork ? 'docker' : 'mac'
  fields.network.value = current?.dockerNetwork || ''
  fields.protocol.value = take('security.protocol','PLAINTEXT').toUpperCase()
  fields.mechanism.value = take('sasl.mechanism',take('sasl.mechanisms','SCRAM-SHA-512'))
  fields.username.value = take('sasl.username')
  fields.password.value = take('sasl.password')
  $('#properties').replaceChildren()
  $('#advanced').open = Object.keys(kafka).length > 0
  for (const [key,value] of Object.entries(kafka)) addProperty(key,value)
  updateFields()
}

function readProfile() {
  const name = fields.label.value.trim()
  const brokers = fields.brokers.value.split(',').map(s => s.trim())
  if (!name || brokers.some(b => !b || /\s/.test(b))) throw new Error('Enter a connection name and valid broker addresses.')
  if (profiles.some((p,i) => i !== selected && p.name.toLowerCase() === name.toLowerCase())) {
    throw new Error('Choose a unique connection name.')
  }
  const kafka = {'bootstrap.servers': brokers.join(','), 'security.protocol': fields.protocol.value}
  const result = {name,kafka}
  if (fields.route.value === 'docker') {
    result.dockerNetwork = fields.network.value.trim()
    if (!result.dockerNetwork) throw new Error('Enter a Docker network name.')
  }
  if (fields.protocol.value.startsWith('SASL')) {
    kafka['sasl.mechanism'] = fields.mechanism.value
    kafka['sasl.username'] = fields.username.value
    kafka['sasl.password'] = fields.password.value
  }
  for (const row of document.querySelectorAll('.property')) {
    const key = row.children[0].value.trim()
    if (!key || key in kafka || key === 'sasl.mechanisms') throw new Error('Each property needs a unique name.')
    kafka[key] = row.children[1].value
  }
  return result
}

$('#new-profile').onclick = () => { editProfile(-1); fields.label.focus() }
$('#add-property').onclick = () => { clearFeedback(); addProperty().focus() }
profile.oninput = () => {
  clearFeedback()
  updateFields()
  $('#connect').textContent = selected === 0 ? 'Save & reconnect' : 'Save & connect'
}

$('#test-profile').onclick = async () => {
  if (!profile.reportValidity()) return
  const id = ++revision
  $('#test-profile').disabled = true
  showFeedback('Testing connection…')
  try {
    const result = await get({command:'test', profile:readProfile()})
    const count = (list,noun) => list.length + ' ' + noun + (list.length === 1 ? '' : 's')
    if (id === revision) showFeedback(`Connected · ${count(result.brokers,'broker')} · ${count(result.topics,'topic')}`,true)
  } catch (error) {
    if (id === revision) showFeedback(error.message || String(error))
  } finally {
    if (id === revision) $('#test-profile').disabled = false
  }
}

$('#delete-profile').onclick = async e => {
  if (selected <= 0) return
  if (e.currentTarget.textContent === 'Remove') {
    e.currentTarget.textContent = 'Confirm removal'
    showFeedback('Remove this saved connection from Relay?')
    return
  }
  try {
    const remaining = profiles.filter((_,i) => i !== selected)
    await settingsRequest({command:'save', profiles:remaining})
    profiles = remaining
    editProfile(0)
  } catch (error) { showFeedback(error.message || String(error)) }
}

profile.onsubmit = async e => {
  e.preventDefault()
  try {
    const next = readProfile()
    await settingsRequest({command:'save', profiles:[next,...profiles.filter((_,i) => i !== selected)]})
    connections.close()
    // Never leave old offsets or payloads on screen when the new broker is unreachable.
    cluster = topic = updated = pendingCluster = batch = null
    $('#cluster').textContent = next.name
    $('#connection').textContent = 'Connecting…'
    history.replaceState(null,'','#overview')
    load()
  } catch (error) { showFeedback(error.message || String(error)) }
}
