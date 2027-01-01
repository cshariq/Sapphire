import Foundation
import CryptoKit
let a = CommandLine.arguments
let pk = Data(base64Encoded: a[1])!, sig = Data(base64Encoded: a[2])!, hash = Data(base64Encoded: a[3])!
guard pk[2..<10] == sig[2..<10] else { print("KEY MISMATCH"); exit(1) }
let key = try Curve25519.Signing.PublicKey(rawRepresentation: pk[10..<42])
guard key.isValidSignature(sig[10..<74], for: hash) else { print("SIGNATURE INVALID"); exit(1) }
print("signature valid")
