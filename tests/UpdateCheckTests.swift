import Foundation

@main
struct UpdateCheckTests {
    static func main() async {
        let release = Data(#"{"tag_name":"v0.10.0","assets":[{"name":"Relay-macOS-arm64.zip"}]}"#.utf8)
        let update = await UpdateCheck.check(installed: "0.9.9") { release }
        assert(update.download?.absoluteString == "https://github.com/mnilsson/relay/releases/download/v0.10.0/Relay-macOS-arm64.zip")

        for version in ["0.10.0", "0.10.1"] {
            let current = await UpdateCheck.check(installed: version) { release }
            assert(current.download == nil && current.title == "Relay is up to date")
        }

        let unavailable = await UpdateCheck.check(installed: "0.9.9") {
            Data(#"{"tag_name":"v0.10.0","assets":[{"name":"other.zip"}]}"#.utf8)
        }
        assert(unavailable.download == nil && unavailable.title == "Download unavailable")
        let offline = await UpdateCheck.check(installed: "0.9.9") { throw URLError(.notConnectedToInternet) }
        assert(offline.download == nil && offline.title == "Couldn’t check for updates")
    }
}
