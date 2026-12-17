import Foundation

@main
struct UpdateCheckTests {
    static func main() async throws {
        let stable = #"{"tag_name":"v0.10.0","prerelease":false,"published_at":"2026-12-15T12:00:00Z","assets":[{"name":"Relay-macOS-arm64.zip","digest":"sha256:abc"}]}"#
        let stableCheck = await UpdateCheck.check(installed: "0.9.9") { includeNightlies in
            assert(!includeNightlies)
            return Data(stable.utf8)
        }
        assert(stableCheck.update?.url.absoluteString == "https://github.com/mnilsson/relay/releases/download/v0.10.0/Relay-macOS-arm64.zip")

        for version in ["0.10.0", "0.10.1"] {
            let current = await UpdateCheck.check(installed: version) { _ in Data(stable.utf8) }
            assert(current.update == nil && current.title == "Relay is up to date")
        }

        let nightly = #"{"tag_name":"nightly-2026-12-16","prerelease":true,"published_at":"2026-12-16T02:15:00Z","assets":[{"name":"Relay-macOS-arm64.zip","digest":"sha256:abc"}]}"#
        let beta = #"{"tag_name":"v0.11.0-beta","prerelease":true,"published_at":"2026-12-17T02:15:00Z","assets":[]}"#
        let releases = Data("[\(stable),\(nightly),\(beta)]".utf8)
        let preview = await UpdateCheck.check(installed: "0.10.0", includeNightlies: true) { enabled in
            assert(enabled)
            return releases
        }
        assert(preview.update?.url.absoluteString == "https://github.com/mnilsson/relay/releases/download/nightly-2026-12-16/Relay-macOS-arm64.zip")

        let current = await UpdateCheck.check(installed: "0.10.0", installedNightly: "nightly-2026-12-16",
                                              includeNightlies: true) { _ in releases }
        assert(current.update == nil && current.title == "Relay is up to date")
        let olderNightly = nightly.replacingOccurrences(of: "2026-12-16", with: "2026-12-14")
        let newerStable = await UpdateCheck.check(installed: "0.9.9", includeNightlies: true) { _ in
            Data("[\(olderNightly),\(stable)]".utf8)
        }
        assert(newerStable.update == stableCheck.update)

        let unavailable = await UpdateCheck.check(installed: "0.9.9") { _ in
            Data(#"{"tag_name":"v0.10.0","prerelease":false,"assets":[{"name":"other.zip"}]}"#.utf8)
        }
        assert(unavailable.update == nil && unavailable.title == "Download unavailable")
        let offline = await UpdateCheck.check(installed: "0.9.9") { _ in throw URLError(.notConnectedToInternet) }
        assert(offline.update == nil && offline.title == "Couldn’t check for updates")

        try await testInstallation()
    }

    @MainActor
    static func testInstallation() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let installed = folder.appendingPathComponent("Relay.app")
        try files.createDirectory(at: installed, withIntermediateDirectories: false)
        let marker = installed.appendingPathComponent("version")
        try Data("old".utf8).write(to: marker)

        let update = RelayUpdate(tag: "v0.1.1", digest: "sha256:wrong")
        do {
            _ = try update.unpack(marker, into: folder)
            assertionFailure("Expected a bad checksum to stop installation")
        } catch is UpdateError {}

        func prepare(_ directory: URL) throws -> URL {
            let staged = directory.appendingPathComponent("Relay.app")
            try files.createDirectory(at: staged, withIntermediateDirectories: false)
            try Data("new".utf8).write(to: staged.appendingPathComponent("version"))
            return staged
        }
        var launched = false
        do {
            try await RelayUpdate.install(over: installed, prepare: prepare) { app in
                launched = true
                assert(app == installed && files.contents(atPath: marker.path) == Data("new".utf8))
                throw CocoaError(.fileReadUnknown)
            }
            assertionFailure("Expected a failed launch to restore the previous app")
        } catch is UpdateError {}
        assert(launched && files.contents(atPath: marker.path) == Data("old".utf8))

        try await RelayUpdate.install(over: installed, prepare: prepare) { _ in }
        assert(files.contents(atPath: marker.path) == Data("new".utf8))
    }
}
