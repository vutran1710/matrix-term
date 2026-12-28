// Which releases the app offers, and that it only installs what our key signed.
import Foundation
@testable import MatrixCore
import Testing

@Suite struct UpdateTests {
    @Test(arguments: [("0.1.5", "0.1.6"), ("0.1.9", "0.1.10"), ("0.9.9", "1.0.0"), ("v0.1.5", "v0.2.0")])
    func laterVersionsAreNewer(old: String, new: String) throws {
        #expect(try #require(Version(old)) < #require(Version(new)))
    }

    @Test(arguments: ["", "1.2", "1.2.3.4", "1.2.x", "v1.2.3-beta.1", "1.-2.3", "1..3"])
    func otherTextIsNoVersion(text: String) { #expect(Version(text) == nil) }

    @Test(arguments: [
        ("v1.2.3", ["MatrixTerminal-1.2.3.zip", "MatrixTerminal-1.2.3.zip.sig"], true),
        ("v1.2.3", ["MatrixTerminal-1.2.3.zip", "MatrixTerminal-1.2.3.zip.sha256"], false),
        ("v1.2.3", ["MatrixTerminal-1.2.2.zip", "MatrixTerminal-1.2.2.zip.sig"], false),
        ("v1.2.3-beta.1", ["MatrixTerminal-1.2.3-beta.1.zip", "MatrixTerminal-1.2.3-beta.1.zip.sig"], false),
    ])
    func onlySignedFullReleasesAreOffered(tag: String, files: [String], offered: Bool) {
        let assets = files.map { "{\"name\": \"\($0)\", \"browser_download_url\": \"https://example.com/\($0)\"}" }.joined(separator: ",")
        #expect((Update(release: Data("{\"tag_name\": \"\(tag)\", \"assets\": [\(assets)]}".utf8)) != nil) == offered)
    }

    /// Made once with scripts/sign.swift and the real key.
    private static let signature = "DgGCqR1UcDwAWfUQSLTkQSXGv4TpOkTKYngWhj+ajgIMOf4BonRNSxYWKPxU0+rzgPYoswB1iN8A178G8nFiBQ=="

    @Test(arguments: [
        ("a release", signature, true),
        ("a release!", signature, false),
        ("a release", String(signature.reversed()), false),
        ("a release", "", false),
    ])
    func onlyOurSignatureIsGenuine(archive: String, signature: String, genuine: Bool) {
        #expect(Update.isGenuine(Data(archive.utf8), signature: Data(signature.utf8)) == genuine)
    }
}
