import Foundation
import CryptoKit

@main
struct UpdateTest {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let key = CommandLine.arguments[2]
        let feed = root.appendingPathComponent("feed")
        let app = root.appendingPathComponent("1/rustyfiles.app")
        let package = feed.appendingPathComponent("Commander-arm64-2.rfupdate")
        let fm = FileManager.default
        func check(_ build: Int, _ publisher: String) async throws -> CommanderUpdate? {
            try await CommanderUpdate.check(in: feed, installed: build, key: publisher)
        }
        func reject(_ reason: String, _ publisher: String) async throws {
            do {
                _ = try await check(1, publisher)
                fatalError(reason)
            } catch CommanderUpdate.Failure.invalid { print("PASS", reason) }
        }
        let current = try await check(2, key)
        let older = try await check(3, key)
        precondition(current == nil && older == nil)
        print("PASS current and older builds ignored")
        try await reject("unknown publisher rejected", Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString())
        let renamed = feed.appendingPathComponent("Commander-arm64-3.rfupdate")
        try fm.copyItem(at: package, to: renamed)
        try await reject("renamed build rejected", key)
        try fm.removeItem(at: renamed)
        guard let next = try await check(1, key), next.build == 2 else { fatalError("missing update") }
        var corrupt = try Data(contentsOf: package)
        corrupt[corrupt.count - 1] ^= 1
        try corrupt.write(to: package)
        try await reject("corrupt archive rejected", key)
        try fm.removeItem(at: package)
        try next.install(over: app, restart: false)
        func version() -> String? {
            let info = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
            return info.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }?["CFBundleVersion"] as? String
        }
        precondition(version() == "2")
        print("PASS verified update installs offline")
        do {
            try next.install(over: app, restart: false)
            fatalError("already replaced")
        } catch CommanderUpdate.Failure.invalid {
            precondition(version() == "2")
            print("PASS stale process cannot overwrite a newer installation")
        }
    }
}
