import SwiftUI
import AppKit
#if canImport(Sparkle)
import Sparkle
#endif

@MainActor final class RemileUpdates: NSObject, ObservableObject {
    static let shared = RemileUpdates()
    @Published private(set) var checking = false
    @Published private(set) var release: RemileRelease?
    @Published private(set) var message: String?
    private static let brewUpgrade = "brew upgrade --cask remile"
    private var homebrewManaged: Bool {
        let home = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let environment = ProcessInfo.processInfo.environment
        let caskrooms = [environment["HOMEBREW_CASKROOM"], environment["HOMEBREW_PREFIX"].map { $0 + "/Caskroom" }]
            .compactMap { $0 } + ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"]
        let manager = FileManager.default
        let standardLocations = ["/Applications/remile.app",
                                 manager.homeDirectoryForCurrentUser.appendingPathComponent("Applications/remile.app").path]
        return caskrooms.contains { path in
            let receipt = URL(fileURLWithPath: path).appendingPathComponent("remile", isDirectory: true)
            return home.hasPrefix(receipt.resolvingSymlinksInPath().path + "/")
                || (standardLocations.contains(home) && manager.fileExists(atPath: receipt.appendingPathComponent(".metadata").path))
        }
    }

    #if canImport(Sparkle)
    private lazy var updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
    #endif

    func check(showResult: Bool = false) async {
        guard !checking else { return }
        if NetworkAccess.offline {
            release = nil
            message = "Turn off Work offline to check for updates."
            if showResult { presentResult() }
            return
        }
        if homebrewManaged {
            message = "Update your Homebrew installation with \(Self.brewUpgrade)."
            release = nil
            if showResult { presentResult() }
            return
        }
        #if canImport(Sparkle)
        if let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
           Data(base64Encoded: key)?.count == 32,
           Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil {
            message = nil
            release = nil
            updater.checkForUpdates(nil)
            return
        }
        #endif
        await checkGitHub()
        if showResult { presentResult() }
    }

    private func presentResult() {
        let alert = NSAlert()
        alert.messageText = release.map { "remile. \($0.version) is available" } ?? "Check for Updates"
        alert.informativeText = message ?? ""
        if let release {
            alert.addButton(withTitle: "Download Update")
            alert.addButton(withTitle: "Later")
            if alert.runModal() == .alertFirstButtonReturn, !NetworkAccess.offline { NSWorkspace.shared.open(release.download) }
        } else {
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }

    private func checkGitHub() async {
        guard !checking, let current = RemileVersion(RemileRelease.current) else { return }
        checking = true; message = nil; release = nil
        defer { checking = false }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15; configuration.timeoutIntervalForResource = 20
        configuration.urlCache = nil; configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/PentagonToy/remile/releases?per_page=20")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("remile-Update-Check", forHTTPHeaderField: "User-Agent")
        do {
            let lease = try NetworkAccess.gate.watch(session); defer { NetworkAccess.gate.release(lease) }
            let (stream, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 404 { message = "No public release is available yet."; return }
            guard http.statusCode == 200, response.expectedContentLength <= 524_288 else { throw URLError(.badServerResponse) }
            var bytes = Data()
            for try await byte in stream { guard bytes.count < 524_288 else { throw URLError(.dataLengthExceedsMaximum) }; bytes.append(byte) }
            release = try RemileRelease.newest(bytes, after: current)
            message = release == nil ? "No newer compatible release is available." : nil
        } catch { message = "Couldn’t check for updates. Try again when you’re online." }
    }
}

#if canImport(Sparkle)
extension RemileUpdates: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        try NetworkAccess.requireOnline()
    }
}
#endif

struct RemileUpdateSettings: View {
    @ObservedObject private var updates = RemileUpdates.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("remile. \(RemileRelease.current)").monospacedDigit()
                Spacer()
                let title = "Check for Updates"
                let width = RemileControl.labelWidth(title)
                Button { Task { await updates.check() } } label: {
                    Group {
                        if updates.checking {
                            RemileProgress("Checking…").controlSize(.small)
                        } else {
                            Text(title)
                        }
                    }.frame(idealWidth: width, maxWidth: width)
                }
                .buttonStyle(RemileActionStyle(disabledOpacity: 1))
                .disabled(updates.checking)
            }
            if let release = updates.release {
                HStack { Text("Version \(release.version.description) is available."); Spacer(); ExternalLink("Download update", destination: release.download) }
            }
            if let message = updates.message { Text(message).foregroundStyle(.secondary) }
            ExternalLink("Release notes", destination: RemileRelease.page).buttonStyle(.plain).font(RemileType.small)
        }
    }
}
