// Looks for a newer release, downloads and checks it, and puts it in this app's place. Update decides what is acceptable.
import AppKit
import MatrixCore

@MainActor final class Updater {
    /// The title bar button's text and explanation, or nil for no button.
    var show: ((text: String, help: String)?) -> Void = { _ in }
    /// Tells the person something they asked for.
    var tell: (_ text: String, _ detail: String) -> Void = { _, _ in }
    /// Offers a restart; the closure swaps the apps and has to run just before the app ends.
    var restart: (_ swap: @escaping () throws -> Void) -> Void = { _ in }

    static let manualKey = "checkUpdatesByHandOnly"
    private static let checkedKey = "updatesChecked", seenKey = "updateSeen"
    private static let day = 86400.0

    private struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// 0.0.0 marks a copy somebody built themselves. It is only updated on request.
    private let installed = Version(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") ?? Version("0.0.0")!
    /// Another address can be set for testing. That is safe, because updates have to carry our signature.
    private let feed = ProcessInfo.processInfo.environment["MATRIX_UPDATE_FEED"].flatMap(URL.init) ?? URL(string: "https://api.github.com/repos/vutran1710/matrix-term/releases/latest")!
    private var isBusy = false
    private var ready: URL?
    private var timer: Timer?

    func start() {
        if let seen = UserDefaults.standard.string(forKey: Self.seenKey).flatMap(Version.init) { offer(seen) }
        checkDaily()
        timer = .scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkDaily() } }
    }

    private func checkDaily() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.manualKey), installed > Version("0.0.0")!, !isBusy, ready == nil,
              abs(defaults.double(forKey: Self.checkedKey) - Date.now.timeIntervalSince1970) > Self.day else { return }
        Task { try? await offer(latest()?.version) }
    }

    /// From the menu, so it answers either way.
    func check() {
        guard !isBusy else { return }
        if ready != nil { return install() }
        Task {
            do {
                let found = try await latest()
                offer(found?.version)
                if let found, found.version > installed { install() } else { tell("Matrix Terminal is up to date.", "You have version \(installed).") }
            } catch { tell("Could not check for updates.", error.localizedDescription) }
        }
    }

    private func latest() async throws -> Update? {
        let found = Update(release: try await fetch(feed))
        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: Self.checkedKey)
        UserDefaults.standard.set(found?.version.description, forKey: Self.seenKey)
        return found
    }

    private func offer(_ version: Version?) {
        show(version.flatMap { $0 > installed ? (text: "Update", help: "Install version \($0) and restart. You have \(installed).") : nil })
    }

    /// Downloads the update, unless that is done, and offers to restart into it.
    func install() {
        guard !isBusy else { return }
        isBusy = true
        show((text: "Updating…", help: "Downloading the update"))
        Task {
            defer { isBusy = false }
            do {
                let new: URL
                if let ready { new = ready } else { new = try await prepare() }
                ready = new
                show((text: "Restart to update", help: "The update is ready"))
                restart { [self] in try swap(new) }
            } catch {
                show((text: "Update", help: "Try again"))
                tell("The update could not be installed.", "\(error.localizedDescription) You still have version \(installed).")
            }
        }
    }

    /// The unpacked new app, on the same disk as this one so that it can take its place in one step.
    private func prepare() async throws -> URL {
        let here = Bundle.main.bundleURL
        guard !here.path.contains("/AppTranslocation/"), FileManager.default.isWritableFile(atPath: here.deletingLastPathComponent().path) else {
            throw Failure("Matrix Terminal cannot replace itself where it is. Move it to Applications and open it from there.")
        }
        guard let update = try await latest(), update.version > installed else { throw Failure("There is no newer version any more.") }
        let archive = try await fetch(update.archive), signature = try await fetch(update.signature)
        return try await Task.detached {
            guard Update.isGenuine(archive, signature: signature) else { throw Failure("The download is damaged or not signed by its maker.") }
            let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: here, create: true)
            let zip = folder.appendingPathComponent("update.zip")
            try archive.write(to: zip)
            let unpack = try Process.run(URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["-xk", zip.path, folder.path])
            unpack.waitUntilExit()
            try FileManager.default.removeItem(at: zip)
            // An old release has a good signature too, so the app itself has to be the version that was promised.
            guard unpack.terminationStatus == 0,
                  let app = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }),
                  let new = Bundle(url: app), new.bundleIdentifier == Bundle.main.bundleIdentifier,
                  new.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == update.version.description
            else { throw Failure("The download is not the version it should be.") }
            return app
        }.value
    }

    private func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { throw Failure("The server answered with status \(status).") }
        return data
    }

    private func swap(_ new: URL) throws {
        let here = Bundle.main.bundleURL
        _ = try FileManager.default.replaceItemAt(here, withItemAt: new, options: .usingNewMetadataOnly)
        // Opens the new app once this one is gone.
        try Process.run(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "while kill -0 $0 2>/dev/null; do sleep 0.1; done; exec open \"$1\"",
                                                                     "\(ProcessInfo.processInfo.processIdentifier)", here.path])
    }
}
