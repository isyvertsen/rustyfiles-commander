import Foundation
import CryptoKit

/// The private Mac build pins the publisher's key in its signed Info.plist.
/// Its iCloud folder is a transport only. Never unpack an unauthenticated archive.
struct CommanderUpdate: Sendable {
    static let keyName = "RFCommanderPublicKey"
    static let prefix = "Commander-arm64-"
    static let suffix = ".rfupdate"
    static let maximum = 128 * 1024 * 1024

    let build: Int
    let archive: Data
    let publicKey: String
    let installedBuild: Int

    enum Failure: LocalizedError {
        case invalid, unavailable, install
        var errorDescription: String? {
            switch self {
            case .invalid: String(localized: "The Commander update could not be verified.")
            case .unavailable: String(localized: "The update is not available locally yet. Check iCloud Drive and try again.")
            case .install: String(localized: "The update could not be applied.")
            }
        }
    }

    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/RustyFiles Commander", isDirectory: true)
    }

    /// Ignore older packages and files in the middle of being published.
    static func number(_ name: String) -> Int? {
        guard name.hasPrefix(prefix), name.hasSuffix(suffix),
              let n = Int(name.dropFirst(prefix.count).dropLast(suffix.count)),
              n > 0, name == prefix + String(n) + suffix else { return nil }
        return n
    }

    static func check(in directory: URL, installed: Int, key: String) async throws -> Self? {
        let fm = FileManager.default
        let names = try fm.contentsOfDirectory(atPath: directory.path)
        let builds = names.compactMap { name in
            // Some iCloud versions expose evicted documents as hidden placeholders.
            number(name.hasPrefix(".") && name.hasSuffix(".icloud") ? String(name.dropFirst().dropLast(7)) : name)
        }
        guard let latest = builds.max(), latest > installed else { return nil }
        let url = directory.appendingPathComponent(prefix + String(latest) + suffix)
        for attempt in 0...30 {
            let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .isRegularFileKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { throw Failure.invalid }
            if values?.isRegularFile == true, values?.ubiquitousItemDownloadingStatus == nil || values?.ubiquitousItemDownloadingStatus == .current {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                guard let data = try file.read(upToCount: maximum + 1), data.count <= maximum, data.count > 64,
                      let raw = Data(base64Encoded: key) else { throw Failure.invalid }
                let verifier = try Curve25519.Signing.PublicKey(rawRepresentation: raw)
                let payload = data.dropFirst(64)
                let signed = Data((prefix + String(latest) + "\n").utf8) + payload
                guard verifier.isValidSignature(data.prefix(64), for: signed) else { throw Failure.invalid }
                // Keep the exact verified bytes until quit, even if the cloud file changes or disappears.
                return Self(build: latest, archive: Data(payload), publicKey: key, installedBuild: installed)
            }
            if attempt == 0 { try fm.startDownloadingUbiquitousItem(at: url) }
            try await Task.sleep(for: .seconds(1))
        }
        throw Failure.unavailable
    }

    private func validate(_ app: URL, build: Int) throws {
        let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info[Self.keyName] as? String == publicKey, info["CFBundleVersion"] as? String == String(build),
              info["CFBundleExecutable"] as? String == "RustyFiles",
              info["CFBundleIdentifier"] as? String == "com.rustyfiles.mac",
              FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/RustyFiles").path)
        else { throw Failure.invalid }
    }

    private func run(_ tool: String, _ arguments: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Failure.install }
    }

    /// Called off the main thread during a normal quit. Stage on the destination volume so
    /// that an interrupted install never leaves a half-written application in Applications.
    func install(over app: URL, restart: Bool) throws {
        let fm = FileManager.default
        let stage = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        var clean = true
        defer { if clean { try? fm.removeItem(at: stage) } }
        let zip = stage.appendingPathComponent("update.zip")
        let next = stage.appendingPathComponent("rustyfiles.app")
        try archive.write(to: zip, options: .withoutOverwriting)
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, stage.path])
        try validate(next, build: build)
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", next.path])
        // Another instance or a manual install may already have replaced this copy.
        try validate(app, build: installedBuild)
        guard build > installedBuild, renamex_np(next.path, app.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.install }
        if restart {
            do { try run("/usr/bin/open", ["-n", app.path]) }
            catch {
                // If the swap back fails, retain the previous app in the staging directory.
                clean = renamex_np(next.path, app.path, UInt32(RENAME_SWAP)) == 0
                throw error
            }
        }
    }
}
