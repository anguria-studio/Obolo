import OboloCore
import OboloImport
import SwiftUI
import UIKit

// MARK: - Sheet Header

/// Top navigation bar inside the Import sheet: 40pt circle close/back button, centered title,
/// and an optional trailing control (such as the Search magnifier on Results).
struct ImportSheetHeader<Trailing: View>: View {
    let title: String
    let isBack: Bool
    let onLeading: () -> Void
    @ViewBuilder let trailing: () -> Trailing

    init(
        _ title: String,
        isBack: Bool = false,
        onLeading: @escaping () -> Void,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.isBack = isBack
        self.onLeading = onLeading
        self.trailing = trailing
    }

    var body: some View {
        ZStack {
            Text(verbatim: title)
                .font(DesignSystem.font(.sansMedium, 17))
                .foregroundStyle(DesignSystem.Palette.ink)
                .lineLimit(1)
                .padding(.horizontal, 54)
                .accessibilityAddTraits(.isHeader)
            HStack {
                CircleButton(
                    symbol: isBack ? "chevron.left" : "xmark",
                    label: isBack ? "Back" : "Close",
                    action: onLeading
                )
                .accessibilityIdentifier(isBack ? "import-back" : "import-close")
                Spacer()
                trailing()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }
}

extension ImportSheetHeader where Trailing == EmptyView {
    init(_ title: String, isBack: Bool = false, onLeading: @escaping () -> Void) {
        self.init(title, isBack: isBack, onLeading: onLeading) { EmptyView() }
    }
}

// MARK: - Tiles & Markers

/// Category square (or neutral grey square for Not subscriptions).
/// Matches the design system's 8×8pt marker with 2pt radius (`--radius-mark`).
struct ImportCategoryMarker: View {
    var hue: CategoryHue?
    var neutral = false

    var body: some View {
        if let hue {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(DesignSystem.category(hue))
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        } else if neutral {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(DesignSystem.Palette.inkDisabled)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        }
    }
}

/// Merchant/candidate tile: stored `SubscriptionIcon`, fetched `MailFinderLogos` image (respecting dark
/// mode), or a quiet initial tile on `bg300`.
struct ImportMerchantTile: View {
    let name: String
    var stored: Subscription? = nil
    var logo: (logo: UIImage, dark: UIImage?)? = nil
    var size: CGFloat = 34

    @Environment(\.colorScheme) private var colorScheme

    private var radius: CGFloat { (size / 4).rounded() }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

    var body: some View {
        if let stored {
            SubscriptionIcon(subscription: stored, size: size)
        } else if let resolved = resolvedLogo {
            Image(uiImage: resolved.image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: resolved.isOnTile ? .fit : .fill)
                .padding(resolved.isOnTile ? size * 0.14 : 0)
                .frame(width: size, height: size)
                .background(resolved.isOnTile ? DesignSystem.Palette.bg300 : .white)
                .clipShape(shape)
                .overlay(shape.strokeBorder(DesignSystem.Palette.line, lineWidth: resolved.isOnTile || colorScheme == .light ? 1 : 0))
                .accessibilityHidden(true)
        } else {
            Text(verbatim: SubscriptionIcon.letter(of: name))
                .font(DesignSystem.fixedFont(.monoMedium, (size * 0.37).rounded()))
                .foregroundStyle(DesignSystem.Palette.ink)
                .frame(width: size, height: size)
                .background(shape.fill(DesignSystem.Palette.bg300))
                .overlay(shape.strokeBorder(DesignSystem.Palette.line, lineWidth: 1))
                .accessibilityHidden(true)
        }
    }

    private var resolvedLogo: (image: UIImage, isOnTile: Bool)? {
        guard let logo else { return nil }
        if colorScheme == .dark, let dark = logo.dark {
            return (dark, true)
        }
        return (logo.logo, false)
    }
}

/// Source tile for Reading & Account cards: provider logo, file-type badge (`CSV`/`PDF`),
/// envelope icon, or document icon.
struct ImportSourceTile: View {
    enum Kind {
        case provider(name: String, logo: (logo: UIImage, dark: UIImage?)?)
        case envelope
        case fileBadge(String)
        case document
    }

    let kind: Kind
    var size: CGFloat = 34

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: (size / 4).rounded(), style: .continuous) }

