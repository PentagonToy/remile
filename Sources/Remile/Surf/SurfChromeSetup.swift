import AppKit

/// Surf uses a dedicated Chrome profile; it does not read the user's browser profile.
enum SurfChromeSetup {
    static let downloadURL = URL(string: "https://www.google.com/chrome/")!

    @MainActor static func chromeExecutable() -> URL? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome"),
              let bundle = Bundle(url: app), bundle.bundleIdentifier == "com.google.Chrome",
              let executable = bundle.executableURL,
              FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        return executable
    }
}
