import SwiftUI
import AppKit

enum SettingsPage: String, Hashable, CaseIterable, Identifiable {
    case general, appearance, projects, php, node, rust, go, services, mail, domains, proxies, sharing, integrations, advanced, network

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .projects: "Sites"
        case .php: "PHP"
        case .node: "Node"
        case .rust: "Rust"
        case .go: "Go"
        case .services: "Services"
        case .mail: "Mail"
        case .domains: "Domains & HTTPS"
        case .proxies: "Proxies"
        case .sharing: "Sharing"
        case .integrations: "Integrations"
        case .advanced: "Advanced"
        case .network: "Network & Security"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gear"
        case .appearance: "eye"
        case .projects: "globe"
        case .php: "php"
        case .node: "N"
        case .rust: "R"
        case .go: "Go"
        case .services: "server.rack"
        case .mail: "envelope"
        case .domains: "lock"
        case .proxies: "arrow.up.right.square"
        case .sharing: "square.and.arrow.up"
        case .integrations: "key"
        case .advanced: "slider.horizontal.3"
        case .network: "network"
        }
    }

    var tileColor: Color {
        switch self {
        case .general: Color(hex: 0x8E8E93)
        case .appearance: Color(hex: 0xE0569B)
        case .projects: Color(hex: 0x4F7CD9)
        case .php: Color(hex: 0x6C78B8)
        case .node: Color(hex: 0x4A8C3F)
        case .rust: Color(hex: 0xC4572A)
        case .go: Color(hex: 0x2A9CC4)
        case .services: Color(hex: 0x3B3F46)
        case .mail: Color(hex: 0x2E8C67)
        case .domains, .network: Color(hex: 0x5B6270)
        case .proxies: Color(hex: 0x7A5AF0)
        case .sharing: Color(hex: 0x2F8FD0)
        case .integrations: Color(hex: 0x5E5CE6)
        case .advanced: Color(hex: 0x6B6B70)
        }
    }

    var keywords: String {
        switch self {
        case .general: "login dock editor terminal browser tableplus updates shortcut"
        case .appearance: "icon dock menu bar theme dark light accent colour color notifications sound"
        case .projects: "sites folders link park domain https workspace"
        case .php: "version ini memory upload xdebug extensions"
        case .node: "npm pnpm corepack version"
        case .rust: "cargo rustup toolchain build laravel"
        case .go: "gopath toolchain laravel"
        case .services: "mysql postgres valkey redis meilisearch typesense minio mongodb mariadb backup restore"
        case .mail: "mailpit smtp inbox"
        case .domains, .network: "dns tld certificate ca trust ports 80 443 tls"
        case .proxies: "proxy vite upstream"
        case .sharing: "cloudflare tunnel share expose"
        case .integrations: "mcp ai key byok api"
        case .advanced: "core logs diagnostics reset data"
        }
    }

    var group: String? {
        switch self {
        case .general, .appearance, .projects: nil
        case .php, .node, .rust, .go: "Runtimes"
        case .services, .mail: "Services"
        case .domains, .proxies, .sharing, .network: "Network"
        case .integrations, .advanced: ""
        }
    }
}

struct SettingsView: View {
    let model: AppModel
    @State private var selection: SettingsPage
    @State private var serviceListResetToken = 0
    @State private var searchText = ""
    @FocusState private var searchIsFocused: Bool
    @AppStorage("dev.vaelen.settings.appearance") private var appearance = "system"
    @AppStorage("dev.vaelen.settings.accent") private var accentName = "daybreak"
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(model: AppModel, initialPage: SettingsPage = .services) {
        self.model = model
        _selection = State(initialValue: initialPage == .network ? .domains : initialPage)
    }

