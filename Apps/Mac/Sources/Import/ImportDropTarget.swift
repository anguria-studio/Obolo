import AppKit
import SwiftUI
import UniformTypeIdentifiers
import OboloImport

/// The main window's one drop destination in the preview: files for Import to read, and an
/// Obolo backup for the Import CSV sheet as before. While files Import would read hover, the
/// window dims under the drop overlay. What a drop does is `ImportDrop.action`; the words are
/// `MailFinderPresentation.dropOverlay`.
struct ImportDropTarget: ViewModifier {
    let model: AppModel
    @State private var drag = ImportDragState()

    func body(content: Content) -> some View {
        content
            .overlay {
                if drag.isTargeted, let files = drag.files,
                   let overlay = MailFinderPresentation.dropOverlay(files, canRead: canRead, screen: screen) {
                    ImportDropOverlay(overlay: overlay)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: drag.isTargeted)
            .onDrop(of: [.fileURL], delegate: ImportDropDelegate(model: model, drag: drag,
                                                                 canRead: { canRead }, screen: { screen }))
    }

    /// Add files… would work now: no read under way, the library loaded, no recovery screen
    /// and no sheet open.
    private var canRead: Bool {
        model.mailImport.canChooseFiles && model.isImportLibraryLoaded && !model.hasImportStoreRecovery
            && !model.isFormPresented
    }

    private var screen: ImportDrop.Screen {
        guard model.isShowingImport, !model.hasImportStoreRecovery else { return .elsewhere }
        switch model.mailImport.page {
        case .results: return .importResults
        case .start: return .importStart
        case .account: return .importAccount
        }
    }
}

/// The drag over the window: what is known of its files, and whether it is over the window.
@MainActor @Observable
final class ImportDragState {
    /// Nil until the dragged files are known (read from the drag, or loaded from its items).
    var files: [ImportDrop.File]?
    var isTargeted = false
    /// Counts drags, so a late load from an earlier one is ignored.
    @ObservationIgnored var generation = 0

    func reset() {
        files = nil
        isTargeted = false
        generation += 1
    }
}

@MainActor
private struct ImportDropDelegate: DropDelegate {
    let model: AppModel
    let drag: ImportDragState
    let canRead: () -> Bool
    let screen: () -> ImportDrop.Screen

    func validateDrop(info: DropInfo) -> Bool {
        guard info.hasItemsConforming(to: [.fileURL]) else { return false }
        drag.generation += 1
        drag.files = nil
        if let urls = Self.dragURLs() {
            let files = urls.map { ImportDrop.file(at: $0, sniff: true) }
            drag.files = files
            return ImportDrop.accepts(files, canRead: canRead(), screen: screen())
        }
        // The drag pasteboard gave nothing: load the items, and decide once they are known.
        let generation = drag.generation
        let providers = info.itemProviders(for: [.fileURL])
        Task { @MainActor [drag] in
            let urls = await Self.loadURLs(providers)
            guard drag.generation == generation else { return }
            drag.files = urls.map { ImportDrop.file(at: $0, sniff: true) }
        }
        return true
    }

    func dropEntered(info: DropInfo) {
        drag.isTargeted = true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        // Still loading: taken for now; the drop itself decides again.
        guard let files = drag.files else { return DropProposal(operation: .copy) }
        let accepts = ImportDrop.accepts(files, canRead: canRead(), screen: screen())
        return DropProposal(operation: accepts ? .copy : .forbidden)
    }

    func dropExited(info: DropInfo) {
        drag.reset()
    }

    func performDrop(info: DropInfo) -> Bool {
        // The read's clock starts at the drop, before the files are loaded or opened.
        let dropped = Date()
        drag.reset()
        if let urls = Self.dragURLs() {
            return perform(urls, droppedAt: dropped)
        }
        // The answer has to be given now; a drop that turns out to hold nothing does nothing.
        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }
        Task { @MainActor in
            let urls = await Self.loadURLs(providers)
            perform(urls, droppedAt: dropped)
        }
        return true
    }

