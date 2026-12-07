import SwiftUI

@MainActor final class NetworkAccessState: ObservableObject {
    static let shared = NetworkAccessState()
    @Published private(set) var offline = NetworkAccess.offline
    private var observer: NSObjectProtocol?
    private init() {
        observer = NotificationCenter.default.addObserver(forName: NetworkAccessGate.changed, object: NetworkAccess.gate, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.offline = NetworkAccess.offline }
        }
    }
}
struct NetworkAccessScope: ViewModifier {
    @ObservedObject private var network = NetworkAccessState.shared
    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            if network.offline && ["http", "https"].contains(url.scheme?.lowercased() ?? "") { return .handled }
            return .systemAction
        })
    }
}
