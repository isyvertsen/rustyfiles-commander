import Foundation
import CryptoKit

// The signing key stays on the build Mac, outside both git and iCloud.
// Creation is explicit so a missing key can never silently start a different channel.
let args = CommandLine.arguments
let file = URL(fileURLWithPath: args[1])
if args.count == 3 && args[2] == "--init" {
    umask(0o077)
    try Curve25519.Signing.PrivateKey().rawRepresentation.write(to: file, options: .withoutOverwriting)
    exit(0)
}
let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: file))
if args.count == 2 {
    print(key.publicKey.rawRepresentation.base64EncodedString())
} else {
    let archive = try Data(contentsOf: URL(fileURLWithPath: args[3]))
    let signed = Data(("Commander-arm64-" + args[2] + "\n").utf8) + archive
    let signature = try key.signature(for: signed)
    try (signature + archive).write(to: URL(fileURLWithPath: args[4]), options: .withoutOverwriting)
}
