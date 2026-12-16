import Foundation

struct UpdateCheck {
    let title: String
    let message: String
    var download: URL? = nil

    private struct Release: Decodable {
        struct Asset: Decodable { let name: String }
        let tag_name: String
        let prerelease: Bool
        let published_at: String?
        let assets: [Asset]

        var isStable: Bool {
            !prerelease && tag_name.range(of: #"^v[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil
        }

        var isNightly: Bool {
            prerelease && tag_name.range(of: #"^nightly-[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil
        }
    }

    static func check(installed: String, installedNightly: String? = nil, includeNightlies: Bool = false,
                      fetch: (Bool) async throws -> Data = fetchReleases) async -> UpdateCheck {
        do {
            let data = try await fetch(includeNightlies)
            let decoder = JSONDecoder()
            let release: Release
            if includeNightlies {
                let releases = try decoder.decode([Release].self, from: data)
                // GitHub timestamps are UTC. A nightly and a stable build can share a version.
                guard let newest = releases.filter({ $0.published_at != nil && ($0.isStable || $0.isNightly) })
                    .max(by: { ($0.published_at ?? "") < ($1.published_at ?? "") }) else {
                    throw URLError(.cannotParseResponse)
                }
                release = newest
            } else {
                release = try decoder.decode(Release.self, from: data)
                guard release.isStable else { throw URLError(.cannotParseResponse) }
            }

            let current = installedNightly ?? installed
            let version = release.isNightly ? release.tag_name : String(release.tag_name.dropFirst())
            let newer = release.isNightly
                ? release.tag_name > (installedNightly ?? "")
                : version.compare(installed, options: .numeric) == .orderedDescending
            guard newer else {
                return UpdateCheck(title: "Relay is up to date", message: "You’re running Relay \(current).")
            }

            let zip = "Relay-macOS-arm64.zip"
            guard release.assets.contains(where: { $0.name == zip }) else {
                return UpdateCheck(title: "Download unavailable",
                                   message: "Relay \(version) has no Apple silicon download on GitHub.")
            }
            return UpdateCheck(title: "Relay \(version) is available",
                               message: "You’re running Relay \(current). Download the ZIP, quit Relay, then replace the app.",
                               download: URL(string: "https://github.com/mnilsson/relay/releases/download/\(release.tag_name)/\(zip)"))
        } catch {
            return UpdateCheck(title: "Couldn’t check for updates",
                               message: "Relay couldn’t get the latest release from GitHub. Try again later.")
        }
    }

    private static func fetchReleases(includeNightlies: Bool) async throws -> Data {
        let path = includeNightlies ? "releases" : "releases/latest"
        let url = URL(string: "https://api.github.com/repos/mnilsson/relay/\(path)")!
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
