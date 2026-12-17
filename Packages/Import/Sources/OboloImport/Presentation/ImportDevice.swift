import Foundation

/// Platform-appropriate device wording for shared Import copy (`"this Mac"` on macOS,
/// `"this iPhone"` on iOS).
public enum ImportDevice {
    public enum Platform: Sendable, Equatable {
        case mac
        case iPhone

        public static var current: Platform {
            #if os(iOS)
            .iPhone
            #else
            .mac
            #endif
        }
    }

    public static func thisDevice(for platform: Platform = .current) -> String {
        switch platform {
        case .mac: "this Mac"
        case .iPhone: "this iPhone"
        }
    }

    public static var thisDevice: String { thisDevice(for: .current) }
}