    private var visiblePages: [SettingsPage] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let pages = SettingsPage.allCases.filter { $0 != .network }
        guard !query.isEmpty else { return pages }
        return pages.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.keywords.localizedCaseInsensitiveContains(query) }
    }

    private var groups: [(String?, [SettingsPage])] {
        let pages = visiblePages
        return [
            (nil, pages.filter { $0.group == nil }),
            ("Runtimes", pages.filter { $0.group == "Runtimes" }),
            ("Services", pages.filter { $0.group == "Services" }),
            ("Network", pages.filter { $0.group == "Network" }),
            ("", pages.filter { $0.group == "" })
        ].filter { !$0.1.isEmpty }
    }

    var body: some View {
        GeometryReader { proxy in
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Color.clear.frame(height: 40)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search", text: $searchText).textFieldStyle(.plain)
                        .focused($searchIsFocused)
                        .accessibilityLabel("Search settings by page or keyword")
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.horizontal, 10).padding(.bottom, 8)

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                            if group.0 == "" {
                                Color.clear.frame(height: 6)
                            }
                            if let title = group.0, !title.isEmpty {
                                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                                    .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 4)
                            } else if group.0 == nil {
                                Color.clear.frame(height: 6)
                            }
                            ForEach(group.1) { page in
                                SettingsSidebarRow(page: page, isSelected: selection == page, showsNotice: page == .integrations, showsUpdate: page == .php && !model.phpInstallableUpdates.isEmpty) {
                                    if page == .services { serviceListResetToken += 1 }
                                    selection = page
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 10)
                }
            }
            .frame(width: 216)
            .background(VaelenUI.sidebarFill(for: colorScheme, reduceTransparency: reduceTransparency), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 4)
            .padding(8)
            .frame(maxHeight: .infinity, alignment: .top)

            Group {
                switch selection {
                case .general: GeneralSettingsView()
                case .appearance: AppearanceSettingsView()
                case .services: ServicesSettingsView(model: model, listResetToken: serviceListResetToken)
                case .projects: SitesSettingsPage(model: model)
                case .php: PHPSettingsView(model: model)
                case .network: DomainsSettingsPage(model: model)
                case .mail: MailSettingsPage(model: model)
                case .domains: DomainsSettingsPage(model: model)
                case .proxies: ProxiesSettingsPage(model: model)
                case .sharing: SharingSettingsPage(model: model)
                case .node: NodeSettingsPage(model: model)
                case .rust: RustSettingsPage(model: model)
                case .go: GoSettingsPage(model: model)
                case .integrations: IntegrationsSettingsPage()
                case .advanced: AdvancedSettingsPage(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 940, height: proxy.size.height + 32, alignment: .topLeading)
        .offset(y: -32)
        .background(VaelenUI.windowBackground(for: colorScheme))
        }
        .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
        .tint((VaelenAccent(rawValue: accentName) ?? .daybreak).deepTint(for: colorScheme))
        .background(SettingsWindowChrome(selection: selection, appearance: appearance))
        .onAppear {
            SettingsWindowActivation.suppressUnrequestedSettingsPresentation()
            if !model.isSettingsFixture {
                model.startMonitoring()
                model.setProjectSettingsVisible(true)
            }
            if !model.settingsFixturePopover {
                DispatchQueue.main.async { SettingsWindowActivation.bringForward() }
            }
        }
        .onDisappear {
            if !model.isSettingsFixture { model.setProjectSettingsVisible(false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            guard let window = notification.object as? NSWindow,
                  window.isVisible,
                  (window.title.localizedCaseInsensitiveContains("Settings") || window.identifier?.rawValue.localizedCaseInsensitiveContains("settings") == true) else { return }
            window.styleMask.insert(.titled)
            window.styleMask.insert(.fullSizeContentView)
            window.styleMask.insert(.miniaturizable)
            window.styleMask.insert(.resizable)
            window.styleMask.remove(.unifiedTitleAndToolbar)
            window.titleVisibility = .hidden
            window.toolbar = nil
            window.titlebarSeparatorStyle = .none
            window.titlebarAppearsTransparent = true
            DispatchQueue.main.async {
                window.toolbar = nil
                window.styleMask.remove(.unifiedTitleAndToolbar)
                window.titlebarSeparatorStyle = .none
                window.titlebarAppearsTransparent = true
            }
            searchIsFocused = false
            if !model.isSettingsFixture {
                Task {
                    if selection == .php { await model.refreshPHPConfiguration() }
                    await model.refreshProjectRelationshipsIfVisible()
                }
            }
        }
    }
}

private struct SettingsSidebarRow: View {
    let page: SettingsPage
    let isSelected: Bool
    let showsNotice: Bool
    let showsUpdate: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
        HStack(spacing: 9) {
            Group {
                if page == .php || page == .node || page == .rust || page == .go {
                    Text(page.symbol).font(.system(size: page == .php ? 8 : 10, weight: .bold))
                } else {
                    SettingsSidebarGlyph(page: page)
                }
            }.foregroundStyle(.white)
                .frame(width: page == .php || page == .node || page == .rust || page == .go ? 20 : 13,
                       height: page == .php || page == .node || page == .rust || page == .go ? 20 : 13)
                .frame(width: 20, height: 20)
                .background(page.tileColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(.white.opacity(0.25), lineWidth: 0.5))
            Text(page.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
            Spacer(minLength: 2)
            if showsNotice {
                Text("Later").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2).background(.quaternary, in: Capsule())
            }
            if showsUpdate { Circle().fill(Color(hex: 0xD9577E)).frame(width: 6, height: 6) }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(isSelected ? Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.12) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

private struct SettingsSidebarGlyph: View {
    let page: SettingsPage

    var body: some View {
        Canvas { context, size in
            let scale = size.width / 20
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * scale, y: y * scale) }
            func stroke(_ path: Path) { context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 1.5 * scale, lineCap: .round, lineJoin: .round)) }
            var path = Path()
            switch page {
            case .general:
                path.addEllipse(in: CGRect(x: 7.4 * scale, y: 7.4 * scale, width: 5.2 * scale, height: 5.2 * scale))
                let rays: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(10, 2.8, 10, 4.8), (10, 15.2, 10, 17.2), (2.8, 10, 4.8, 10), (15.2, 10, 17.2, 10), (4.9, 4.9, 6.3, 6.3), (13.7, 13.7, 15.1, 15.1), (4.9, 15.1, 6.3, 13.7), (13.7, 6.3, 15.1, 4.9)]
                for ray in rays {
                    path.move(to: point(ray.0, ray.1)); path.addLine(to: point(ray.2, ray.3))
                }
                stroke(path)
            case .appearance:
                path.move(to: point(2, 10)); path.addQuadCurve(to: point(18, 10), control: point(10, 3.5))
                path.addQuadCurve(to: point(2, 10), control: point(10, 16.5))
                path.addEllipse(in: CGRect(x: 7.7 * scale, y: 7.7 * scale, width: 4.6 * scale, height: 4.6 * scale))
                stroke(path)
            case .projects:
                path.addEllipse(in: CGRect(x: 2.5 * scale, y: 2.5 * scale, width: 15 * scale, height: 15 * scale))
                path.move(to: point(2.5, 10)); path.addLine(to: point(17.5, 10))
                path.move(to: point(10, 2.5)); path.addCurve(to: point(13, 10), control1: point(12.2, 4.7), control2: point(13, 7.2))
                path.addCurve(to: point(10, 17.5), control1: point(13, 12.8), control2: point(12.2, 15.3))
                path.addCurve(to: point(7, 10), control1: point(7.8, 15.3), control2: point(7, 12.8))
                path.addCurve(to: point(10, 2.5), control1: point(7, 7.2), control2: point(7.8, 4.7))
                stroke(path)
            case .services:
                path.addRoundedRect(in: CGRect(x: 3 * scale, y: 3.5 * scale, width: 14 * scale, height: 5 * scale), cornerSize: CGSize(width: 1.6 * scale, height: 1.6 * scale))
                path.addRoundedRect(in: CGRect(x: 3 * scale, y: 11.5 * scale, width: 14 * scale, height: 5 * scale), cornerSize: CGSize(width: 1.6 * scale, height: 1.6 * scale))
                path.addEllipse(in: CGRect(x: 5.5 * scale, y: 5.5 * scale, width: scale, height: scale))
                path.addEllipse(in: CGRect(x: 5.5 * scale, y: 13.5 * scale, width: scale, height: scale))
                stroke(path)
            case .mail:
                path.addRoundedRect(in: CGRect(x: 2.5 * scale, y: 4.5 * scale, width: 15 * scale, height: 11 * scale), cornerSize: CGSize(width: 2 * scale, height: 2 * scale))
                path.move(to: point(3, 5.5)); path.addLine(to: point(10, 11)); path.addLine(to: point(17, 5.5))
                stroke(path)
            case .domains:
                path.addRoundedRect(in: CGRect(x: 4 * scale, y: 9 * scale, width: 12 * scale, height: 8.5 * scale), cornerSize: CGSize(width: 2 * scale, height: 2 * scale))
                path.move(to: point(7, 9)); path.addLine(to: point(7, 6.5)); path.addArc(center: point(10, 6.5), radius: 3 * scale, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                path.addLine(to: point(13, 9)); stroke(path)
            case .proxies:
                path.move(to: point(8, 4.5)); path.addLine(to: point(4.5, 4.5)); path.addLine(to: point(4.5, 15.5)); path.addLine(to: point(15.5, 15.5)); path.addLine(to: point(15.5, 12))
                path.move(to: point(11, 4)); path.addLine(to: point(16, 4)); path.addLine(to: point(16, 9)); path.move(to: point(16, 4)); path.addLine(to: point(9, 11)); stroke(path)
            case .sharing:
                path.move(to: point(10, 12.5)); path.addLine(to: point(10, 2.5)); path.move(to: point(6.5, 6)); path.addLine(to: point(10, 2.5)); path.addLine(to: point(13.5, 6))
                path.move(to: point(5, 9.5)); path.addLine(to: point(4, 9.5)); path.addLine(to: point(4, 17.5)); path.addLine(to: point(16, 17.5)); path.addLine(to: point(16, 9.5)); path.addLine(to: point(15, 9.5)); stroke(path)
            case .integrations:
                path.addEllipse(in: CGRect(x: 3.5 * scale, y: 8.5 * scale, width: 7 * scale, height: 7 * scale))
                path.move(to: point(9.5, 9.5)); path.addLine(to: point(17, 2)); path.move(to: point(14, 5)); path.addLine(to: point(16, 7)); stroke(path)
            case .advanced:
                path.move(to: point(4, 6)); path.addLine(to: point(12, 6)); path.move(to: point(15, 6)); path.addLine(to: point(16, 6))
                path.move(to: point(4, 14)); path.addLine(to: point(5, 14)); path.move(to: point(8, 14)); path.addLine(to: point(16, 14))
                path.addEllipse(in: CGRect(x: 11.9 * scale, y: 4.4 * scale, width: 3.2 * scale, height: 3.2 * scale))
                path.addEllipse(in: CGRect(x: 4.9 * scale, y: 12.4 * scale, width: 3.2 * scale, height: 3.2 * scale)); stroke(path)
            default:
                break
            }
        }
    }
}

