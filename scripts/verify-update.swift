import CryptoKit
import Foundation

let args = CommandLine.arguments
guard args.count == 4, let rawKey = Data(base64Encoded: args[2]),
      let signature = Data(base64Encoded: args[3]) else {
    fatalError("Expected a ZIP, a Sparkle public key and a signature")
}
let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: rawKey)
let archive = try Data(contentsOf: URL(fileURLWithPath: args[1]), options: .mappedIfSafe)
guard publicKey.isValidSignature(signature, for: archive) else {
    FileHandle.standardError.write(Data("The signature does not match this update.\n".utf8))
    exit(1)
}
print("The update matches the Sparkle public key.")
