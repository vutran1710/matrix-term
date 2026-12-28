// Signs a release, so that installed copies accept it as an update. Sources/MatrixCore/Update.swift checks the signature.
// swift scripts/sign.swift FILE             writes FILE.sig, with the private key from the environment variable UPDATE_KEY
// swift scripts/sign.swift --new-key PATH   writes a new private key to PATH and prints its public half for Update.swift
import CryptoKit
import Foundation

func fail(_ why: String) -> Never {
    FileHandle.standardError.write(Data("\(why)\n".utf8))
    exit(1)
}

let arguments = CommandLine.arguments.dropFirst()
if arguments.first == "--new-key", let path = arguments.last, arguments.count == 2 {
    let key = Curve25519.Signing.PrivateKey(), file = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard file >= 0 else { fail("\(path) exists or cannot be written") }
    FileHandle(fileDescriptor: file).write(Data(key.rawRepresentation.base64EncodedString().utf8))
    print(key.publicKey.rawRepresentation.base64EncodedString())
} else if let path = arguments.first, arguments.count == 1 {
    guard let text = ProcessInfo.processInfo.environment["UPDATE_KEY"], let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("UPDATE_KEY is missing or not a key") }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let source = try String(contentsOf: root.appendingPathComponent("Sources/MatrixCore/Update.swift"), encoding: .utf8)
    guard source.contains("\"\(key.publicKey.rawRepresentation.base64EncodedString())\"") else { fail("UPDATE_KEY does not belong to the public key in Update.swift") }
    let signature = try key.signature(for: Data(contentsOf: URL(fileURLWithPath: path)))
    try Data(signature.base64EncodedString().utf8).write(to: URL(fileURLWithPath: path + ".sig"))
} else {
    fail("usage: sign.swift FILE | --new-key PATH")
}
