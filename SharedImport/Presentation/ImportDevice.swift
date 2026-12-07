import Foundation

/// Platform-appropriate device wording for shared Import copy (`"this Mac"` on macOS,
/// `"this iPhone"` in `OboloiPhone` builds and tests).
enum ImportDevice {
    #if OBOLO_PHONE
    static let thisDevice = "this iPhone"
    #else
    static let thisDevice = "this Mac"
    #endif
}
