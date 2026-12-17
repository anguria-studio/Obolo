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

    @Test("While iCloud is looked in, what comes in waits; Add's first one still shows")
    func waitsForTheLook() {
        #expect(Onboarding().stage([a, b], isLookingInCloud: true) == .empty)
        #expect(Onboarding().stage([a, b]) == .home)
        var onboarding = Onboarding()
        onboarding.addOpened([], isLookingInCloud: true)
        onboarding.addClosed([a])
        #expect(onboarding.stage([a], isLookingInCloud: true) == .first(a))
    }
}

@Suite("iCloud from the empty Home")
struct CloudLookTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)

    private func looking() -> CloudLook {
        var look = CloudLook()
        look.start(at: start)
        return look
    }

    @Test("What sync said before Turn on returned is not an answer")
    func waitsForTheStart() {
        var look = looking()
        #expect(look.update(isOn: false, status: CloudSyncSnapshot(phase: .failed), hasReview: false, now: start + 5) == nil)
        #expect(look.phase == .looking)
        look.started()
        look.update(isOn: true, status: CloudSyncSnapshot(phase: .preparing), hasReview: false, now: start + 5)
        #expect(look.phase == .looking)
    }

    @Test("A fetch from after the start ends it, but not before 0.8 s")
    func fetched() {
        var look = looking()
        look.started()
        let done = CloudSyncSnapshot(phase: .current, lastSuccessfulSyncAt: start + 0.3)
        let left = look.update(isOn: true, status: done, hasReview: false, now: start + 0.3)
        #expect(left.map { abs($0 - 0.5) < 0.001 } == true)
        #expect(look.phase == .looking)
        #expect(look.update(isOn: true, status: done, hasReview: false, now: start + 0.81) == nil)
        #expect(look.phase == .idle)
    }

    @Test("A sync from an earlier time on doesn't count; still syncing after the merge does")
    func earlierSync() {
        var look = looking()
        look.started()
        look.update(isOn: true, status: CloudSyncSnapshot(phase: .syncing, lastSuccessfulSyncAt: start - 60), hasReview: false, now: start + 2)
        #expect(look.phase == .looking)
        look.update(isOn: true, status: CloudSyncSnapshot(phase: .syncing, lastSuccessfulSyncAt: start + 1), hasReview: false, now: start + 2)
        #expect(look.phase == .idle)
    }

    @Test("Failed, paused or not turned on is a failure; a later sync that works clears it")
    func failed() {
        for (isOn, phase) in [(true, CloudSyncPhase.failed), (true, .paused), (false, .failed)] {
            var look = looking()
            look.started()
            look.update(isOn: isOn, status: CloudSyncSnapshot(phase: phase), hasReview: false, now: start + 1)
            #expect(look.phase == .failed)
        }
        var look = looking()
        look.started()
        look.update(isOn: true, status: CloudSyncSnapshot(phase: .failed), hasReview: false, now: start + 1)
        look.update(isOn: true, status: CloudSyncSnapshot(phase: .current, lastSuccessfulSyncAt: start + 9), hasReview: false, now: start + 10)
        #expect(look.phase == .idle)
    }

    @Test("A failed local merge stops looking even while CloudKit is syncing")
    func failedMerge() {
        var look = looking()
        look.started()
        look.update(isOn: true, status: CloudSyncSnapshot(phase: .syncing), hasReview: false, remoteError: "Disk full", now: start + 1)
        #expect(look.phase == .failed)
    }

    @Test("Turned off meanwhile, or a review to make, ends it")
    func endedOtherwise() {
        var look = looking()
        look.started()
        look.update(isOn: false, status: .disabled, hasReview: false, now: start + 1)
        #expect(look.phase == .idle)
        look = looking()
        look.started()
        look.update(isOn: true, status: CloudSyncSnapshot(phase: .preparing), hasReview: true, now: start + 1)
        #expect(look.phase == .idle)
    }
}