    /// Reads each dropped CSV's header now that the drop has granted access, then does what
    /// `ImportDrop.action` says. False when nothing is done, so the item goes back.
    @discardableResult
    private func perform(_ urls: [URL], droppedAt: Date) -> Bool {
        let files = urls.map { ImportDrop.file(at: $0, sniff: true) }
        switch ImportDrop.action(files, canRead: canRead(), screen: screen()) {
        case .refuse:
            return false
        case .openBackup(let index):
            ImportCoordinator.preview(url: urls[index], model: model)
            return true
        case .read(let indices, let opensImport):
            if opensImport { model.openImport() }
            model.mailImport.readFiles(indices.map { urls[$0] }, startedAt: droppedAt)
            return true
        }
    }

    /// The dragged file URLs, read from the drag pasteboard: synchronous, so known while the
    /// drag hovers. Nil when it holds none.
    private static func dragURLs() -> [URL]? {
        let objects = NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self],
                                                           options: [.urlReadingFileURLsOnly: true])
        let urls = (objects as? [URL] ?? []).map { ($0 as NSURL).filePathURL ?? $0 }
        return urls.isEmpty ? nil : urls
    }

    /// The file URLs the drag's items hold, loaded one by one.
    private static func loadURLs(_ providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                    continuation.resume(returning: data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
                }
            }
            if let url { urls.append(url) }
        }
        return urls
    }
}

/// The window dimmed under `bg100` at 90%, a marching dashed outline 10pt in, and in the
/// middle the documents tile, what the drop does and where the files go.
private struct ImportDropOverlay: View {
    let overlay: MailFinderPresentation.DropOverlay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Sans 20/26 medium, tracked in a little: the board's title.
    private static let titleStyle = DSTextStyle(face: DSFonts.sansMedium, size: 20, lineHeight: 26, tracking: -0.2,
                                                uppercase: false, tabular: false)

    var body: some View {
        ZStack {
            if #available(macOS 26.0, *) {
                ConcentricRectangle()
                    .fill(DS.Palette.bg100.opacity(0.9))
            } else {
                Rectangle()
                    .fill(DS.Palette.bg100.opacity(0.9))
            }
            outline
                .padding(10)
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(DS.Palette.accent)
                    .frame(width: 56, height: 56)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(DS.Palette.accentTint))
                    .accessibilityHidden(true)
                Text(overlay.title)
                    .dsStyle(Self.titleStyle)
                    .foregroundStyle(DS.Palette.ink)
                    .multilineTextAlignment(.center)
                    .padding(.top, 18)
                Text(overlay.label)
                    .dsStyle(.label)
                    .font(DSFonts.font(DSFonts.monoMedium, size: 11))
                    .foregroundStyle(DS.Palette.inkMuted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)
            }
            .padding(.horizontal, 80)
            .accessibilityElement(children: .combine)
        }
        // Out to the window's own edges, under the top bar, as the sheets' scrim is.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        // A drag never clicks: the overlay only shows while one hovers.
        .allowsHitTesting(false)
        // The board's polite live region: VoiceOver says what a drop would do.
        .onAppear { announce() }
        .onChange(of: overlay.title) { _, _ in announce() }
    }

    /// The dashes march 20pt a second, linear and forever; still with Reduce Motion.
    private var outline: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let phase = reduceMotion ? 0 : -(context.date.timeIntervalSinceReferenceDate * 20)
                .truncatingRemainder(dividingBy: 10)
            let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            shape.fill(DS.Palette.accent.opacity(0.05))
                .overlay(shape.stroke(DS.Palette.accent,
                                      style: StrokeStyle(lineWidth: 1.5, dash: [6, 4], dashPhase: phase)))
        }
    }

    private func announce() {
        AccessibilityNotification.Announcement(overlay.title).post()
    }
}
