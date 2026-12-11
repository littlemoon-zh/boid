// Signs a file for Sparkle with the EdDSA (ed25519) key in $SPARKLE_ED_PRIVATE_KEY
// (base64 of the 32-byte seed, the format Sparkle's generate_keys exports) and
// prints the base64 signature. Checks the key against App/Info.plist's SUPublicEDKey
// when $SPARKLE_PUBLIC_KEY is set.
//   usage: swift scripts/sparkle-sign.swift <file>
import CryptoKit
import Foundation

func die(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let env = ProcessInfo.processInfo.environment
guard CommandLine.arguments.count == 2 else { die("usage: sparkle-sign.swift <file>") }
guard let encoded = env["SPARKLE_ED_PRIVATE_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
      let keyData = Data(base64Encoded: encoded), keyData.count >= 32 else {
    die("SPARKLE_ED_PRIVATE_KEY is missing or not base64")
}
let key: Curve25519.Signing.PrivateKey
do {
    key = try Curve25519.Signing.PrivateKey(rawRepresentation: keyData.prefix(32))
} catch {
    die("bad private key: \(error)")
}
if let expected = env["SPARKLE_PUBLIC_KEY"], !expected.isEmpty,
   key.publicKey.rawRepresentation.base64EncodedString() != expected {
    die("private key does not match SUPublicEDKey in App/Info.plist")
}
guard let data = FileManager.default.contents(atPath: CommandLine.arguments[1]) else {
    die("cannot read \(CommandLine.arguments[1])")
}
do {
    print(try key.signature(for: data).base64EncodedString())
} catch {
    die("signing failed: \(error)")
}