private struct SettingsWindowChrome: NSViewRepresentable {
    let selection: SettingsPage
    let appearance: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { configure(view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { configure(view.window) }
    }

    private func configure(_ window: NSWindow?) {
        guard let window else { return }
        window.styleMask.insert(.titled)
        window.styleMask.insert(.fullSizeContentView)
        window.styleMask.insert(.miniaturizable)
        window.styleMask.insert(.resizable)
        window.styleMask.remove(.unifiedTitleAndToolbar)
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent = true
        window.toolbar = nil
        if objc_getAssociatedObject(window, &SettingsWindowChrome.positionedControlsKey) == nil {
            let shifts: [(NSWindow.ButtonType, CGFloat)] = [(.closeButton, 12), (.miniaturizeButton, 9), (.zoomButton, 6)]
            for (buttonType, shiftX) in shifts {
                guard let button = window.standardWindowButton(buttonType) else { continue }
                var frame = button.frame
                frame.origin.x += shiftX
                frame.origin.y -= 12
                button.setFrameOrigin(frame.origin)
            }
            objc_setAssociatedObject(window, &SettingsWindowChrome.positionedControlsKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            window.toolbar = nil
            window.titlebarSeparatorStyle = .none
            window.titlebarAppearsTransparent = true
        }
    }

    private static var positionedControlsKey: UInt8 = 0
}

struct SettingsPageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: Trailing

    init(_ title: String, subtitle: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.leading, 12).padding(.trailing, 20).frame(height: 52)
    }
}

