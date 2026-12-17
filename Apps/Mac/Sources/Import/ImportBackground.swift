import AppKit
import SwiftUI
import OboloCore
import OboloImport

/// The bottom bar's status line gives way to Import's chip while a scan reads, or after one
/// ended out of sight until Import is opened. Only off a subscription's detail, whose line
/// is its reminder.
struct ImportChipSlot: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        if !model.isShowingSubscriptionDetail, let chip = model.mailImport.chip(model) {
            ImportChip(chip: chip) { model.openImport() }
        } else {
            content
        }
    }
}

/// A 34pt capsule that opens Import. Reading: the pulsing mail icon, "READING MAIL · 2 FOUND",
/// 28 ticks over the rest of the width and the percentage. Done: the accent dot,
/// "MAIL READ · 6 FOUND · 2 TO CHECK" and "REVIEW ›".
struct ImportChip: View {
    let chip: MailFinderPresentation.Chip
    let open: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                switch chip {
                case .reading(_, _, let lit, let files):
                    Image(systemName: files ? "doc.text" : "envelope")
                        .font(.system(size: 12, weight: .regular))
                        .frame(width: 14, height: 14)
                        .finderPulse()
                    label.fixedSize()
                    ChipTicks(lit: lit)
                    if let percent = chip.percentText {
                        mono(Text(percent)).foregroundStyle(DS.Palette.ink).fixedSize()
                    }
                case .done:
                    Circle()
                        .fill(DS.Palette.accent)
                        .frame(width: 6, height: 6)
                        .padding(.leading, 4)
                        .padding(.trailing, 2)
                    label
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let trailing = chip.trailing {
                        mono(Text(trailing)).foregroundStyle(DS.Palette.ink).fixedSize()
                    }
                }
            }
            .foregroundStyle(DS.Palette.inkMuted)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: DS.Size.control)
            .background(Capsule().fill(DS.Palette.bg200))
            .overlay(Capsule().strokeBorder(isHovering ? DS.Palette.lineStrong : DS.Palette.line, lineWidth: DS.hairline))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .dsFocusRing(Capsule())
        .help(chip.trailing == nil ? "Back to Import" : "Open Import")
        .accessibilityLabel(chip.accessibility)
        .accessibilityIdentifier("window.importChip")
    }

    /// The mono label, its values in `ink`.
    private var label: some View {
        mono(chip.runs.reduce(Text(verbatim: "")) { text, run in
            run.isValue ? Text("\(text)\(Text.ink(run.text))") : Text("\(text)\(Text(verbatim: run.text))")
        })
    }

    private func mono(_ text: Text) -> some View {
        text
            .dsStyle(.label)
            .font(DSFonts.font(DSFonts.monoMedium, size: 11))
    }
}

/// The chip's 28 ticks, 10pt high with 2pt gaps; while the amount of work is unknown they
/// pulse together, as Import's bar does.
private struct ChipTicks: View {
    let lit: Int?
    private let count = MailFinderPresentation.chipTickCount

    var body: some View {
        Group {
            if let lit {
                ticks { $0 < lit ? DS.Palette.accent : DS.Palette.bg400 }
            } else {
                ticks { _ in DS.Palette.bg400 }.finderPulse()
            }
        }
        .frame(minWidth: 40, maxWidth: .infinity)
        .frame(height: 10)
        .accessibilityHidden(true)
    }

    private func ticks(_ color: @escaping (Int) -> Color) -> some View {
        HStack(spacing: 2) {
            ForEach(0..<count, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1).fill(color(index))
            }
        }
    }
}

// MARK: - Dock

/// The app icon in the Dock with a thin progress bar while a scan reads. Cleared the moment
/// the scan ends, is stopped or fails. Redrawn only when the whole percent changes.
@MainActor
final class ImportDockProgress: ImportDockSink {
    private var view: DockProgressView?
    /// The percent drawn; -1 while the amount of work is unknown.
    private var drawn: Int?

    func show(_ fraction: Double?) {
        let step = fraction.map { Int(($0 * 100).rounded(.down)) } ?? -1
        guard step != drawn else { return }
        let size = NSApp.dockTile.size
        let frame = NSRect(origin: .zero, size: size.width > 0 && size.height > 0 ? size : NSSize(width: 128, height: 128))
        let view = view ?? DockProgressView(frame: frame)
        if self.view == nil {
            self.view = view
            NSApp.dockTile.contentView = view
        }
        view.fraction = fraction
        drawn = step
        NSApp.dockTile.display()
    }

    func clear() {
        guard view != nil else { return }
        view = nil
        drawn = nil
        NSApp.dockTile.contentView = nil
        NSApp.dockTile.display()
    }
}

private final class DockProgressView: NSView {
    var fraction: Double?

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)
        let inset = bounds.width * 0.14
        let height = max(6, bounds.height * 0.07)
        let track = NSRect(x: inset, y: bounds.height * 0.1, width: bounds.width - 2 * inset, height: height)
        NSColor.black.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: track, xRadius: height / 2, yRadius: height / 2).fill()
        guard let fraction, fraction > 0 else { return }
        var fill = track.insetBy(dx: 1, dy: 1)
        fill.size.width = max(fill.height, fill.width * min(1, fraction))
        NSColor(DS.Palette.accent).setFill()
        NSBezierPath(roundedRect: fill, xRadius: fill.height / 2, yRadius: fill.height / 2).fill()
    }
}
