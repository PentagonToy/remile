import AppKit
import SwiftUI

/// Shared by SwiftUI surfaces and native controls; absent preferences keep motion enabled.
enum AnimationPolicy {
    static let preference = "appearance.animations"
    static func enabled(defaults: UserDefaults = .standard, reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) -> Bool {
        enabled(preference: defaults.object(forKey: preference) as? Bool ?? true, reduceMotion: reduceMotion)
    }

    static func enabled(preference: Bool, reduceMotion: Bool) -> Bool {
        preference && !reduceMotion
    }
}

@propertyWrapper
struct RemileMotionDisabled: DynamicProperty {
    @AppStorage(AnimationPolicy.preference) private var enabled = true
    @Environment(\.accessibilityReduceMotion) private var systemReducesMotion

    var wrappedValue: Bool { !AnimationPolicy.enabled(preference: enabled, reduceMotion: systemReducesMotion) }
}

enum RemileMotion {
    static let feedback = Animation.easeOut(duration: 0.12)
    static let disclosure = Animation.timingCurve(0.22, 0.7, 0.25, 1, duration: 0.18)
    static let panel = Animation.timingCurve(0.22, 0.7, 0.25, 1, duration: 0.24)
    static let navigation = Animation.timingCurve(0.22, 0.7, 0.25, 1, duration: 0.22)

    // Expensive outgoing document views can dismantle immediately.
    static let arrival = AnyTransition.asymmetric(insertion: .opacity, removal: .identity)
}
