import SwiftUI
import AppKit
import VaelenIPC
import VaelenCore

private struct VaelenPopoverReduceMotionKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PopoverContentSizePreferenceKey: PreferenceKey {
    static let defaultValue = CGSize.zero

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        value = nextValue()
    }
}

extension EnvironmentValues {
    var vaelenPopoverReduceMotion: Bool {
        get { self[VaelenPopoverReduceMotionKey.self] }
        set { self[VaelenPopoverReduceMotionKey.self] = newValue }
    }

}

enum VaelenUI {
    static let spacing4: CGFloat = 4
    static let spacing6: CGFloat = 6
    static let spacing8: CGFloat = 8
    static let spacing10: CGFloat = 10
    static let spacing12: CGFloat = 12
    static let spacing16: CGFloat = 16
    static let spacing24: CGFloat = 24
    static let spacing32: CGFloat = 32
    static let controlRadius: CGFloat = 8
    static let cardRadius: CGFloat = 12
    static let windowRadius: CGFloat = 20
    static let popoverRadius: CGFloat = 24
    static let popoverPadding: CGFloat = 12

    static let bodyText = Font.system(size: 13, weight: .medium)
    static let detailText = Font.system(size: 11, weight: .regular)
    static let focusTitle = Font.system(size: 14, weight: .semibold)
    static let sectionTitle = Font.system(size: 11, weight: .semibold)
    static let controlSpring = Animation.spring(response: 0.42, dampingFraction: 0.9)
    static let fadeDuration: TimeInterval = 0.22
    static let popoverEntranceScale: CGFloat = 0.96
    static let popoverEntranceDrop: CGFloat = 4
    static let running = Color(hex: 0x2FA36B)
    static let attention = Color(hex: 0xE8930C)
    static let failure = Color(hex: 0xD9473F)
    static let accent = VaelenAccent.daybreak
    static let daybreakInk = accent.ink
    static func daybreakTint(for scheme: ColorScheme) -> Color {
        accent.deepTint(for: scheme)
    }
    static let daybreakFill = LinearGradient(
        colors: [Color(hex: 0xC7B9FF), Color(hex: 0xFFA3B5), Color(hex: 0xFFCB8E)],
        startPoint: .bottomLeading,
        endPoint: .topTrailing
    )
    static func primaryLabel(for scheme: ColorScheme) -> Color { (scheme == .dark ? Color.white : Color.black).opacity(scheme == .dark ? 0.92 : 0.86) }
    static func secondaryLabel(for scheme: ColorScheme) -> Color { (scheme == .dark ? Color.white : Color.black).opacity(scheme == .dark ? 0.56 : 0.54) }
    static func tertiaryLabel(for scheme: ColorScheme) -> Color { (scheme == .dark ? Color.white : Color.black).opacity(0.28) }
    static func windowBackground(for scheme: ColorScheme) -> Color {
        scheme == .light ? Color(hex: 0xFAFAF9) : Color(hex: 0x1E1E1E)
    }

    static func sidebarFill(for scheme: ColorScheme, reduceTransparency: Bool = false) -> Color {
        if reduceTransparency { return windowBackground(for: scheme) }
        return scheme == .light
            ? Color(red: 244.0 / 255, green: 244.0 / 255, blue: 243.0 / 255, opacity: 0.78)
            : Color(red: 36.0 / 255, green: 36.0 / 255, blue: 38.0 / 255, opacity: 0.78)
    }

    static func subtleFill(for scheme: ColorScheme) -> Color { (scheme == .dark ? Color.white : Color.black).opacity(scheme == .dark ? 0.055 : 0.045) }
    static func mediumFill(for scheme: ColorScheme) -> Color { (scheme == .dark ? Color.white : Color.black).opacity(scheme == .dark ? 0.085 : 0.075) }
    static func strongFill(for scheme: ColorScheme) -> Color { (scheme == .dark ? Color.white : Color.black).opacity(scheme == .dark ? 0.14 : 0.12) }
    static func separator(for scheme: ColorScheme) -> Color { (scheme == .dark ? Color.white : Color.black).opacity(0.08) }
}

enum VaelenAccent: String, CaseIterable, Hashable {
    case daybreak
    case iris
    case lime
    case ember
    case silver

    var swatchFill: AnyShapeStyle {
        switch self {
        case .daybreak:
            AnyShapeStyle(VaelenUI.daybreakFill)
        case .iris:
            AnyShapeStyle(Color(hex: 0x8B7CF6))
        case .lime:
            AnyShapeStyle(Color(hex: 0x9BCB3C))
        case .ember:
            AnyShapeStyle(Color(hex: 0xF0A04B))
        case .silver:
            AnyShapeStyle(Color(hex: 0xA3A8B2))
        }
    }

    var ink: Color {
        switch self {
        case .daybreak: Color(hex: 0x3D1426)
        case .iris: Color(hex: 0x1C1547)
        case .lime: Color(hex: 0x1D2E05)
        case .ember: Color(hex: 0x3B2206)
        case .silver: Color(hex: 0x16181C)
        }
    }

    func fill(for _: ColorScheme) -> LinearGradient? {
        guard self == .daybreak else { return nil }
        return VaelenUI.daybreakFill
    }

    func color(for scheme: ColorScheme) -> Color {
        switch (self, scheme) {
        case (.daybreak, .light): Color(hex: 0xFFB3B0)
        case (.daybreak, .dark): Color(hex: 0xFF9FB0)
        case (.iris, .light): Color(hex: 0xB9B1FF)
        case (.iris, .dark): Color(hex: 0xA79CFF)
        case (.lime, .light): Color(hex: 0xC9EE7E)
        case (.lime, .dark): Color(hex: 0xB6E063)
        case (.ember, .light): Color(hex: 0xFFC98A)
        case (.ember, .dark): Color(hex: 0xFFB86B)
        case (.silver, .light): Color(hex: 0xE4E6EA)
        case (.silver, .dark): Color(hex: 0xD5D8DE)
        @unknown default: Color(hex: 0xFFB3B0)
        }
    }

    func deepTint(for scheme: ColorScheme) -> Color {
        switch (self, scheme) {
        case (.daybreak, .light): Color(hex: 0xD9577E)
        case (.daybreak, .dark): Color(hex: 0xF07AA0)
        case (.iris, .light): Color(hex: 0x6C5CE0)
        case (.iris, .dark): Color(hex: 0x7B6CF0)
        case (.lime, .light): Color(hex: 0x5E9418)
        case (.lime, .dark): Color(hex: 0x6FA622)
        case (.ember, .light): Color(hex: 0xD07A22)
        case (.ember, .dark): Color(hex: 0xDA8430)
        case (.silver, .light): Color(hex: 0x6B7280)
        case (.silver, .dark): Color(hex: 0x8A919C)
        @unknown default: Color(hex: 0xD9577E)
        }
    }
}

