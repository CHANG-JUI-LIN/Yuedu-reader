// The key a release's update feed is signed with: 32 random bytes in base64, the form Sparkle's
// own generate_keys gives a private key.
//
//   swift scripts/mac_dmg/update_key.swift make     prints a new private key
//   swift scripts/mac_dmg/update_key.swift public   reads a private key from standard input and
//                                                   prints its public half, SUPublicEDKey in Info.plist
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("!! \(message)\n".utf8))
    exit(1)
}

switch CommandLine.arguments.dropFirst().first {
case "make":
    print(Curve25519.Signing.PrivateKey().rawRepresentation.base64EncodedString())
case "public":
    let text = (readLine() ?? "").trimmingCharacters(in: .whitespaces)
    guard let bytes = Data(base64Encoded: text), bytes.count == 32,
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: bytes) else {
        fail("the update key is not 32 bytes in base64")
    }
    print(key.publicKey.rawRepresentation.base64EncodedString())
default:
    fail("usage: update_key.swift make | public")
}
