/// Keeps the first close request until its cover has dismissed, including a close with no action.
struct PanelDismissal {
    private var isClosing = false
    private var action: (() -> Void)?

    mutating func begin(then action: (() -> Void)?) -> Bool {
        guard !isClosing else { return false }
        isClosing = true
        self.action = action
        return true
    }

    mutating func finish() -> (() -> Void)? {
        let action = action
        self = Self()
        return action
    }
}