struct ProtoGlyph: View {
    enum Kind {
        case sites, services, runtimes, sliders, editor, terminal, dots, ext
        case info, warn, web, clock, db, bolt, search, mail, folder, wizard, power, refresh, gear, spinner
    }

    let kind: Kind
    var size: CGFloat = 20
    var strokeWidth: CGFloat = 1.5
    var color: Color = .primary

    var body: some View {
        Canvas { context, canvasSize in
            let s = canvasSize.width / 20
            let ink = GraphicsContext.Shading.color(color)
            let w = strokeWidth * s
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
            func lines(_ points: [(CGFloat, CGFloat)]) -> Path {
                var path = Path()
                for (index, point) in points.enumerated() {
                    if index == 0 { path.move(to: pt(point.0, point.1)) } else { path.addLine(to: pt(point.0, point.1)) }
                }
                return path
            }
            func stroke(_ path: Path) { context.stroke(path, with: ink, lineWidth: w) }
            func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) { context.fill(Path(ellipseIn: CGRect(x: (x - r) * s, y: (y - r) * s, width: 2 * r * s, height: 2 * r * s)), with: ink) }
            switch kind {
            case .sites:
                stroke(Path(ellipseIn: CGRect(x: 2.5 * s, y: 2.5 * s, width: 15 * s, height: 15 * s)))
                stroke(lines([(2.5, 10), (17.5, 10)]))
                var lens = Path()
                lens.move(to: pt(10, 2.5))
                lens.addCurve(to: pt(10, 17.5), control1: pt(12, 4.7), control2: pt(13, 7.5))
                lens.addCurve(to: pt(10, 2.5), control1: pt(9, 12.5), control2: pt(8, 9.7))
                stroke(lens)
            case .services:
                stroke(Path(roundedRect: CGRect(x: 3 * s, y: 3.5 * s, width: 14 * s, height: 5 * s), cornerRadius: 1.6 * s))
                stroke(Path(roundedRect: CGRect(x: 3 * s, y: 11.5 * s, width: 14 * s, height: 5 * s), cornerRadius: 1.6 * s))
                dot(6, 6, 0.8); dot(6, 14, 0.8)
            case .runtimes:
                stroke(lines([(7, 4.5), (3, 10), (7, 15.5)]))
                stroke(lines([(13, 4.5), (17, 10), (13, 15.5)]))
            case .sliders:
                stroke(lines([(4, 6), (12, 6)])); stroke(lines([(15, 6), (16, 6)]))
                stroke(lines([(4, 14), (5, 14)])); stroke(lines([(8, 14), (16, 14)]))
                stroke(Path(ellipseIn: CGRect(x: (13.5 - 1.6) * s, y: (6 - 1.6) * s, width: 3.2 * s, height: 3.2 * s)))
                stroke(Path(ellipseIn: CGRect(x: (6.5 - 1.6) * s, y: (14 - 1.6) * s, width: 3.2 * s, height: 3.2 * s)))
            case .editor:
                stroke(lines([(12.5, 4), (16, 7.5), (7.5, 16), (4, 16), (4, 12.5), (12.5, 4)]))
            case .terminal:
                stroke(Path(roundedRect: CGRect(x: 2.5 * s, y: 4 * s, width: 15 * s, height: 12 * s), cornerRadius: 2.2 * s))
                stroke(lines([(6, 8.5), (8.5, 10.5), (6, 12.5)]))
                stroke(lines([(10.5, 12.5), (14, 12.5)]))
            case .dots:
                dot(5, 10, 0.9); dot(10, 10, 0.9); dot(15, 10, 0.9)
            case .ext:
                stroke(lines([(8, 4.5), (4.5, 4.5), (4.5, 15.5), (15.5, 15.5), (15.5, 12)]))
                stroke(lines([(11, 4), (16, 4), (16, 9)]))
                stroke(lines([(16, 4), (9, 11)]))
            case .info:
                stroke(Path(ellipseIn: CGRect(x: 2.5 * s, y: 2.5 * s, width: 15 * s, height: 15 * s)))
                stroke(lines([(10, 9), (10, 14)]))
                dot(10, 6.5, 0.9)
            case .warn:
                stroke(lines([(10, 3), (18, 17), (2, 17), (10, 3)]))
                stroke(lines([(10, 8.5), (10, 12)]))
                dot(10, 14.5, 0.9)
            case .web:
                stroke(Path(roundedRect: CGRect(x: 2.5 * s, y: 3.5 * s, width: 15 * s, height: 13 * s), cornerRadius: 2 * s))
                stroke(lines([(2.5, 7.5), (17.5, 7.5)]))
                dot(5, 5.5, 0.8); dot(7, 5.5, 0.8)
            case .clock:
                stroke(Path(ellipseIn: CGRect(x: 2.5 * s, y: 2.5 * s, width: 15 * s, height: 15 * s)))
                stroke(lines([(10, 6), (10, 10), (12.5, 12.5)]))
            case .db:
                stroke(Path(ellipseIn: CGRect(x: 4 * s, y: 2.7 * s, width: 12 * s, height: 4.6 * s)))
                var body = Path()
                body.move(to: pt(4, 5))
                body.addLine(to: pt(4, 15))
                body.addCurve(to: pt(10, 17.3), control1: pt(4, 16.3), control2: pt(6.7, 17))
                body.addCurve(to: pt(16, 15), control1: pt(13.3, 17), control2: pt(16, 16.3))
                body.addLine(to: pt(16, 5))
                stroke(body)
                var mid = Path()
                mid.move(to: pt(4, 10))
                mid.addCurve(to: pt(10, 12.3), control1: pt(4, 11.3), control2: pt(6.7, 12))
                mid.addCurve(to: pt(16, 10), control1: pt(13.3, 12), control2: pt(16, 11.3))
                stroke(mid)
            case .bolt:
                stroke(lines([(11, 2.5), (4.5, 11), (10, 11), (9, 17.5), (15.5, 9), (10, 9), (11, 2.5)]))
            case .search:
                stroke(Path(ellipseIn: CGRect(x: 3.5 * s, y: 3.5 * s, width: 11 * s, height: 11 * s)))
                stroke(lines([(13, 13), (17, 17)]))
            case .mail:
                stroke(Path(roundedRect: CGRect(x: 2.5 * s, y: 4.5 * s, width: 15 * s, height: 11 * s), cornerRadius: 2 * s))
                stroke(lines([(3, 5.5), (10, 11), (17, 5.5)]))
            case .folder:
                var path = Path()
                path.move(to: pt(2.5, 6))
                path.addCurve(to: pt(4, 4.5), control1: pt(2.5, 4.8), control2: pt(3, 4.5))
                path.addLine(to: pt(7.5, 4.5))
                path.addLine(to: pt(9.5, 6.5))
                path.addLine(to: pt(16, 6.5))
                path.addCurve(to: pt(17.5, 8), control1: pt(17.5, 6.8), control2: pt(17.5, 7.2))
                path.addLine(to: pt(17.5, 14.5))
                path.addCurve(to: pt(16, 16), control1: pt(17.5, 15.5), control2: pt(17, 16))
                path.addLine(to: pt(4, 16))
                path.addCurve(to: pt(2.5, 14.5), control1: pt(3, 16), control2: pt(2.5, 15.5))
                path.addLine(to: pt(2.5, 6))
                stroke(path)
            case .wizard:
                stroke(lines([(4, 16), (13, 7)]))
                stroke(lines([(11, 5), (12, 7.5), (13, 5), (15.5, 6), (13, 7), (12, 9.5), (11, 7), (8.5, 6), (11, 5)]))
            case .power:
                stroke(lines([(10, 3), (10, 9.5)]))
                var arc = Path()
                arc.addArc(center: pt(10, 10), radius: 6 * s, startAngle: .radians(228), endAngle: .radians(-48), clockwise: false)
                stroke(arc)
            case .refresh:
                var arc = Path()
                arc.addArc(center: pt(10, 10), radius: 6 * s, startAngle: .radians(0), endAngle: .radians(314), clockwise: true)
                stroke(arc)
                stroke(lines([(16, 3.5), (16, 7), (12.5, 7)]))
            case .spinner:
                var arc = Path()
                arc.addArc(center: pt(10, 10), radius: 6.5 * s, startAngle: .radians(-90 - 50), endAngle: .radians(-90 - 130), clockwise: true)
                stroke(arc)
            case .gear:
                stroke(Path(ellipseIn: CGRect(x: 7.4 * s, y: 7.4 * s, width: 5.2 * s, height: 5.2 * s)))
                for (x1, y1, x2, y2) in [(10.0, 2.8, 10.0, 4.8), (10.0, 15.2, 10.0, 17.2), (2.8, 10.0, 4.8, 10.0), (15.2, 10.0, 17.2, 10.0), (4.9, 4.9, 6.3, 6.3), (13.7, 13.7, 15.1, 15.1), (4.9, 15.1, 6.3, 13.7), (13.7, 6.3, 15.1, 4.9)] {
                    stroke(lines([(x1, y1), (x2, y2)]))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct DaybreakPrimaryButtonStyle: ButtonStyle {
    var size: Size = .regular
    var fillsWidth: Bool = false

    enum Size: Equatable {
        case small
        case regular
        case large
    }

    func makeBody(configuration: Configuration) -> some View {
        let accent = VaelenAccent(rawValue: UserDefaults.standard.string(forKey: "dev.vaelen.settings.accent") ?? "daybreak") ?? .daybreak
        let scheme: ColorScheme = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
        return configuration.label
            .font(.system(size: size == .large ? 14 : size == .small ? 12 : 13, weight: .semibold))
            .foregroundStyle(accent.ink)
            .lineLimit(1)
            .padding(.horizontal, size == .small ? 10 : size == .large ? 18 : 14)
            .frame(maxWidth: size == .large || fillsWidth ? .infinity : nil)
            .frame(minHeight: size == .large ? 44 : size == .small ? 24 : 28)
            .background {
                if let gradient = accent.fill(for: scheme) {
                    gradient
                } else {
                    accent.color(for: scheme)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: size == .large ? VaelenUI.cardRadius : size == .small ? 6 : VaelenUI.controlRadius, style: .continuous))
            .opacity(configuration.isPressed ? 0.84 : 1)
    }
}

struct VaelenStatusLabel: View {
    let title: String
    let systemImage: String
    let tint: Color

    init(_ title: String, systemImage: String, tint: Color) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
    }

    var body: some View {
        Label(title, systemImage: systemImage)
            .foregroundStyle(tint)
            .accessibilityElement(children: .combine)
    }
}

struct VaelenEmptyState: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        VStack(spacing: VaelenUI.spacing8) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title).font(.headline)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title). \(message)")
    }
}

