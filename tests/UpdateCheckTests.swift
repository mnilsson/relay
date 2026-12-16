import Foundation

@main
struct UpdateCheckTests {
    static func main() async {
        let stable = #"{"tag_name":"v0.10.0","prerelease":false,"published_at":"2026-12-15T12:00:00Z","assets":[{"name":"Relay-macOS-arm64.zip"}]}"#
        let update = await UpdateCheck.check(installed: "0.9.9") { includeNightlies in
            assert(!includeNightlies)
            return Data(stable.utf8)
        }
        assert(update.download?.absoluteString == "https://github.com/mnilsson/relay/releases/download/v0.10.0/Relay-macOS-arm64.zip")

        for version in ["0.10.0", "0.10.1"] {
            let current = await UpdateCheck.check(installed: version) { _ in Data(stable.utf8) }
            assert(current.download == nil && current.title == "Relay is up to date")
        }

        let nightly = #"{"tag_name":"nightly-2026-12-16","prerelease":true,"published_at":"2026-12-16T02:15:00Z","assets":[{"name":"Relay-macOS-arm64.zip"}]}"#
        let beta = #"{"tag_name":"v0.11.0-beta","prerelease":true,"published_at":"2026-12-17T02:15:00Z","assets":[]}"#
        let releases = Data("[\(stable),\(nightly),\(beta)]".utf8)
        let preview = await UpdateCheck.check(installed: "0.10.0", includeNightlies: true) { enabled in
            assert(enabled)
            return releases
        }
        assert(preview.download?.absoluteString == "https://github.com/mnilsson/relay/releases/download/nightly-2026-12-16/Relay-macOS-arm64.zip")

        let current = await UpdateCheck.check(installed: "0.10.0", installedNightly: "nightly-2026-12-16",
                                              includeNightlies: true) { _ in releases }
        assert(current.download == nil && current.title == "Relay is up to date")
        let olderNightly = nightly.replacingOccurrences(of: "2026-12-16", with: "2026-12-14")
        let newerStable = await UpdateCheck.check(installed: "0.9.9", includeNightlies: true) { _ in
            Data("[\(olderNightly),\(stable)]".utf8)
        }
        assert(newerStable.download == update.download)

        let unavailable = await UpdateCheck.check(installed: "0.9.9") { _ in
            Data(#"{"tag_name":"v0.10.0","prerelease":false,"assets":[{"name":"other.zip"}]}"#.utf8)
        }
        assert(unavailable.download == nil && unavailable.title == "Download unavailable")
        let offline = await UpdateCheck.check(installed: "0.9.9") { _ in throw URLError(.notConnectedToInternet) }
        assert(offline.download == nil && offline.title == "Couldn’t check for updates")
    }
}
