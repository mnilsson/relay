import Foundation

struct UpdateCheck {
    let title: String
    let message: String
    var download: URL? = nil

    static func check(installed: String, fetch: () async throws -> Data = latestRelease) async -> UpdateCheck {
        struct Release: Decodable {
            struct Asset: Decodable { let name: String }
            let tag_name: String
            let assets: [Asset]
        }

        do {
            let release = try JSONDecoder().decode(Release.self, from: await fetch())
            guard release.tag_name.range(of: #"^v[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil else {
                throw URLError(.cannotParseResponse)
            }
            let version = String(release.tag_name.dropFirst())
            guard version.compare(installed, options: .numeric) == .orderedDescending else {
                return UpdateCheck(title: "Relay is up to date", message: "You’re running Relay \(installed).")
            }

            let zip = "Relay-macOS-arm64.zip"
            guard release.assets.contains(where: { $0.name == zip }) else {
                return UpdateCheck(title: "Download unavailable",
                                   message: "Relay \(version) has no Apple silicon download on GitHub.")
            }
            return UpdateCheck(title: "Relay \(version) is available",
                               message: "You’re running Relay \(installed). Download the ZIP, quit Relay, then replace the app.",
                               download: URL(string: "https://github.com/mnilsson/relay/releases/download/\(release.tag_name)/\(zip)"))
        } catch {
            return UpdateCheck(title: "Couldn’t check for updates",
                               message: "Relay couldn’t get the latest release from GitHub. Try again later.")
        }
    }

    private static func latestRelease() async throws -> Data {
        // GitHub excludes drafts and prereleases, including nightly builds.
        let url = URL(string: "https://api.github.com/repos/mnilsson/relay/releases/latest")!
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