private struct ConnectionProgressPanel: View {
    let title: String
    let message: String
    let symbol: String
    var isConnecting = true
    @Environment(\.vaelenPopoverReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .center, spacing: VaelenUI.spacing12) {
            if isConnecting && !reduceMotion {
                ProtoGlyph(kind: .spinner, size: 20, strokeWidth: 2, color: VaelenUI.secondaryLabel(for: colorScheme))
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isConnecting ? VaelenUI.daybreakTint(for: colorScheme) : Color.secondary)
                    .frame(width: 18, height: 20)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(VaelenUI.bodyText)
                Text(message)
                    .font(VaelenUI.detailText)
                    .foregroundStyle(.secondary)
                    .lineSpacing(4.4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous))
        .frame(minHeight: 64)
        .accessibilityElement(children: .combine)
    }
}

struct VaelenLoadingIndicator: View {
    @Environment(\.vaelenPopoverReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(.secondary)
                .accessibilityLabel("Loading")
        } else {
            ProgressView().controlSize(.mini).accessibilityLabel("Loading")
        }
    }
}

struct VaelenAppMenuView: View {
    let model: AppModel
    let usesReducedTransparency: Bool
    let onOpenWorkspace: () -> Void
    let onOpenSettings: () -> Void
    let onNewLaravelProject: () -> Void
    @State private var hoveredMenuItem: String?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            menuEntry("Open Workspace", shortcut: "⌘O") {
                onOpenWorkspace()
            }
            .keyboardShortcut("o", modifiers: .command)
            menuEntry("Settings…", shortcut: "⌘,") { onOpenSettings() }
                .keyboardShortcut(",", modifiers: .command)
            Rectangle().fill(VaelenUI.separator(for: colorScheme)).frame(height: 0.5).padding(.vertical, 5)
            menuEntry("Refresh", shortcut: "⌘R") { Task { await model.refresh() } }
                .keyboardShortcut("r", modifiers: .command)
            menuEntry("New Laravel Project…") { onNewLaravelProject() }
            Rectangle().fill(VaelenUI.separator(for: colorScheme)).frame(height: 0.5).padding(.vertical, 5)
            menuEntry("Quit Vaelen", shortcut: "⌘Q") { Task { await model.quitVaelen() } }
                .keyboardShortcut("q", modifiers: .command)
                .disabled(model.isQuitting)
        }
        .padding(5)
        .frame(width: 230)
        .background {
            let shape = RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous)
            if usesReducedTransparency {
                shape.fill(colorScheme == .light ? Color(hex: 0xF3F3F2) : Color(hex: 0x2A2A2B))
            } else if #available(macOS 26.0, *) {
                shape.fill(.clear).glassEffect(.regular, in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous))
        .tint(VaelenUI.daybreakTint(for: colorScheme))
    }

    private func menuEntry(_ title: String, shortcut: String? = nil, action: @escaping () -> Void) -> some View {
        Button {
            StatusPanelController.shared.hideAppMenu()
            action()
        } label: {
            HStack(spacing: VaelenUI.spacing8) {
                Text(title).lineLimit(1)
                Spacer(minLength: VaelenUI.spacing8)
                if let shortcut {
                    Text(shortcut).font(.system(size: 12)).foregroundStyle(VaelenUI.tertiaryLabel(for: colorScheme))
                }
            }
            .font(VaelenUI.bodyText)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .foregroundStyle(hoveredMenuItem == title ? Color.white : VaelenUI.primaryLabel(for: colorScheme))
            .background(hoveredMenuItem == title ? VaelenUI.daybreakTint(for: colorScheme) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hoveredMenuItem = $0 ? title : nil }
        .accessibilityLabel(shortcut.map { "\(title), \($0)" } ?? title)
    }
}

