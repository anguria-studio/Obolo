import Foundation
import OboloCore
import Testing

@Suite("Onboarding on Home")
struct OnboardingTests {
    private let a = UUID(), b = UUID()

    @Test("Shown only for a library that was read and has nothing")
    func shown() {
        #expect(Onboarding().stage(nil) == .home)
        #expect(Onboarding().stage([]) == .empty)
        // Cancelled ones are in the list: they count.
        #expect(Onboarding().stage([a]) == .home)
    }

    @Test("The first one saved from Add shows once Add has closed, and stays")
    func first() {
        var onboarding = Onboarding()
        onboarding.addOpened([])
        #expect(onboarding.stage([]) == .empty)
        // Saved, with Add still closing over it.
        #expect(onboarding.stage([a]) == .empty)
        onboarding.addClosed([a])
        #expect(onboarding.stage([a]) == .first(a))
    }

    @Test("Closed without saving, it is still empty")
    func cancelled() {
        var onboarding = Onboarding()
        onboarding.addOpened([])
        onboarding.addClosed([])
        #expect(onboarding.stage([]) == .empty && onboarding.first == nil)
    }

    @Test("An import or a restore goes straight to Home, even with one in it")
    func imported() {
        #expect(Onboarding().stage([a]) == .home && Onboarding().stage([a, b]) == .home)
        var onboarding = Onboarding()
        onboarding.addOpened([])
        onboarding.addClosed([a])
        #expect(onboarding.stage([a, b]) == .home)
    }

    @Test("Add another ends it once it has saved, and not if it is closed")
    func another() {
        var onboarding = Onboarding()
        onboarding.addOpened([])
        onboarding.addClosed([a])
        onboarding.addOpened([a])
        onboarding.addClosed([a])
        #expect(onboarding.stage([a]) == .first(a))
        onboarding.addOpened([a])
        #expect(onboarding.stage([a, b]) == .first(a))
        onboarding.addClosed([a, b])
        #expect(onboarding.stage([a, b]) == .home)
    }

    @Test("Go to Home and another tab end it; a launch starts without it")
    func ends() {
        var onboarding = Onboarding()
        onboarding.addOpened([])
        onboarding.addClosed([a])
        onboarding.end()
        #expect(onboarding.stage([a]) == .home && Onboarding().stage([a]) == .home)
        // Deleted again: empty again.
        #expect(onboarding.stage([]) == .empty)
    }

    @Test("Add over a Home with subscriptions is nothing to it")
    func ordinary() {
        var onboarding = Onboarding()
        onboarding.addOpened([a])
        #expect(!onboarding.isAdding)
        onboarding.addClosed([a])
        #expect(onboarding.stage([a]) == .home)
    }
}