struct SettingsGroup<Content: View, Header: View>: View {
    let title: String
    let footnote: String?
    let headerHeight: CGFloat
    @ViewBuilder let headerTrailing: Header
    @ViewBuilder let content: Content

    init(_ title: String, footnote: String? = nil, headerHeight: CGFloat = 0, @ViewBuilder headerTrailing: () -> Header = { EmptyView() }, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footnote = footnote
        self.headerHeight = headerHeight
        self.headerTrailing = headerTrailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                headerTrailing
            }
            .padding(.horizontal, 12)
            .frame(height: headerHeight == 0 ? nil : headerHeight)
            VStack(spacing: 0) { content }
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            if let footnote { SettingsFootnote(footnote) }
        }
    }
}

struct SettingsRow<Control: View>: View {
    let title: String
    let detail: String?
    let symbol: String?
    let leading: AnyView?
    let onTitleTap: (() -> Void)?
    @ViewBuilder let control: Control

    init(_ title: String, detail: String? = nil, symbol: String? = nil, leading: AnyView? = nil, @ViewBuilder control: () -> Control = { EmptyView() }, onTitleTap: (() -> Void)? = nil) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.leading = leading
        self.onTitleTap = onTitleTap
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            titleBlock
            Spacer(minLength: 12)
            control
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(minHeight: 44)
    }

    @ViewBuilder private var titleBlock: some View {
        if let onTitleTap {
            Button(action: onTitleTap) {
                titleContent
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows project details")
        } else {
            titleContent
        }
    }

    private var titleContent: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.accentColor)
                    .frame(width: 28, height: 28).background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            if let leading { leading }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium)).frame(height: 16.25)
                if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(minHeight: 14.85, alignment: .leading) }
            }
        }
    }
}