struct StatusView: View {
    let model: AppModel
    let onOpenSettings: () -> Void
    let onOpenWorkspace: () -> Void
    @State private var selectedSection: Section
    @State private var isLaravelWizardPresented = false
    @State private var isPHPVersionPickerPresented = false
    @State private var dismissedPHPUpdate: String?
    @State private var popoverDidFadeIn = false
    @State private var popoverDidEnter = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.openWindow) private var openWindow
    @FocusState private var focusedSection: Section?

    private enum Section: Hashable {
        case projects
        case services
        case runtimes
    }

    init(model: AppModel, onOpenSettings: @escaping () -> Void, onOpenWorkspace: @escaping () -> Void) {
        self.model = model
        self.onOpenSettings = onOpenSettings
        self.onOpenWorkspace = onOpenWorkspace
        switch model.settingsFixturePopoverTab {
        case "services": _selectedSection = State(initialValue: .services)
        case "runtimes": _selectedSection = State(initialValue: .runtimes)
        default: _selectedSection = State(initialValue: .projects)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VaelenUI.spacing12) {
            sectionPicker
            if selectedSection == .runtimes, case .running = model.state {
                if let update = model.phpInstallableUpdates.first, dismissedPHPUpdate != update.to {
                    phpUpdatePrompt(update)
                }
            }
            switch model.state {
            case .connecting:
                switch PopoverCard.resolve(core: .connecting) {
                case .starting:
                    VStack(alignment: .leading, spacing: VaelenUI.spacing12) {
                        ConnectionProgressPanel(
                            title: "Starting Vaelen",
                            message: "Sites appear as soon as Core responds",
                            symbol: "cable.connector"
                        )
                        StartingServicesCard(model: model)
                    }
                case .firstRun:
                    firstRunView
                case .sites, .coreUnavailable, .coreIncompatible, .services, .runtimes:
                    EmptyView()
                }
            case .unavailable:
                if PopoverCard.resolve(core: .unavailable) == .coreUnavailable {
        VStack(alignment: .leading, spacing: VaelenUI.spacing12) {
                    HStack(alignment: .top, spacing: 10) {
                        ProtoGlyph(kind: .info, size: 20, strokeWidth: 1.5, color: VaelenUI.secondaryLabel(for: colorScheme))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Vaelen Core isn’t running").font(VaelenUI.bodyText)
                            Text(model.coreLaunchError ?? "Your sites are offline until Core starts again. Nothing in your projects has changed.")
                                .font(VaelenUI.detailText)
                                .foregroundStyle(.secondary)
                                .lineSpacing(4.4)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(VaelenUI.spacing12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous))
                    VStack(spacing: VaelenUI.spacing8) {
                        Button("Restart Core") {
                            Task { await model.restartCore() }
                        }
                        .buttonStyle(DaybreakPrimaryButtonStyle(size: .large))
                        .frame(maxWidth: .infinity)
                        Button("View Core Log") { openWindow(id: "service-logs") }
                            .buttonStyle(SettingsPlainButtonStyle())
                            .frame(maxWidth: .infinity)
                    }
                    }
                } else {
                    EmptyView()
                }
            case .incompatible(let reason):
                if PopoverCard.resolve(core: .incompatible) == .coreIncompatible {
                    ConnectionProgressPanel(title: "Core Incompatible", message: reason, symbol: "exclamationmark.triangle", isConnecting: false)
                } else {
                    EmptyView()
                }
            case .running(_, let projects, _, let routing, let dns, _, _, let mysql, let mailpit):
                if selectedSection != .runtimes, let error = model.serviceError {
                    serviceAttentionNotice(error)
                }
                if model.refreshError != nil {
                    Label("Refresh failed; showing last known Core state.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(VaelenUI.attention)
                }
                switch PopoverCard.resolve(core: .running, projectCount: projects.count, tab: popoverTab) {
                case .firstRun:
                    firstRunView
                case .sites:
                    PopoverSitesView(projects: projects, reports: model.projectReports, model: model)
                case .services:
                    ServicesView(routing: routing, dns: dns, mysql: mysql, mailpit: mailpit, model: model)
                case .runtimes:
                    runtimesView
                case .starting, .coreUnavailable, .coreIncompatible:
                    EmptyView()
                }
            }
            if selectedSection == .runtimes, let error = model.phpError {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(VaelenUI.attention)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(error)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Settings") { presentSettings() }
                            .font(.caption.weight(.medium))
                            .buttonStyle(.link)
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous).fill(VaelenUI.attention.opacity(colorScheme == .light ? 0.08 : 0.12)))
                .accessibilityIdentifier("php-update-error")
            }
            if shouldSpacerBeforeFooter {
                Spacer(minLength: 0)
            }
            HStack {
                footerHealth
                Spacer(minLength: 0)
                Button {
                    showAppMenu()
                } label: {
                    ProtoGlyph(kind: .sliders, size: 16, strokeWidth: 1.5, color: VaelenUI.secondaryLabel(for: colorScheme))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Vaelen menu")
            }
            .frame(height: 20)
        }
        .padding(VaelenUI.popoverPadding)
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: PopoverContentSizePreferenceKey.self, value: geometry.size)
            }
        }
        .onPreferenceChange(PopoverContentSizePreferenceKey.self) { size in
            StatusPanelController.shared.updateContentSize(size)
        }
        .environment(\.vaelenPopoverReduceMotion, model.settingsFixtureReduceMotion || systemReduceMotion)
        .tint(VaelenUI.daybreakTint(for: colorScheme))
        .background {
            let shape = RoundedRectangle(cornerRadius: VaelenUI.popoverRadius, style: .continuous)
            if usesReducedTransparency {
                shape.fill(colorScheme == .light ? Color(hex: 0xF3F3F2) : Color(hex: 0x2A2A2B))
            } else if #available(macOS 26.0, *) {
                shape
                    .fill(.clear)
                    .glassEffect(.regular, in: shape)
                    .overlay {
                        shape.strokeBorder(colorScheme == .light ? Color.white.opacity(0.75) : Color.white.opacity(0.11), lineWidth: 0.5)
                    }
            } else {
                shape.fill(.ultraThinMaterial)
                    .overlay { shape.strokeBorder(colorScheme == .light ? Color.white.opacity(0.75) : Color.white.opacity(0.11), lineWidth: 0.5) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: VaelenUI.popoverRadius, style: .continuous))
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.16), radius: 24, x: 0, y: 12)
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.30 : 0.07), radius: 4, x: 0, y: 2)
        .scaleEffect(popoverDidEnter || model.settingsFixtureReduceMotion || systemReduceMotion ? 1 : VaelenUI.popoverEntranceScale, anchor: .top)
        .offset(y: popoverDidEnter || model.settingsFixtureReduceMotion || systemReduceMotion ? 0 : -VaelenUI.popoverEntranceDrop)
        .opacity(popoverDidFadeIn ? 1 : 0)
        .animation(.easeOut(duration: VaelenUI.fadeDuration), value: popoverDidFadeIn)
        .animation(model.settingsFixtureReduceMotion || systemReduceMotion ? .easeOut(duration: VaelenUI.fadeDuration) : VaelenUI.controlSpring, value: popoverDidEnter)
        .onAppear {
            model.notePopoverPresented()
            model.startMonitoring()
            if model.settingsFixtureMenu {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { showAppMenu() }
            }
            VaelenAppDelegate.shared?.requestQuit = { Task { await model.quitVaelen() } }
            DispatchQueue.main.async {
                withAnimation(.easeOut(duration: VaelenUI.fadeDuration)) { popoverDidFadeIn = true }
                withAnimation(model.settingsFixtureReduceMotion || systemReduceMotion ? .easeOut(duration: VaelenUI.fadeDuration) : VaelenUI.controlSpring) { popoverDidEnter = true }
            }
        }
        .onDisappear { popoverDidFadeIn = false; popoverDidEnter = false }
        .sheet(isPresented: $isLaravelWizardPresented) {
            LaravelProjectWizard(model: model)
        }
    }

    private var firstRunView: some View {
        VStack(spacing: VaelenUI.spacing12) {
            VStack(spacing: VaelenUI.spacing8) {
                ProtoGlyph(kind: .folder, size: 24, strokeWidth: 1.5, color: VaelenUI.secondaryLabel(for: colorScheme))
                    .frame(width: 44, height: 44)
                    .background(VaelenUI.mediumFill(for: colorScheme), in: RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous))
                    .padding(.bottom, VaelenUI.spacing4)
                Text("No sites yet").font(VaelenUI.bodyText)
                Text("Add a folder and every project inside it becomes a site at \(Text("name.test").bold()).")
                    .font(VaelenUI.detailText)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 240)
            }
            .padding(.horizontal, VaelenUI.spacing16)
            .padding(.vertical, VaelenUI.spacing24)
            .frame(maxWidth: .infinity)
            .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous))
            Button("Add Folder…") {
                guard let path = chooseDirectory(title: "Choose a Folder", prompt: "Add Folder") else { return }
                Task { await model.linkProject(at: path) }
            }
            .buttonStyle(DaybreakPrimaryButtonStyle(size: .large))
            .frame(maxWidth: .infinity)
            Button { isLaravelWizardPresented = true } label: {
                HStack(spacing: 6) {
                    ProtoGlyph(kind: .wizard, size: 17, strokeWidth: 1.5, color: VaelenUI.primaryLabel(for: colorScheme))
                    Text("New Laravel Project…")
                }
            }
            .buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: 8, fillsWidth: true))
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
    }

    private var sectionPicker: some View {
        HStack(spacing: 2) {
            sectionButton(.projects, title: "Sites", symbol: "globe")
            sectionButton(.services, title: "Services", symbol: "server.rack")
            sectionButton(.runtimes, title: "Runtimes", symbol: "chevron.left.forwardslash.chevron.right")
        }
        .padding(4)
        .frame(maxWidth: .infinity)
        .onMoveCommand { direction in
            guard !coreIsUnavailable else { return }
            let sections: [Section] = [.projects, .services, .runtimes]
            guard let index = sections.firstIndex(of: selectedSection) else { return }
            switch direction {
            case .left: selectSection(sections[(index + sections.count - 1) % sections.count])
            case .right: selectSection(sections[(index + 1) % sections.count])
            default: break
            }
        }
        .disabled(coreIsUnavailable)
        .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityRepresentation {
            Picker("Source", selection: $selectedSection) {
                Text("Sites").tag(Section.projects)
                Text("Services").tag(Section.services)
                Text("Runtimes").tag(Section.runtimes)
            }
            .pickerStyle(.radioGroup)
        }
    }

    private var footerHealth: some View {
        let phase = popoverCorePhase
        let status = popoverReadiness
        let noProjects: Bool
        if case .running(_, let projects, _, _, _, _, _, _, _) = model.state {
            noProjects = projects.isEmpty
        } else {
            noProjects = false
        }
        let attentionTitle: String? = {
            guard phase == .running, status == .attention else { return nil }
            let mysql = model.lastServiceSnapshot?.mysql
            return (mysql?.state == .unhealthy || mysql?.state == .conflict) ? "1 service needs attention" : nil
        }()
        let title: String = if noProjects && status == .ready {
            "Ready · ⌥⌘V opens Vaelen"
        } else if let attentionTitle {
            attentionTitle
        } else if phase == .running && status == .ready, let counts = serviceRunningCounts {
            "\(counts.0) of \(counts.1) services running"
        } else {
            PopoverFooterStatus.title(core: phase, readiness: status)
        }
        let tint: Color = switch phase {
        case .connecting: VaelenUI.daybreakTint(for: colorScheme)
        case .incompatible: VaelenUI.attention
        case .unavailable: Color(hex: 0xE5484D)
        case .running:
            switch status {
            case .checking, .attention: VaelenUI.attention
            case .ready: VaelenUI.running
            case .unavailable: .secondary
            }
        }
        return HStack(spacing: VaelenUI.spacing8) {
            Circle().fill(tint).frame(width: 7, height: 7)
            Text(title).font(VaelenUI.detailText).foregroundStyle(.secondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private var serviceRunningCounts: (Int, Int)? {
        guard let snapshot = model.lastServiceSnapshot else { return nil }
        var running = 0
        var total = 0
        total += 1
        if snapshot.routing?.state == .running { running += 1 }
        total += 1
        if snapshot.dns?.responderState == .ownedRunning { running += 1 }
        total += 1
        if snapshot.mysql?.state == .running { running += 1 }
        for entry in model.popoverServiceInstanceInventory?.entries ?? [] {
            total += 1
            if entry.assessedHealth == "healthy" { running += 1 }
        }
        total += 1
        if model.meilisearchStatus?.state == .running { running += 1 }
        total += 1
        if snapshot.mailpit?.state == .running { running += 1 }
        return (running, total)
    }

    private var popoverCorePhase: PopoverCorePhase {
        switch model.state {
        case .connecting: .connecting
        case .running: .running
        case .unavailable: .unavailable
        case .incompatible: .incompatible
        }
    }

    private var popoverReadiness: PopoverReadiness {
        switch model.serviceReadiness {
        case .checking: .checking
        case .ready: .ready
        case .attention: .attention
        case .unavailable: .unavailable
        }
    }

    private var popoverTab: PopoverTab {
        switch selectedSection {
        case .projects: .sites
        case .services: .services
        case .runtimes: .runtimes
        }
    }

    private var coreIsUnavailable: Bool {
        if case .unavailable = model.state { return true }
        return false
    }

    private var usesReducedTransparency: Bool {
        model.settingsFixtureReduceTransparency || reduceTransparency
    }

    private func serviceAttentionNotice(_ error: String) -> some View {
        let messageParts = error.components(separatedBy: ". ")
        let title = messageParts.first ?? error
        let cause = messageParts.count > 1 ? messageParts.dropFirst().joined(separator: ". ") : "Open Details to review the reported failure."
        let isMySQLFailure = title.localizedCaseInsensitiveContains("mysql")
        return VStack(alignment: .leading, spacing: VaelenUI.spacing12) {
            HStack(alignment: .top, spacing: 10) {
                ProtoGlyph(kind: .warn, size: 20, strokeWidth: 1.5, color: VaelenUI.attention)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(VaelenUI.bodyText)
                    Text(cause)
                        .font(VaelenUI.detailText)
                        .foregroundStyle(.secondary)
                        .lineSpacing(4.4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: VaelenUI.spacing8) {
                Button("Details") { presentSettings() }
                    .buttonStyle(SettingsPlainButtonStyle())
                Spacer(minLength: 0)
                Button(isMySQLFailure ? "Retry MySQL" : "Open Settings") {
                    if isMySQLFailure {
                        Task { await model.startMySQL() }
                    } else {
                        presentSettings()
                    }
                }
                .buttonStyle(DaybreakPrimaryButtonStyle(size: .small))
            }
        }
        .padding(VaelenUI.spacing12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous).fill(VaelenUI.subtleFill(for: colorScheme))
                RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous).fill(VaelenUI.attention.opacity(0.12))
            }
        }
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var runtimesView: some View {
        VStack(alignment: .leading, spacing: VaelenUI.spacing8) {
            VStack(spacing: 0) {
                if let catalog = model.phpCatalog,
                   let current = catalog.installedVersions.first(where: \.isDefault) ?? catalog.installedVersions.first {
                runtimeRow(tile: "PHP", tint: Color(hex: 0x6C78B8), title: "PHP", detail: "Default for new sites") {
                        Button {
                            isPHPVersionPickerPresented = true
                        } label: {
                            runtimeVersion(current.version)
                        }
                        .buttonStyle(.plain)
                        .disabled(model.phpRequestInFlight)
                        .popover(isPresented: $isPHPVersionPickerPresented, arrowEdge: .bottom) {
                            VStack(spacing: 2) {
                                ForEach(catalog.installedVersions, id: \.version) { option in
                                    Button {
                                        isPHPVersionPickerPresented = false
                                        Task { await model.setDefaultPHP(option.version) }
                                    } label: {
                                        HStack(spacing: 12) {
                                            Text("PHP \(option.version)")
                                            Spacer(minLength: 12)
                                            if option.isDefault { Image(systemName: "checkmark") }
                                        }
                                        .font(VaelenUI.bodyText)
                                        .padding(.horizontal, 10)
                                        .frame(minWidth: 150, minHeight: 30, alignment: .leading)
                                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(option.isDefault || model.phpRequestInFlight)
                                }
                            }
                            .padding(6)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .tint(VaelenUI.primaryLabel(for: colorScheme))
                        .foregroundStyle(VaelenUI.primaryLabel(for: colorScheme))
                        .accessibilityLabel("Choose default PHP version")
                        .accessibilityValue(current.version)
                    }
                } else {
                    runtimeRow(tile: "PHP", tint: Color(hex: 0x6C78B8), title: "PHP", detail: model.phpCatalogReadPending ? "Checking installed runtimes" : model.phpError ?? "No managed runtime installed") {
                        if model.phpCatalogReadPending {
                            VaelenLoadingIndicator()
                        } else {
                            Text("Unavailable").font(VaelenUI.detailText).foregroundStyle(VaelenUI.tertiaryLabel(for: colorScheme))
                        }
                    }
                }
                runtimeSeparator
                if let node = model.nodeSnapshot, let installed = node.installedPackage {
                    runtimeRow(tile: "N", tint: Color(hex: 0x4A8C3F), title: "Node", detail: "Default for new sites") {
                        let versionLabel = installed.version.description
                        let parts = versionLabel.split(separator: ".")
                        let major = Int(parts.first ?? "") ?? 0
                        let shortLabel = parts.prefix(2).joined(separator: ".")
                        runtimeVersion(major % 2 == 0 ? "\(shortLabel) LTS" : versionLabel)
                            .accessibilityLabel("Node version \(versionLabel)")
                    }
                } else {
                    runtimeRow(tile: "N", tint: Color(hex: 0x4A8C3F), title: "Node", detail: model.nodeError ?? "Toolchain data unavailable") {
                        Text("Unavailable").font(VaelenUI.detailText).foregroundStyle(VaelenUI.tertiaryLabel(for: colorScheme))
                    }
                }
                runtimeSeparator
                if let rust = model.rustToolchainSnapshot {
                    runtimeRow(tile: "Ru", tint: Color(hex: 0xD95D26), title: "Rust", detail: rust.defaultVersion != nil ? "Default for new sites" : "No toolchain installed") {
                        runtimeVersion(rust.defaultVersion ?? "—")
                            .accessibilityLabel("Rust version \(rust.defaultVersion ?? "none installed")")
                    }
                } else {
                    runtimeRow(tile: "Ru", tint: Color(hex: 0xD95D26), title: "Rust", detail: "Toolchain data unavailable") {
                        Text("Unavailable").font(VaelenUI.detailText).foregroundStyle(VaelenUI.tertiaryLabel(for: colorScheme))
                    }
                }
                runtimeSeparator
                if let go = model.goToolchainSnapshot {
                    runtimeRow(tile: "Go", tint: Color(hex: 0x00A8C6), title: "Go", detail: go.defaultVersion != nil ? "Default for new sites" : "No version installed") {
                        runtimeVersion(go.defaultVersion ?? "—")
                            .accessibilityLabel("Go version \(go.defaultVersion ?? "none installed")")
                    }
                } else {
                    runtimeRow(tile: "Go", tint: Color(hex: 0x00A8C6), title: "Go", detail: "Toolchain data unavailable") {
                        Text("Unavailable").font(VaelenUI.detailText).foregroundStyle(VaelenUI.tertiaryLabel(for: colorScheme))
                    }
                }
            }
            .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous))

            let defaultPHPVersion = model.phpCatalog?.defaultVersion ?? model.phpCatalog?.installedVersions.first(where: \.isDefault)?.version
            let defaultXdebug = model.phpConfiguration?.versions.first(where: { $0.version == defaultPHPVersion })
            let xdebugDescription = model.phpConfigurationReadPending
                ? "Checking Xdebug status"
                : model.phpConfigurationError ?? defaultXdebug.map { $0.xdebugEnabled ? "On for PHP \($0.version)" : "Off · requests stay fast" } ?? "Xdebug status unavailable"
            VStack(spacing: 0) {
                HStack(spacing: VaelenUI.spacing12) {
                    ProtoGlyph(kind: .bolt, size: 20, strokeWidth: 1.5, color: VaelenUI.secondaryLabel(for: colorScheme))
                        .frame(width: 20, height: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Xdebug").font(VaelenUI.bodyText)
                        Text(xdebugDescription)
                            .font(VaelenUI.detailText)
                            .foregroundStyle(VaelenUI.secondaryLabel(for: colorScheme))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Toggle("Xdebug", isOn: Binding(
                        get: { defaultXdebug?.xdebugEnabled ?? false },
                        set: { enabled in
                            guard let version = defaultXdebug?.version else { return }
                            Task { await model.setPHPXdebug(version: version, enabled: enabled) }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(SettingsPrototypeToggleStyle(width: 32, height: 18, knob: 14))
                    .disabled(defaultXdebug == nil || model.phpConfigurationReadPending || model.phpConfigurationSaving || model.phpRequestInFlight)
                    .accessibilityLabel("Xdebug for default PHP runtime")
                }
                .padding(.horizontal, VaelenUI.spacing12)
                .frame(minHeight: 48)
            }
            .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous))
        }
    }

    private var runtimeSeparator: some View {
        Rectangle().fill(VaelenUI.separator(for: colorScheme)).frame(height: 0.5).padding(.leading, 44)
    }

    private func runtimeRow<Control: View>(tile: String, tint: Color, title: String, detail: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: VaelenUI.spacing12) {
            Text(tile)
                .font(.system(size: tile == "PHP" ? 7 : 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(tint, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(VaelenUI.bodyText)
                Text(detail).font(VaelenUI.detailText).foregroundStyle(VaelenUI.secondaryLabel(for: colorScheme)).lineLimit(1)
            }
            Spacer(minLength: VaelenUI.spacing8)
            control()
        }
        .padding(.horizontal, VaelenUI.spacing12)
        .frame(minHeight: 48)
        .accessibilityElement(children: .contain)
    }

    private func runtimeVersion(_ version: String) -> some View {
        HStack(spacing: VaelenUI.spacing4) {
            Text(version).font(.system(size: 12, weight: .medium)).monospacedDigit().padding(.leading, 10)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .medium)).padding(.trailing, 6)
        }
        .frame(height: 24)
        .background(VaelenUI.mediumFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func phpUpdateDetail(_ update: (from: PHPRuntimeVersion, to: String)) -> String {
        let family = PHPVersion(update.to)?.family ?? update.to
        if let release = model.phpReleaseNotices.first(where: { $0.family == family })?.upstreamRelease, release.isSecurity {
            let formatter = DateFormatter()
            formatter.locale = .current
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "d MMM"
            let count = update.from.usedByProjectCount
            return "Security release from \(formatter.string(from: release.releasedAt)). \(count) \(count == 1 ? "site" : "sites") use PHP \(family)."
        }
        return "Installed PHP \(update.from.version)."
    }

    private func phpUpdatePrompt(_ update: (from: PHPRuntimeVersion, to: String)) -> some View {
        VStack(alignment: .leading, spacing: VaelenUI.spacing12) {
            HStack(alignment: .top, spacing: 10) {
                ProtoGlyph(kind: .info, size: 20, strokeWidth: 1.5, color: settingsAccentTint(for: colorScheme))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("PHP \(update.to) is available")
                        .font(VaelenUI.bodyText)
                    Text(phpUpdateDetail(update))
                        .font(VaelenUI.detailText)
                        .foregroundStyle(VaelenUI.secondaryLabel(for: colorScheme))
                        .lineSpacing(4.4)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: VaelenUI.spacing6) {
                Spacer(minLength: 0)
                Button("Later") { dismissedPHPUpdate = update.to }
                    .buttonStyle(SettingsPlainButtonStyle())
                Button {
                    Task { await model.updatePHP(update.to, replacing: update.from.version) }
                } label: {
                    if model.phpRequestInFlight {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text(model.phpRequestTarget == update.to ? "Updating…" : "PHP busy…")
                        }
                    } else {
                        Text("Update PHP")
                    }
                }
                .buttonStyle(DaybreakPrimaryButtonStyle(size: .small))
                .disabled(model.phpRequestInFlight)
                .accessibilityIdentifier("php-update-prompt-action")
            }
        }
        .padding(VaelenUI.spacing12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("php-update-prompt")
    }

    private var shouldSpacerBeforeFooter: Bool {
        switch model.state {
        case .connecting: return model.earlyProjectList?.isEmpty != false
        case .unavailable: return model.earlyProjectList?.isEmpty != false
        case .incompatible: return true
        case .running(_, let projects, _, _, _, _, _, _, _):
            return selectedSection == .projects && projects.isEmpty
        }
    }

    private func presentSettings() {
        onOpenSettings()
    }

    private func showAppMenu() {
        let menu = VaelenAppMenuView(
            model: model,
            usesReducedTransparency: usesReducedTransparency,
            onOpenWorkspace: onOpenWorkspace,
            onOpenSettings: onOpenSettings,
            onNewLaravelProject: { isLaravelWizardPresented = true }
        )
        StatusPanelController.shared.toggleAppMenu {
            NSHostingView(rootView: menu)
        }
    }

    private func sectionButton(_ section: Section, title: String, symbol: String) -> some View {
        let isSelected = selectedSection == section
        let isFocused = focusedSection == section
        return Button {
            withAnimation(model.settingsFixtureReduceMotion || systemReduceMotion ? .easeOut(duration: 0.22) : VaelenUI.controlSpring) {
                selectedSection = section
            }
        } label: {
            VStack(spacing: VaelenUI.spacing4) {
                ProtoGlyph(kind: sectionGlyph(section), size: 20, strokeWidth: 1.7, color: isSelected ? VaelenUI.primaryLabel(for: colorScheme) : VaelenUI.secondaryLabel(for: colorScheme))
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .contentShape(RoundedRectangle(cornerRadius: VaelenUI.controlRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSelected ? VaelenUI.primaryLabel(for: colorScheme) : VaelenUI.secondaryLabel(for: colorScheme))
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: VaelenUI.controlRadius, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.17) : Color.white)
                    .overlay {
                        RoundedRectangle(cornerRadius: VaelenUI.controlRadius, style: .continuous)
                            .strokeBorder(VaelenUI.separator(for: colorScheme), lineWidth: 0.65)
                    }
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.24 : 0.10), radius: 2, x: 0, y: 1)
            }
        }
        .overlay(alignment: .top) {
            if sectionNeedsAttention(section) || sectionHasUpdate(section) {
                Circle()
                    .fill(sectionNeedsAttention(section) ? VaelenUI.attention : VaelenUI.daybreakTint(for: colorScheme))
                    .frame(width: 7, height: 7)
                    .overlay(Circle().strokeBorder(colorScheme == .dark ? Color(hex: 0x2A2A2B) : Color.white, lineWidth: 1))
                    .offset(x: 11, y: 7)
                    .accessibilityHidden(true)
            }
        }
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(VaelenUI.daybreakTint(for: colorScheme), lineWidth: 2)
            }
        }
        .focused($focusedSection, equals: section)
        .accessibilityLabel(title)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityHint(section == .projects ? "Show sites" : section == .services ? "Show services" : "Show runtimes")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func sectionGlyph(_ section: Section) -> ProtoGlyph.Kind {
        switch section {
        case .projects: .sites
        case .services: .services
        case .runtimes: .runtimes
        }
    }

    private func sectionNeedsAttention(_ section: Section) -> Bool {
        section == .services && (model.serviceError != nil || model.serviceReadiness == .attention)
    }

    private func sectionHasUpdate(_ section: Section) -> Bool {
        section == .runtimes && model.hasInstallablePHPUpdate
    }

    private func selectSection(_ section: Section) {
        withAnimation(model.settingsFixtureReduceMotion || systemReduceMotion ? .easeOut(duration: VaelenUI.fadeDuration) : VaelenUI.controlSpring) {
            selectedSection = section
        }
    }
}

