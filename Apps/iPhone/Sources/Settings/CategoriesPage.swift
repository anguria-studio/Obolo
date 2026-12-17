import OboloCore
import SwiftUI
import UIKit

/// Settings › Categories.
struct CategoriesPage: View {
    let model: Library
    let write: SettingsWrite

    @State private var frames: [OboloCore.Category.ID: CGRect] = [:]
    @State private var open: CategoryRoute?
    @State private var addsCategory = false
    @State private var newCategory: OboloCore.Category.ID?
    @State private var dragged: OboloCore.Category.ID?
    @State private var dragOffset: CGFloat = 0
    /// The order as dropped, until the write has landed.
    @State private var dropped: [OboloCore.Category.ID]?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A row's height, every row the same so that a dragged one finds its place: taller
    /// with Larger Text.
    @ScaledMetric(relativeTo: .subheadline) private var pitch: CGFloat = 48
    private static let space = "categories"

    private var categories: [OboloCore.Category] {
        let stored = model.document.orderedCategories
        guard let dropped, Set(dropped) == Set(stored.map(\.id)) else { return stored }
        return dropped.compactMap { id in stored.first { $0.id == id } }
    }

    var body: some View {
        let categories = categories
        SettingsPage(title: "Categories", onClose: nil) {
            CircleButton(symbol: "plus", label: "Add category", tint: DesignSystem.Palette.accent) { add() }
                .disabled(addsCategory || newCategory != nil)
                .accessibilityIdentifier("categories-add")
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                VStack(spacing: 0) {
                    ForEach(Array(categories.enumerated()), id: \.element.id) { index, category in
                        row(category, at: index, of: categories)
                    }
                }
                .coordinateSpace(.named(Self.space))
                .phoneCard()
                Text("Tap to change the name or colour. Drag to reorder.")
                    .font(DesignSystem.font(.sans, 13))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .padding(.horizontal, 16)
            }
        }
        .onChange(of: model.document.categories) { _, stored in
            dropped = nil
            if let newCategory, !stored.contains(where: { $0.id == newCategory }) { self.newCategory = nil }
        }
        .phonePanelWithSpotlight($open, anchor: \.anchor, onDismiss: showNewCategory) { route in
            if let category = model.document.category(id: route.id) {
                CategoryRow(category: category, count: model.document.subscriptionCount(in: category))
                    .frame(width: route.anchor.width, height: route.anchor.height)
                    .background(DesignSystem.Palette.bg200)
            }
        } panel: { route, close in
            CategoryPanel(model: model, id: route.id, isNew: route.isNew, width: route.anchor.width, write: write, onClose: close)
        }
    }

    private func row(_ category: OboloCore.Category, at index: Int, of categories: [OboloCore.Category]) -> some View {
        let isDragged = category.id == dragged
        return Button {
            if !addsCategory, newCategory == nil { show(category.id) }
        } label: {
            CategoryRow(category: category, count: model.document.subscriptionCount(in: category))
                .background {
                    if isDragged {
                        // Picked up: opaque, so that the rows under it disappear.
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(DesignSystem.Palette.bg300)
                            .strokeBorder(DesignSystem.Palette.lineStrong, lineWidth: 1)
                            .padding(2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(CategoryRowStyle(isPlain: isDragged))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            frames[category.id] = frame
            if newCategory == category.id { showNewCategory() }
        }
        .accessibilityLabel(Text(verbatim: spoken(category)))
        .accessibilityAction(named: "Move Up") { step(index, by: -1, of: categories.count) }
        .accessibilityAction(named: "Move Down") { step(index, by: 1, of: categories.count) }
        .accessibilityIdentifier("category-row-\(category.name)")
        .overlay(alignment: .trailing) {
            Color.clear
                .frame(width: 52, height: pitch)
                .contentShape(Rectangle())
                .highPriorityGesture(grip(category.id, categories))
                .accessibilityHidden(true)
        }
        .overlay(alignment: .top) {
            if index > 0 { DesignSystem.Palette.line.frame(height: 1) }
        }
        .frame(height: pitch)
        .offset(y: isDragged ? dragOffset : shift(at: index, categories))
        .zIndex(isDragged ? 1 : 0)
        .animation(isDragged || reduceMotion || dragged == nil ? nil : .easeOut(duration: 0.15), value: target(categories))
    }

    private func spoken(_ category: OboloCore.Category) -> String {
        let count = model.document.subscriptionCount(in: category)
        return count == 0 ? category.name : "\(category.name), \(count) \(count == 1 ? "subscription" : "subscriptions")"
    }

    // MARK: Moving, as the Mac's list does

    private func source(_ categories: [OboloCore.Category]) -> Int? {
        dragged.flatMap { id in categories.firstIndex { $0.id == id } }
    }

    private func target(_ categories: [OboloCore.Category]) -> Int? {
        guard let source = source(categories) else { return nil }
        return min(max(source + Int((dragOffset / pitch).rounded()), 0), categories.count - 1)
    }

    /// The rows between the gap and where the dragged one would land step aside.
    private func shift(at index: Int, _ categories: [OboloCore.Category]) -> CGFloat {
        guard let source = source(categories), let target = target(categories) else { return 0 }
        if source < target, (source + 1...target).contains(index) { return -pitch }
        if target < source, (target..<source).contains(index) { return pitch }
        return 0
    }

    private func grip(_ id: OboloCore.Category.ID, _ categories: [OboloCore.Category]) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
            .onChanged { value in
                if dragged != id {
                    dragged = id
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                }
                guard let source = source(categories) else { return }
                let before = target(categories)
                dragOffset = min(max(value.translation.height, -CGFloat(source) * pitch), CGFloat(categories.count - 1 - source) * pitch)
                if target(categories) != before { UISelectionFeedbackGenerator().selectionChanged() }
            }
            .onEnded { _ in
                let from = source(categories), to = target(categories)
                // No animation: every row is already drawn where it lands.
                Panels.withoutAnimation {
                    if let from, let to, from != to { move(from, to: to, categories) }
                    dragged = nil
                    dragOffset = 0
                }
            }
    }

    private func move(_ from: Int, to: Int, _ categories: [OboloCore.Category]) {
        var order = categories.map(\.id)
        order.insert(order.remove(at: from), at: to)
        dropped = order
        write { try await model.moveCategory(from: from, to: to > from ? to + 1 : to) }
    }

    private func step(_ index: Int, by delta: Int, of count: Int) {
        let to = index + delta
        guard (0..<count).contains(to) else { return }
        move(index, to: to, categories)
    }

    // MARK: Opening

    private func show(_ id: OboloCore.Category.ID, isNew: Bool = false) {
        guard let anchor = frames[id] else { return }
        Panels.withoutAnimation { open = CategoryRoute(id: id, anchor: anchor, isNew: isNew) }
    }

    private func add() {
        guard !addsCategory, newCategory == nil else { return }
        addsCategory = true
        write {
            defer { addsCategory = false }
            let new = try await model.addCategory()
            guard model.document.category(id: new.id) != nil else { return }
            newCategory = new.id
            showNewCategory()
        }
    }

    private func showNewCategory() {
        guard let id = newCategory, open == nil, frames[id] != nil else { return }
        newCategory = nil
        show(id, isNew: true)
    }

    private struct CategoryRoute: Identifiable {
        let id: OboloCore.Category.ID
        let anchor: CGRect
        let isNew: Bool
    }
}

/// A square, a name, how many, and what to drag it by.
private struct CategoryRow: View {
    let category: OboloCore.Category
    let count: Int

    var body: some View {
        HStack(spacing: 12) {
            CategoryPatch(hue: category.tint, size: 12, radius: 3)
            Text(verbatim: category.name)
                .font(DesignSystem.font(.sans, 15))
                .foregroundStyle(DesignSystem.Palette.ink)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if count > 0 {
                Text(verbatim: "\(count)")
                    .font(DesignSystem.font(.mono, 13))
                    .monospacedDigit()
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
            }
            Image(systemName: "line.2.horizontal")
                .phoneSymbol(13)
                .foregroundStyle(DesignSystem.Palette.inkDisabled)
                .frame(minWidth: 16)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .accessibilityElement(children: .ignore)
    }
}

private struct CategoryRowStyle: ButtonStyle {
    let isPlain: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(configuration.isPressed && !isPlain ? DesignSystem.Palette.bg300 : .clear)
    }
}

private struct CategoryPatch: View {
    let hue: CategoryHue
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(DesignSystem.category(hue))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// A category's name and its colour, and the way to delete it.
private struct CategoryPanel: View {
    let model: Library
    let id: OboloCore.Category.ID
    let isNew: Bool
    let width: CGFloat
    let write: SettingsWrite
    let onClose: PanelClose

    @State private var name: String
    @State private var selection: TextSelection?
    @State private var selectsName = false
    @State private var confirms = false
    @State private var isDeleting = false
    @FocusState private var isNaming: Bool
    @Environment(\.phonePanelIsOpen) private var isPanelOpen

    init(
        model: Library, id: OboloCore.Category.ID, isNew: Bool, width: CGFloat, write: @escaping SettingsWrite, onClose: PanelClose
    ) {
        self.model = model
        self.id = id
        self.isNew = isNew
        self.width = width
        self.write = write
        self.onClose = onClose
        _name = State(initialValue: model.document.category(id: id)?.name ?? "")
    }

    private var category: OboloCore.Category { model.document.category(id: id) ?? .unknown }

    var body: some View {
        let category = category
        FormPanelBox(title: category.name, identifier: "category-panel", onClose: { onClose() }) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    CategoryPatch(hue: category.tint, size: 12, radius: 3)
                    TextField("", text: $name, selection: $selection, prompt: Text("Name").foregroundStyle(DesignSystem.Palette.inkDisabled))
                        .font(DesignSystem.font(.sans, 17))
                        .foregroundStyle(DesignSystem.Palette.ink)
                        .tint(DesignSystem.Palette.accent)
                        .submitLabel(.done)
                        .focused($isNaming)
                        .frame(minHeight: 54)
                        .accessibilityLabel("Name")
                        .accessibilityIdentifier("category-name")
                }
                .padding(.horizontal, 16)
                line
                hues(category)
                line
                pills(category)
            }
            .frame(width: width)
        }
        .onChange(of: isPanelOpen, initial: true) { _, isOpen in
            guard isNew, isOpen else { return }
            selectsName = true
            isNaming = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
            guard selectsName, let field = note.object as? UITextField, field.isFirstResponder else { return }
            // Let UIKit finish focusing the field before sending it a selection.
            Task { selectNewName() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
            selectNewName()
            selectsName = false
        }
        .onChange(of: name) { _, _ in selectsName = false }
        .onChange(of: isNaming) { _, now in if !now { keepName() } }
        .onDisappear(perform: keepName)
        .confirmationDialog("Delete “\(category.name)”?", isPresented: $confirms, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                onClose(onAccept: { isDeleting = true }) {
                    write { try await model.deleteCategory(id) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: model.document.deleteMessage(for: category))
        }
    }

    private var line: some View { DesignSystem.Palette.line.frame(height: 1) }

    private func selectNewName() {
        guard selectsName, isPanelOpen, isNaming else { return }
        selection = TextSelection(range: name.startIndex..<name.endIndex)
    }

    private func keepName() {
        guard !isDeleting else { return }
        let kept = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kept.isEmpty else {
            if !confirms { name = category.name }
            return
        }
        guard kept != category.name, model.document.category(id: id) != nil else { return }
        write { try await model.renameCategory(id, to: kept) }
    }

    private func hues(_ category: OboloCore.Category) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 6), spacing: 0) {
            ForEach(CategoryHue.allCases, id: \.self) { hue in
                let isCurrent = hue == category.tint
                Button {
                    guard !isCurrent else { return }
                    UISelectionFeedbackGenerator().selectionChanged()
                    write { try await model.setCategoryHue(hue, of: id) }
                } label: {
                    CategoryPatch(hue: hue, size: 26, radius: 6)
                        .overlay {
                            if isCurrent {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(DesignSystem.Palette.ink, lineWidth: 1.5)
                                    .padding(-4.5)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: hue.displayName))
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .accessibilityIdentifier("hue-\(hue.rawValue)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    /// Delete, where it may go, and Done.
    private func pills(_ category: OboloCore.Category) -> some View {
        HStack(spacing: 8) {
            if model.document.canDelete(category) {
                Button { confirms = true } label: { Text(verbatim: "Delete") }
                    .buttonStyle(FormPillStyle(isDestructive: true))
                    .accessibilityLabel(Text(verbatim: "Delete category"))
                    .accessibilityIdentifier("category-delete")
            }
            Spacer(minLength: 0)
            Button { onClose() } label: { Text(verbatim: "Done") }
                .buttonStyle(FormPillStyle(isPrimary: true))
                .accessibilityLabel(Text(verbatim: "Done"))
                .accessibilityIdentifier("category-done")
        }
        .padding(.horizontal, 16)
        // The pills' touch reaches 6 pt past what is drawn.
        .padding(.vertical, 6)
    }
}
