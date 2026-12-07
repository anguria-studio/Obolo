import AppKit
import SwiftUI
import OboloCore
import OboloImport

/// Where the New subscription sheet's Name field is, so the suggestion panel can be drawn
/// under it, above the scrolling cards and not clipped by them.
struct NameFieldAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

/// The services matching the name typed so far, under the Name field. It only draws:
/// `ServiceSuggest` decides the rows and the highlight, and the sheet handles keys and picks.
/// Rows are not buttons, so a click never takes the keyboard from the Name field.
struct ServiceSuggestPanel: View {
    let rows: [ServiceCatalog.Suggestion]
    let highlighted: Int
    /// The user's category a pick would fill.
    let category: (ServiceCatalog.Service) -> OboloCore.Category?
    let logo: (String) -> (logo: NSImage, dark: NSImage?)?
    let onHover: (Int) -> Void
    let onPick: (Int) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.service.name) { index, row in
                ServiceSuggestRow(row: row, isHighlighted: index == highlighted, category: category(row.service),
                                  logo: logo(row.service.website))
                    .onHover { if $0 { onHover(index) } }
                    .onTapGesture { onPick(index) }
                    .accessibilityAction { onPick(index) }
            }
            HStack(spacing: 14) {
                ForEach(ServiceSuggest.hints, id: \.self) { Text($0) }
            }
            .dsStyle(.labelSmall)
            .foregroundStyle(DS.Palette.inkDisabled)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 8, leading: 10, bottom: 2, trailing: 10))
            .overlay(alignment: .top) { Rectangle().fill(DS.Palette.line).frame(height: 1) }
            .padding(.top, 4)
            .accessibilityHidden(true)
        }
        .padding(6)
        .frame(width: 400)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(DS.Palette.bg300))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(DS.Palette.lineStrong, lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 20, x: 0, y: 18)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        // A click on the panel's padding or hints does nothing, and never reaches the sheet.
        .onTapGesture {}
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ServiceSuggest.listName)
    }
}

private struct ServiceSuggestRow: View {
    let row: ServiceCatalog.Suggestion
    let isHighlighted: Bool
    let category: OboloCore.Category?
    let logo: (logo: NSImage, dark: NSImage?)?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            tile
            // The name takes the width it needs first and is cut only when it alone is
            // wider than the row; the category has what is left.
            name
                .layoutPriority(1)
            if let category {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(DS.category(category.tint))
                        .frame(width: 7, height: 7)
                    // With little room the label is cut, never the dot.
                    Text(category.name)
                        .dsStyle(.labelSmall)
                        .foregroundStyle(DS.Palette.inkMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(isHighlighted ? DS.Palette.bg400 : Color.clear))
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ServiceSuggest.accessibilityLabel(row, category: category?.name ?? ""))
        .accessibilityAddTraits(isHighlighted ? [.isButton, .isSelected] : .isButton)
    }

    /// `before` and `after` muted, the part that matched in `ink` medium.
    private var name: some View {
        let match = Text(row.match).font(DSFonts.font(DSFonts.sansMedium, size: 15)).foregroundStyle(DS.Palette.ink)
        return Text("\(row.before)\(match)\(row.after)")
            .font(DSFonts.font(DSFonts.sansRegular, size: 15))
            .foregroundStyle(DS.Palette.inkMuted)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(height: 20)
    }

    private var tile: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return ZStack {
            shape.fill(DS.Palette.bg200)
            if let logo {
                Image(nsImage: colorScheme == .dark ? logo.dark ?? logo.logo : logo.logo)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Text(ServiceSuggest.initial(row.service))
                    .font(DSFonts.font(DSFonts.monoMedium, size: 12))
                    .foregroundStyle(DS.Palette.inkMuted)
            }
        }
        .frame(width: 26, height: 26)
        .clipShape(shape)
        .overlay(shape.strokeBorder(DS.Palette.line, lineWidth: 1))
    }
}

/// Hands the panel the keys it answers while it shows, before the sheet sees them: Esc
/// must not close the sheet, and ↑ ↓ ↩ must not reach the field. The Name field keeps the
/// keyboard throughout; every other key goes on as usual.
@MainActor
final class ServiceSuggestKeys {
    private var monitor: Any?
    /// True when the panel used the key.
    private var handler: (@MainActor (ServiceSuggest.Key) -> Bool)?

    func start(_ handler: @escaping @MainActor (ServiceSuggest.Key) -> Bool) {
        self.handler = handler
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let others = !event.modifierFlags.intersection([.command, .option, .control]).isEmpty
            let keyCode = event.keyCode
            let used = MainActor.assumeIsolated { () -> Bool in
                guard let self, let handler = self.handler,
                      let key = ServiceSuggest.Key(keyCode: keyCode, withModifier: others) else { return false }
                return handler(key)
            }
            return used ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        handler = nil
    }
}