@MainActor
enum SettingsWindowActivation {
    private static var settingsOpenRequested = false

    static func suppressUnrequestedSettingsPresentation() {
        guard settingsOpenRequested else {
            NSApplication.shared.windows.first(where: {
                $0.title.localizedCaseInsensitiveContains("Settings")
            })?.orderOut(nil)
            return
        }
        settingsOpenRequested = false
    }

    static func openSettings(_ openSettings: () -> Void) {
        settingsOpenRequested = true
        StatusPanelController.shared.close()
        activateApplication()
        openSettings()
        DispatchQueue.main.async { bringForward() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { bringForward() }
    }

    static func openWorkspace(_ openWorkspace: () -> Void) {
        StatusPanelController.shared.close()
        activateApplication()
        openWorkspace()
        DispatchQueue.main.async { bringWorkspaceForward() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { bringWorkspaceForward() }
    }

    static func activateApplication() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        _ = NSRunningApplication.current.activate(options: [.activateAllWindows])
    }

    static func bringForward() {
        guard let window = NSApplication.shared.windows.first(where: {
            $0.isVisible && $0.title.localizedCaseInsensitiveContains("Settings")
        }) else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }

        window.orderFrontRegardless()
        activateApplication()
        window.makeKeyAndOrderFront(nil)
        activateApplication()
    }

