// What counts as an update: a newer version, signed with our key. Fetching and installing it is Updater's job.
import CryptoKit
import Foundation

public struct Version: Comparable, CustomStringConvertible, Sendable {
    public let description: String
    private let parts: [Int]

    /// Reads "1.2.3" and "v1.2.3". Anything else, such as a pre-release, is nil.
    public init?(_ text: String) {
        let plain = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let parts = plain.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) ?? -1 }
        guard parts.count == 3, parts.allSatisfy({ $0 >= 0 }) else { return nil }
        (description, self.parts) = (plain, parts)
    }

    public static func == (a: Version, b: Version) -> Bool { a.parts == b.parts }
    public static func < (a: Version, b: Version) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
}

public struct Update: Sendable {
    public let version: Version
    public let archive, signature: URL

    /// From GitHub's description of a release. Nil if that release cannot be installed by the app.
    public init?(release: Data) {
        struct Release: Decodable {
            struct Asset: Decodable { var name: String, browser_download_url: URL }
            var tag_name: String, assets: [Asset]
        }
        guard let r = try? JSONDecoder().decode(Release.self, from: release), let version = Version(r.tag_name) else { return nil }
        func asset(_ name: String) -> URL? { r.assets.first { $0.name == name }?.browser_download_url }
        let name = "MatrixTerminal-\(version).zip"
        guard let archive = asset(name), let signature = asset(name + ".sig") else { return nil }
        (self.version, self.archive, self.signature) = (version, archive, signature)
    }

    /// Its private half is the repository's secret UPDATE_KEY. Copies in use only accept what that key signed, so changing it cuts them off.
    private static let publicKey = "JdHBuKithTVTmbRIVSs/mzVinN5XkrOdoqO4va2qRd4="

    public static func isGenuine(_ archive: Data, signature: Data) -> Bool {
        guard let raw = Data(base64Encoded: publicKey), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              let signature = Data(base64Encoded: signature) else { return false }
        return key.isValidSignature(signature, for: archive)
    }
}
