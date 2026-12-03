import Testing

@Suite("Phone panel dismissal")
struct PanelDismissalTests {
    @Test("The first pick runs after dismissal and runs only once")
    func firstPick() {
        var dismissal = PanelDismissal()
        var picks: [String] = []

        let acceptedFirst = dismissal.begin { picks.append("First") }
        let acceptedSecond = dismissal.begin { picks.append("Second") }
        let acceptedCancel = dismissal.begin(then: nil)
        #expect(acceptedFirst)
        #expect(!acceptedSecond)
        #expect(!acceptedCancel)
        #expect(picks.isEmpty)

        dismissal.finish()?()
        dismissal.finish()?()
        #expect(picks == ["First"])
    }

    @Test("A scrim tap wins over a later pick, and the next panel can pick")
    func scrimTap() {
        var dismissal = PanelDismissal()
        var picked = false

        let acceptedScrim = dismissal.begin(then: nil)
        let acceptedLatePick = dismissal.begin { picked = true }
        #expect(acceptedScrim)
        #expect(!acceptedLatePick)
        dismissal.finish()?()
        #expect(!picked)

        let acceptedNextPick = dismissal.begin { picked = true }
        #expect(acceptedNextPick)
        dismissal.finish()?()
        #expect(picked)
    }
}