    private static func bringWorkspaceForward() {
        guard let window = NSApplication.shared.windows.first(where: {
            $0.isVisible && $0.title.localizedCaseInsensitiveContains("Workspace")
        }) else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFrontRegardless()
        activateApplication()
        window.makeKeyAndOrderFront(nil)
        activateApplication()
    }
}

struct SettingsMenuCommand: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Settings…") {
            SettingsWindowActivation.openSettings { openSettings() }
        }
        .keyboardShortcut(",", modifiers: .command)
    }
}

struct WorkspaceMenuCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open Workspace") {
            SettingsWindowActivation.openWorkspace { openWindow(id: "workspace") }
        }
    }
}

struct PopoverSectionHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
    }
}

struct PHPReleaseNoticeView: View {
    let report: PHPUpdateReport
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let release = report.upstreamRelease {
            HStack(alignment: .top, spacing: 10) {
                ProtoGlyph(kind: release.isSecurity ? .warn : .info, size: 20, strokeWidth: 1.5, color: release.isSecurity ? Color(hex: 0xC77412) : settingsAccentTint(for: colorScheme))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("PHP \(release.version) \(release.isSecurity ? "security release" : "released")")
                        .font(VaelenUI.bodyText)
                    Text("Official PHP release · \(release.formattedReleaseDate())")
                        .font(VaelenUI.detailText).foregroundStyle(.secondary).lineSpacing(4.4)
                    if !report.upstreamPackageAvailable {
                        Text("A Vaelen package for PHP \(release.version) is not currently available.")
                            .font(VaelenUI.detailText).foregroundStyle(.secondary).lineSpacing(4.4).fixedSize(horizontal: false, vertical: true)
                    }
                    if report.source.error != nil {
                        Text("Showing the last confirmed official release. The latest check failed.")
                            .font(VaelenUI.detailText).foregroundStyle(VaelenUI.attention)
                    }
                    Link("Release notes on php.net", destination: release.announcementURL).font(VaelenUI.detailText)
                }
                Spacer(minLength: 0)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous).fill(VaelenUI.subtleFill(for: colorScheme))
                    if release.isSecurity {
                        RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous).fill(Color(hex: 0xC77412).opacity(0.12))
                    }
                }
            }
        }
    }
}