extension View {
    func settingsTopDivider(inset: CGFloat = 12, shows: Bool = true) -> some View {
        modifier(SettingsTopDividerModifier(inset: inset, shows: shows))
    }
}

private struct SettingsTopDividerModifier: ViewModifier {
    var inset: CGFloat
    var shows: Bool

    func body(content: Content) -> some View {
        Group {
            if shows {
                content.overlay(alignment: .top) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(height: 1)
                        .padding(.leading, inset)
                }
            } else {
                content
            }
        }
    }
}

struct SettingsFootnote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12) }
}

struct SettingsStepper: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let suffix: String

    var body: some View {
        Stepper(value: $value, in: range) { Text("\(value)\(suffix)").font(.system(size: 11, design: .rounded).monospacedDigit()) }
            .labelsHidden().accessibilityLabel("Value, \(value)\(suffix)")
    }
}

struct SettingsPopup<Value: Hashable, PopupLabel: View>: View {
    @Binding var value: Value
    let options: [Value]
    @ViewBuilder let label: (Value) -> PopupLabel
    @State private var isPresented = false

    var body: some View {
        Button { isPresented.toggle() } label: {
            HStack(spacing: 4) {
                label(value)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .padding(.leading, 10)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 6)
            }
        }
        .buttonStyle(.plain)
        .frame(height: 24)
        .background(Color.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .fixedSize()
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(spacing: 2) {
                ForEach(options, id: \.self) { option in
                    Button {
                        value = option
                        isPresented = false
                    } label: {
                        HStack(spacing: 7) {
                            Group {
                                if value == option { Image(systemName: "checkmark") }
                                else { Color.clear }
                            }
                            .frame(width: 12)
                            label(option).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .font(.system(size: 12))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(5)
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}

struct SettingsCopyGlyph: View {
    var size: CGFloat = 19
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, canvasSize in
            let s = canvasSize.width / 20
            func rect(_ x: CGFloat, _ y: CGFloat) -> Path {
                Path(roundedRect: CGRect(x: x * s, y: y * s, width: 9.6 * s, height: 9.6 * s), cornerRadius: 2.4 * s)
            }
            context.stroke(rect(3.2, 3.2), with: .color(VaelenUI.secondaryLabel(for: colorScheme)), lineWidth: 1.6 * s)
            context.stroke(rect(7.2, 7.2), with: .color(VaelenUI.secondaryLabel(for: colorScheme)), lineWidth: 1.6 * s)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct SettingsCopyValue: View {
    let title: String
    let value: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 5) {
            Text(value).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).textSelection(.enabled)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
            } label: {
                Group {
                    if copied {
                        Image(systemName: "checkmark").font(.system(size: 12, weight: .medium)).foregroundStyle(VaelenUI.running)
                    } else {
                        SettingsCopyGlyph()
                    }
                }
                .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain).help("Copy \(title)").accessibilityLabel("Copy \(title)")
        }
    }
}

struct SettingsAddRow: View {
    let title: String
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(settingsAccentTint(for: colorScheme))
                    .frame(width: 28, height: 28)
                    .background(settingsAccentTint(for: colorScheme).opacity(colorScheme == .light ? 0.16 : 0.22), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(title).font(.system(size: 13, weight: .medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SettingsStateBadge: View {
    enum Tone { case healthy, attention, pending, neutral }
    let title: String
    let tone: Tone

    var body: some View {
        Text(title).font(.caption.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(color.opacity(0.11), in: Capsule())
            .accessibilityLabel("Status: \(title)")
    }

    private var color: Color {
        switch tone {
        case .healthy: .green
        case .attention: .orange
        case .pending: .accentColor
        case .neutral: .secondary
        }
    }
}

struct SettingsStateDot: View {
    let title: String
    let tone: SettingsStateBadge.Tone

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            if !title.isEmpty { Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
        }
        .fixedSize()
        .accessibilityLabel(title)
    }

    private var color: Color {
        switch tone {
        case .healthy: .green
        case .attention: .orange
        case .pending: .accentColor
        case .neutral: Color.secondary.opacity(0.7)
        }
    }
}

struct SettingsInsetCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        content.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.72), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 1))
    }
}

struct SettingsDestructiveTint: ViewModifier {
    func body(content: Content) -> some View { content.tint(.red) }
}

extension View {
    func settingsDestructiveTint() -> some View { modifier(SettingsDestructiveTint()) }
}
