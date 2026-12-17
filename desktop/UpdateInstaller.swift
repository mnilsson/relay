import CryptoKit
import Foundation

struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

extension RelayUpdate {
    func download(into directory: URL) async throws -> URL {
        let (archive, response) = try await URLSession.shared.download(from: url)
        defer { try? FileManager.default.removeItem(at: archive) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        try Task.checkCancellation()
        return try unpack(archive, into: directory)
    }

    func unpack(_ archive: URL, into directory: URL) throws -> URL {
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == "sha256:" + hash else {
            throw UpdateError("The download didn’t match the release checksum. Please try again.")
        }
        guard try run("/usr/bin/ditto", ["-x", "-k", archive.path, directory.path]) else {
            throw UpdateError("Relay couldn’t unpack the downloaded update.")
        }

        let app = directory.appendingPathComponent("Relay.app")
        // Relay's Developer ID requirement allows certificate renewal within the same team.
        let requirement = """
        identifier "local.relay.kafka" and anchor apple generic and
        certificate 1[field.1.2.840.113635.100.6.2.6] exists and
        certificate leaf[field.1.2.840.113635.100.6.1.13] exists and
        certificate leaf[subject.OU] = "N77UUDL8AZ" and notarized
        """
        guard try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=" + requirement, app.path]) else {
            throw UpdateError("Relay couldn’t verify the update’s Developer ID signature and notarization.")
        }
        let plist = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
        guard let version = info?["CFBundleShortVersionString"] as? String,
              (info?["RelayNightlyTag"] as? String ?? "v" + version) == tag else {
            throw UpdateError("The downloaded app doesn’t match the requested release.")
        }
        return app
    }

    private func run(_ executable: String, _ arguments: [String]) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    @MainActor
    static func install(over installed: URL, prepare: (URL) async throws -> URL,
                        launch: (URL) async throws -> Void) async throws {
        let files = FileManager.default
        let directory = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: installed, create: true)
        var cleanup = true
        defer { if cleanup { try? files.removeItem(at: directory) } }
        let staged = try await prepare(directory)
        try Task.checkCancellation()

        // Swap bundles on the same volume so the running executable is never overwritten.
        func swap() -> Bool {
            renamex_np(installed.path, staged.path, UInt32(RENAME_SWAP)) == 0
        }
        guard swap() else {
            throw UpdateError("Relay can’t replace the app here. Move it to a writable Applications folder and try again.")
        }
        do {
            try await launch(installed)
        } catch {
            guard swap() else {
                cleanup = false
                throw UpdateError("Relay couldn’t restart. The previous app is at \(staged.path).")
            }
            throw UpdateError("Relay couldn’t start the update. The previous version has been restored.")
        }
    }
}