    var body: some View {
        switch kind {
        case .provider(let name, let logo):
            ImportMerchantTile(name: name, logo: logo, size: size)
        case .envelope:
            Image(systemName: "envelope.open")
                .font(.system(size: size * 0.46, weight: .light))
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .frame(width: size, height: size)
                .background(shape.fill(DesignSystem.Palette.bg300))
                .overlay(shape.strokeBorder(DesignSystem.Palette.line, lineWidth: 1))
                .accessibilityHidden(true)
        case .fileBadge(let label):
            Text(verbatim: label)
                .font(DesignSystem.fixedFont(.monoMedium, 9.5))
                .tracking(0.5)
                .foregroundStyle(DesignSystem.Palette.ink)
                .frame(width: size, height: size)
                .background(shape.fill(DesignSystem.Palette.bg300))
                .overlay(shape.strokeBorder(DesignSystem.Palette.line, lineWidth: 1))
                .accessibilityHidden(true)
        case .document:
            Image(systemName: "doc.text")
                .font(.system(size: size * 0.46, weight: .light))
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .frame(width: size, height: size)
                .background(shape.fill(DesignSystem.Palette.bg300))
                .overlay(shape.strokeBorder(DesignSystem.Palette.line, lineWidth: 1))
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Step Badge

/// Numbered step circle (`1`, `2`, `3`) that transitions to a checkmark (`✓`) once done.
struct ImportStepBadge: View {
    let number: Int
    let isDone: Bool

    var body: some View {
        Group {
            if isDone {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DesignSystem.Palette.positive)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(DesignSystem.Palette.positive.opacity(0.14)))
                    .overlay(Circle().strokeBorder(DesignSystem.Palette.positive.opacity(0.45), lineWidth: 1))
            } else {
                Text(verbatim: "\(number)")
                    .font(DesignSystem.fixedFont(.monoMedium, 12))
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .frame(width: 26, height: 26)
                    .overlay(Circle().strokeBorder(DesignSystem.Palette.lineStrong, lineWidth: 1))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Segmented Tick Progress Bar (Screens 67 & 70)

/// 48-tick vertical bar progress indicator matching the design's instrument ruler:
/// - Determinate fill for email / multi-file progress
/// - Pulsing sweep wave for indeterminate single-file CSV / PDF reading
/// - Gentle pulse while searching headers
struct ImportTickBar: View {
    let progress: MailFinderPresentation.Progress
    let startedAt: Date?
    var tickCount: Int = 44

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let mode = MailFinderPresentation.tickBar(progress, reduceMotion: reduceMotion, count: tickCount)
        Group {
            switch mode {
            case .filled(let lit):
                HStack(spacing: 2) {
                    ForEach(0..<tickCount, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(index < lit ? DesignSystem.Palette.accent : DesignSystem.Palette.bg400)
                            .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)
                    }
                }
            case .still:
                HStack(spacing: 2) {
                    ForEach(0..<tickCount, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(DesignSystem.Palette.accentTint)
                            .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)
                    }
                }
            case .sweep:
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    let elapsed = max(0, context.date.timeIntervalSince(startedAt ?? context.date))
                    HStack(spacing: 2) {
                        ForEach(0..<tickCount, id: \.self) { index in
                            let level = MailFinderPresentation.sweepLevel(tick: index, seconds: elapsed)
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(DesignSystem.Palette.bg400)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                        .fill(DesignSystem.Palette.accent)
                                        .opacity(level)
                                }
                                .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)
                        }
                    }
                }
            case .searching:
                TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { context in
                    let phase = context.date.timeIntervalSinceReferenceDate
                    let pulse = reduceMotion ? 0.55 : 0.35 + 0.45 * (0.5 + 0.5 * sin(phase * 2.4))
                    HStack(spacing: 2) {
                        ForEach(0..<tickCount, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(DesignSystem.Palette.bg400)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                        .fill(DesignSystem.Palette.accent)
                                        .opacity(pulse)
                                }
                                .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Import progress")
        .accessibilityValue(MailFinderPresentation.tickBarValue(progress, count: tickCount))
    }
}

// MARK: - Floating Reading Pill (Screen 68)

/// Liquid Glass status pill shown above the tab bar while a scan runs or has unseen results
/// in the background while the user browses Obolo. Tapping reopens the Import sheet.
struct ImportFloatingPill: View {
    let chip: MailFinderPresentation.Chip
    let onTap: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    private var isScanning: Bool {
        if case .reading = chip { return true }
        return false
    }

    private var fraction: Double? {
        if case .reading(_, let percent, _, _) = chip, let percent {
            return Double(percent) / 100.0
        }
        return nil
    }

    private var labelText: String {
        chip.runs.map(\.text).joined()
    }

    private var dotColor: Color {
        switch chip {
        case .reading:
            return DesignSystem.Palette.accent
        case .done(let ending, _, let toCheck, _):
            if ending == .incomplete || toCheck > 0 { return DesignSystem.Palette.warning }
            if ending == .stopped { return DesignSystem.Palette.inkMuted }
            return DesignSystem.Palette.positive
        }
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                    .opacity(isScanning && !reduceMotion ? (pulse ? 0.35 : 1.0) : 1.0)
                    .onAppear { startPulseIfNeeded() }
                    .onChange(of: isScanning) { _, _ in startPulseIfNeeded() }

                Text(verbatim: labelText)
                    .font(DesignSystem.font(.monoMedium, 11))
                    .tracking(0.88)
                    .textCase(.uppercase)
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .lineLimit(1)

                if let fraction {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(DesignSystem.Palette.bg400)
                            Capsule()
                                .fill(DesignSystem.Palette.accent)
                                .frame(width: max(4, proxy.size.width * min(1, max(0, fraction))))
                        }
                    }
                    .frame(width: 44, height: 4)
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 16)
            .frame(height: 40)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(DesignSystem.Palette.line, lineWidth: 1))
            .shadow(color: DesignSystem.Palette.panelShadow, radius: 14, y: 6)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: labelText))
        .accessibilityHint("Opens Import")
        .accessibilityIdentifier("import-floating-pill")
    }

    private func startPulseIfNeeded() {
        if isScanning, !reduceMotion {
            withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                pulse = true
            }
        } else {
            pulse = false
        }
    }
}

