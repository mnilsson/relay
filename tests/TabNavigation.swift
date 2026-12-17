// Run from the repository root with swift tests/TabNavigation.swift
import WebKit

final class TabNavigation: NSObject, WKNavigationDelegate {
    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        view.callAsyncJavaScript("""
        function check(condition, message) {
          if (!condition) throw new Error(message)
        }
        function visit(hash) {
          history.replaceState(null, '', hash)
          return load()
        }
        const snapshot = {
          name:'Dev', brokers:[], groups:[], warnings:[],
          topics:['orders','users'].map(name => ({name,partitions:[
            {id:0, leader:1, replicas:[1], isr:[1], low:0, high:10}
          ]}))
        }
        const reply = data => pending.shift()(JSON.stringify(data))
        const initial = visit('#overview')
        reply(snapshot)
        await initial

        visit('#groups')
        check(content.textContent.includes('No consumer groups'), 'Groups waited for Kafka')
        const topics = visit('#topics')
        check(content.textContent.includes('orders') && pending.length === 1, 'Expected one shared refresh')
        const search = $('.search input')
        search.value = 'user'
        search.oninput()
        snapshot.topics[1].name = 'new-users'
        reply(snapshot)
        await topics
        check($('.search input') === search && content.textContent.includes('new-users') &&
          !content.textContent.includes('orders'), 'Refresh lost the search or returned stale data')

        const route = '#messages?topic=orders&partition=0'
        const messages = visit(route)
        check($('form.controls') && !$('.updated'), 'Expected controls before the first batch')
        const offset = $('form.controls').elements.offset
        offset.value = '7'
        offset.dispatchEvent(new Event('input', {bubbles:true}))
        reply(snapshot)
        await messages
        check($('form.controls').elements.offset.value === '7', 'Refresh overwrote an edit')

        visit('#overview')
        const cached = visit(route)
        check($('#results').textContent.includes('payload'), 'Matching batch was not visible immediately')
        reply({error:'offline'})
        await cached
        check($('#notice').textContent === 'offline' && $('#results').textContent.includes('payload'),
          'Refresh failure hid the cached batch or the error')
        const oldConnection = visit(route + '&offset=5')
        check(!$('#results').textContent.includes('payload'), 'Reused messages for a different offset')

        const settings = openConnections()
        pending.pop()({profiles:[], includeNightlies:false})
        await settings
        fields.label.value = 'Other'
        fields.brokers.value = 'other:9092'
        const connecting = profile.onsubmit(new Event('submit'))
        pending.pop()(true)
        await connecting
        reply(snapshot)
        await oldConnection
        check(pending.length === 1 && !content.textContent.includes('orders'), 'Accepted the old connection reply')
        const other = visit('#overview')
        reply({...snapshot, name:'Other'})
        await other
        visit(route)
        check($('form.controls') && !content.textContent.includes('payload'), 'Reused messages across connections')
        """, arguments: [:], in: nil, in: .page) { result in
            if case .failure(let error) = result {
                print(error as NSError)
                exit(1)
            }
            exit(0)
        }
    }
}

let app = NSApplication.shared
let config = WKWebViewConfiguration()
config.userContentController.addUserScript(WKUserScript(source: """
    const pending = []
    function postMessage({command}) {
      if (command === 'messages') return JSON.stringify([{partition:0, offset:1, value:'payload'}])
      return new Promise(resolve => pending.push(resolve))
    }
    window.webkit = {messageHandlers:{kafka:{postMessage}}}
    """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
let view = WKWebView(frame: .zero, configuration: config)
let test = TabNavigation()
view.navigationDelegate = test
let index = URL(fileURLWithPath: "web/index.html")
view.loadFileURL(index, allowingReadAccessTo: index.deletingLastPathComponent())
DispatchQueue.main.asyncAfter(deadline: .now() + 10) { print("Timed out"); exit(1) }
app.run()
