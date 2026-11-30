import Foundation
import Testing

/// TEMPORARY, with `PhoneBackground`.
@MainActor
@Suite("iPhone background trial")
struct PhoneBackgroundTests {
    @Test("The three sets hold the values under comparison")
    func sets() {
        func tokens(_ values: [UInt32]) -> PhoneBackground.Tokens {
            .init(bg000: values[0], bg100: values[1], bg200: values[2], bg300: values[3], bg400: values[4], line: values[5])
        }
        #expect(PhoneBackground.now.tokens == tokens([0x0B0B0C, 0x131314, 0x1A1A1B, 0x242426, 0x2F2F31, 0x2A2A2C]))
        #expect(PhoneBackground.near.tokens == tokens([0x050506, 0x0A0A0B, 0x161617, 0x202022, 0x2B2B2D, 0x28282A]))
        #expect(PhoneBackground.black.tokens == tokens([0x000000, 0x000000, 0x161618, 0x1F1F21, 0x2A2A2C, 0x29292B]))
    }

    @Test("Nothing chosen is Now; a choice is remembered; nonsense is Now")
    func choice() throws {
        let name = "PhoneBackgroundTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let first = PhoneBackgroundChoice(defaults: defaults)
        #expect(first.background == .now)
        first.background = .near
        #expect(PhoneBackgroundChoice(defaults: defaults).background == .near)
        defaults.set("grey", forKey: PhoneBackgroundChoice.key)
        #expect(PhoneBackgroundChoice(defaults: defaults).background == .now)
    }
}