// MARK: - Long-Press + Menu (Screen 60)

/// Floating card menu shown when long-pressing the trailing `+` tab circle.
struct ImportAddLongPressOverlay: View {
    let onNewSubscription: () -> Void
    let onImport: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            DesignSystem.Palette.scrim
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)

            FormCard {
                row(
                    title: "New subscription",
                    subtitle: "Type it in yourself",
                    symbol: "plus",
                    identifier: "add-menu-new",
                    action: onNewSubscription
                )
                row(
                    title: "Import from email or files",
                    subtitle: "Obolo suggests, you add each one",
                    symbol: "envelope",
                    identifier: "add-menu-import",
                    action: onImport
                )
            }
            .frame(width: 292)
            .shadow(color: DesignSystem.Palette.panelShadow, radius: 24, y: 12)
            .padding(.trailing, 16)
            .padding(.bottom, 86)
            .transition(.scale(scale: 0.92, anchor: .bottomTrailing).combined(with: .opacity))
        }
    }

    private func row(
        title: String,
        subtitle: String,
        symbol: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(DesignSystem.font(.sans, 16))
                        .foregroundStyle(DesignSystem.Palette.ink)
                    Text(verbatim: subtitle)
                        .font(DesignSystem.font(.sans, 12))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .frame(width: 24)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}
