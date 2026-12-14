import AppKit
import SwiftUI

enum MenuBarIconState: Equatable, CaseIterable {
    case running
    case starting
    case updating
    case sharing
    case attention
    case coreOff

    var title: String {
        switch self {
        case .running: "Running"
        case .starting: "Starting"
        case .updating: "Updating"
        case .sharing: "Sharing"
        case .attention: "Attention"
        case .coreOff: "Core off"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .running: "Vaelen, Running"
        case .starting: "Vaelen, Starting"
        case .updating: "Vaelen, Updating"
        case .sharing: "Vaelen, Sharing"
        case .attention: "Vaelen, Attention"
        case .coreOff: "Vaelen Core is off"
        }
    }

    var animates: Bool { self == .starting || self == .updating }
}

@MainActor
final class StatusItemController: NSObject {
    static let shared = StatusItemController()

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var iconState: MenuBarIconState = .running
    private var animationTimer: Timer?
    private var animationPhase: CGFloat = 0
    private var isHighlighted = false
    private var showsStatusBadge = true
    private var runningSitesCount: Int?
    private let attentionBadge = NSView(frame: .zero)
    var onToggle: () -> Void = {}

    var anchorFrame: NSRect? { item.button?.window?.frame }
    var anchorWindow: NSWindow? { item.button?.window }

    static func previewImage(for state: MenuBarIconState, dark: Bool) -> NSImage {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        return StatusGlyphRenderer.image(state: state, phase: 0.25, highlighted: false, appearance: appearance)
    }

    private override init() {
        super.init()
        guard let button = item.button else { return }
        button.imagePosition = .imageOnly
        attentionBadge.wantsLayer = true
        attentionBadge.layer?.cornerRadius = 2.08
        button.addSubview(attentionBadge)
        renderIcon()
        button.setAccessibilityLabel(iconState.accessibilityLabel)
        button.setAccessibilityHelp("Opens Vaelen sites, services, and runtimes.")
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp])
    }

    func update(state: MenuBarIconState, showsStatusBadge: Bool, runningSitesCount: Int?) {
        let stateChanged = iconState != state
        let presentationChanged = self.showsStatusBadge != showsStatusBadge || self.runningSitesCount != runningSitesCount
        guard stateChanged || presentationChanged else { return }
        iconState = state
        self.showsStatusBadge = showsStatusBadge
        self.runningSitesCount = runningSitesCount
        if stateChanged {
            animationPhase = 0
            animationTimer?.invalidate()
            animationTimer = nil
            if state.animates {
                animationTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.animationPhase = (self.animationPhase + 1.0 / 24.0).truncatingRemainder(dividingBy: 1)
                        self.renderIcon()
                    }
                }
            }
        }
        renderIcon()
    }

    func refreshAppearance() {
        renderIcon()
    }

    private func renderIcon() {
        guard let button = item.button else { return }
        item.length = runningSitesCount == nil ? NSStatusItem.squareLength : NSStatusItem.variableLength
        button.title = ""
        button.imagePosition = .imageOnly
        let displayedState: MenuBarIconState = showsStatusBadge || ![.attention, .sharing, .updating].contains(iconState) ? iconState : .running
        button.image = StatusGlyphRenderer.image(
            state: displayedState,
            phase: animationPhase,
            highlighted: isHighlighted,
            appearance: button.effectiveAppearance,
            isTemplate: true,
            includesAttentionBadge: false,
            count: runningSitesCount
        )
        let imageX = runningSitesCount == nil ? button.bounds.midX - 10 : button.bounds.minX + 2
        let imageOrigin = NSPoint(x: imageX, y: button.bounds.midY - 10)
        attentionBadge.frame = NSRect(x: imageOrigin.x + 14, y: imageOrigin.y + 1.2, width: 5.2, height: 5.2)
        attentionBadge.layer?.backgroundColor = NSColor(calibratedRed: 0xF5 / 255, green: 0xA5 / 255, blue: 0x24 / 255, alpha: 1).cgColor
        attentionBadge.isHidden = iconState != .attention || !showsStatusBadge
        let countDescription = runningSitesCount.map { ", \($0) running sites" } ?? ""
        button.setAccessibilityLabel(iconState.accessibilityLabel + countDescription)
    }

    func highlight(_ isHighlighted: Bool) {
        self.isHighlighted = isHighlighted
        item.button?.highlight(isHighlighted)
        renderIcon()
    }

    @objc private func clicked() {
        onToggle()
    }
}

private enum StatusGlyphRenderer {
    private static let canvasSize = NSSize(width: 20, height: 20)
    private static let scale: CGFloat = 0.28

    static func image(
        state: MenuBarIconState,
        phase: CGFloat,
        highlighted: Bool,
        appearance: NSAppearance? = nil,
        isTemplate: Bool = false,
        includesAttentionBadge: Bool = true,
        count: Int? = nil
    ) -> NSImage {
        let countText = count.map { "\($0)" }
        let countFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let countWidth = countText.map { ($0 as NSString).size(withAttributes: [.font: countFont]).width } ?? 0
        let size = NSSize(width: canvasSize.width + (count == nil ? 0 : 4 + countWidth), height: canvasSize.height)
        let image = NSImage(size: size, flipped: false) { rect in
            let glyphRect = NSRect(x: 0, y: 0, width: canvasSize.width, height: canvasSize.height)
            if let appearance {
                appearance.performAsCurrentDrawingAppearance {
                    draw(state: state, phase: phase, highlighted: highlighted, includesAttentionBadge: includesAttentionBadge, in: glyphRect)
                }
            } else {
                draw(state: state, phase: phase, highlighted: highlighted, includesAttentionBadge: includesAttentionBadge, in: glyphRect)
            }
            if let countText {
                let textRect = NSRect(x: canvasSize.width + 4, y: (canvasSize.height - countFont.ascender + countFont.descender) / 2 - countFont.descender, width: countWidth, height: countFont.ascender - countFont.descender)
                (countText as NSString).draw(in: textRect, withAttributes: [.font: countFont, .foregroundColor: NSColor.black])
            }
            return true
        }
        image.isTemplate = isTemplate
        return image
    }

    private static func draw(state: MenuBarIconState, phase: CGFloat, highlighted: Bool, includesAttentionBadge: Bool, in rect: NSRect) {
        let label = highlighted ? NSColor.white : NSColor.labelColor
        let leftArm = armPath(left: true, yOffset: 2)
        let backArm = armPath(left: false, yOffset: 2)
        let isDimmed = state == .starting
        let opacity = isDimmed ? 0.42 + 0.18 * (0.5 + 0.5 * sin(phase * 2 * .pi)) : 1

        if state == .coreOff {
            label.withAlphaComponent(0.6).setStroke()
            leftArm.lineWidth = 0.88
            backArm.lineWidth = 0.88
            leftArm.stroke()
            backArm.stroke()
            return
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.cgContext.saveGState()
        NSGraphicsContext.current?.cgContext.setAlpha(opacity)
        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [label.withAlphaComponent(0.82).cgColor, label.withAlphaComponent(0.42).cgColor] as CFArray,
            locations: [0, 1]
        ) {
            let context = NSGraphicsContext.current!.cgContext
            context.saveGState()
            backArm.addClip()
            let top = point(50, 21)
            let bottom = point(50, 75)
            context.drawLinearGradient(gradient, start: top, end: bottom, options: [])
            context.restoreGState()
        }
        let crossCut = armPath(left: true, yOffset: 2)
        crossCut.lineWidth = 1.12
        crossCut.lineCapStyle = .round
        NSGraphicsContext.current?.compositingOperation = .clear
        crossCut.stroke()
        NSGraphicsContext.current?.compositingOperation = .sourceOver
        label.withAlphaComponent(opacity).setFill()
        leftArm.fill()
        NSGraphicsContext.current?.cgContext.restoreGState()
        NSGraphicsContext.restoreGraphicsState()

        if [.attention, .sharing, .updating].contains(state) {
            NSGraphicsContext.current?.compositingOperation = .clear
            circle(centerX: 83, centerY: 19, radius: 21).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
        }

        switch state {
        case .attention:
            if includesAttentionBadge {
                NSColor(calibratedRed: 0xF5 / 255, green: 0xA5 / 255, blue: 0x24 / 255, alpha: 1).setFill()
                circle(centerX: 83, centerY: 19, radius: 13).fill()
            }
        case .sharing:
            label.setStroke()
            let ring = circle(centerX: 83, centerY: 19, radius: 11.5)
            ring.lineWidth = 0.8
            ring.stroke()
            label.setFill()
            circle(centerX: 83, centerY: 19, radius: 4).fill()
        case .updating:
            let ring = circle(centerX: 83, centerY: 19, radius: 11)
            ring.lineWidth = 0.8
            label.withAlphaComponent(0.3).setStroke()
            ring.stroke()
            let arc = NSBezierPath()
            let start = phase * 2 * .pi
            arc.appendArc(withCenter: point(83, 19), radius: 11 * scale, startAngle: start * 180 / .pi, endAngle: (start + .pi * 0.58) * 180 / .pi, clockwise: false)
            arc.lineWidth = 0.8
            arc.lineCapStyle = .round
            label.setStroke()
            arc.stroke()
        case .running, .starting, .coreOff:
            break
        }
    }

    private static func armPath(left: Bool, yOffset: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        if left {
            path.move(to: point(20.6, 23.4 + yOffset))
            path.quadCurve(to: point(22.4, 21 + yOffset), control: point(19.8, 21 + yOffset))
            path.line(to: point(35.1, 21 + yOffset))
            path.quadCurve(to: point(37.9, 22.9 + yOffset), control: point(37.1, 21 + yOffset))
            path.line(to: point(57.5, 72.6 + yOffset))
            path.quadCurve(to: point(55.9, 75 + yOffset), control: point(58.5, 75 + yOffset))
            path.line(to: point(45.7, 75 + yOffset))
            path.quadCurve(to: point(42.9, 73.1 + yOffset), control: point(43.7, 75 + yOffset))
        } else {
            path.move(to: point(66.1, 22.8 + yOffset))
            path.quadCurve(to: point(68.9, 21 + yOffset), control: point(66.9, 21 + yOffset))
            path.line(to: point(78.7, 21 + yOffset))
            path.quadCurve(to: point(80.3, 23.5 + yOffset), control: point(81.3, 21 + yOffset))
            path.line(to: point(58.7, 74.3 + yOffset))
            path.quadCurve(to: point(57, 74.7 + yOffset), control: point(58.1, 75.4 + yOffset))
            path.line(to: point(50.9, 61.1 + yOffset))
        }
        path.close()
        return path
    }

    private static func circle(centerX: CGFloat, centerY: CGFloat, radius: CGFloat) -> NSBezierPath {
        let diameter = radius * 2 * scale
        let center = point(centerX, centerY)
        return NSBezierPath(ovalIn: NSRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter))
    }

    private static func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
        NSPoint(x: 10 + (x - 50) * scale, y: 10 + (49 - y) * scale)
    }
}

private extension NSBezierPath {
    func quadCurve(to end: NSPoint, control: NSPoint) {
        let start = currentPoint
        let firstControl = NSPoint(
            x: start.x + (control.x - start.x) * 2 / 3,
            y: start.y + (control.y - start.y) * 2 / 3
        )
        let secondControl = NSPoint(
            x: end.x + (control.x - end.x) * 2 / 3,
            y: end.y + (control.y - end.y) * 2 / 3
        )
        curve(to: end, controlPoint1: firstControl, controlPoint2: secondControl)
    }
}

@MainActor
final class StatusPanelController: NSObject {
    static let shared = StatusPanelController()

    private var panel: StatusPanel?
    private var menuPanel: VaelenMenuPanel?
    private var menuMonitors: [Any] = []
    private var monitors: [Any] = []
    private var makeContent: (() -> NSView)?
    private var isPresented = false
    private var fixturePresentationScheduled = false
    private var didConfigure = false

    private override init() {
        super.init()
    }

    func configure(makeContent: @escaping () -> NSView, opensFixturePopover: Bool) -> Bool {
        let isFirstConfiguration = !didConfigure
        didConfigure = true
        self.makeContent = makeContent
        StatusItemController.shared.onToggle = { [weak self] in self?.toggle() }
        #if VAELEN_SETTINGS_FIXTURES
        if opensFixturePopover, !fixturePresentationScheduled {
            fixturePresentationScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(400)) { [weak self] in
                self?.present()
            }
        }
        #endif
        return isFirstConfiguration
    }

    func toggle() {
        if isPresented { close() } else { present() }
    }

    func updateContentSize(_ size: CGSize) {
        guard isPresented, let panel else { return }
        position(panel, contentSize: size)
    }

    func present() {
        guard !isPresented, let makeContent else { return }
        isPresented = true
        let panel = self.panel ?? makePanel(content: makeContent())
        self.panel = panel
        position(panel)
        StatusItemController.shared.highlight(true)
        panel.orderFrontRegardless()
        panel.makeKey()
        installMouseMonitors()
    }

    func close() {
        guard isPresented else { return }
        isPresented = false
        hideAppMenu()
        removeMouseMonitors()
        StatusItemController.shared.highlight(false)
        panel?.orderOut(nil)
    }

    func toggleAppMenu(makeContent: @escaping () -> NSView) {
        if menuPanel?.isVisible == true {
            hideAppMenu()
        } else {
            showAppMenu(makeContent: makeContent)
        }
    }

    func hideAppMenu() {
        guard let menuPanel else { return }
        self.menuPanel = nil
        menuPanel.orderOut(nil)
        menuMonitors.forEach(NSEvent.removeMonitor)
        menuMonitors = []
    }

    private func showAppMenu(makeContent: () -> NSView) {
        hideAppMenu()
        guard let panel else { return }
        let content = makeContent()
        let fitting = content.fittingSize
        let width: CGFloat = 230
        let height = fitting.height
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(panel.frame) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? panel.frame
        var x = panel.frame.maxX - 12 - width
        x = min(max(x, visible.minX + 4), visible.maxX - width - 4)
        var y = panel.frame.minY + 6 - height
        y = max(y, visible.minY + 4)
        let menuPanel = VaelenMenuPanel(contentRect: NSRect(x: x, y: y, width: width, height: height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        menuPanel.isOpaque = false
        menuPanel.backgroundColor = .clear
        menuPanel.hasShadow = true
        menuPanel.hidesOnDeactivate = false
        menuPanel.level = .statusBar
        menuPanel.isReleasedWhenClosed = false
        menuPanel.onEscape = { [weak self] in self?.hideAppMenu() }
        menuPanel.contentView = content
        self.menuPanel = menuPanel
        menuPanel.orderFrontRegardless()
        menuPanel.makeKey()
        installMenuMonitors()
    }

    private func installMenuMonitors() {
        menuMonitors.forEach(NSEvent.removeMonitor)
        menuMonitors = []
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.closeMenuIfOutside() }
        }) {
            menuMonitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.closeMenuIfOutside() }
            return event
        }) {
            menuMonitors.append(monitor)
        }
    }

    private func closeMenuIfOutside() {
        let location = NSEvent.mouseLocation
        if menuPanel?.frame.contains(location) == true { return }
        if panel?.frame.contains(location) == true { return }
        hideAppMenu()
    }

    private func makePanel(content: NSView) -> StatusPanel {
        let panel = StatusPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false
        panel.onEscape = { [weak self] in self?.close() }
        panel.contentView = content
        return panel
    }

    private func position(_ panel: NSPanel, contentSize: CGSize? = nil) {
        let size = contentSize ?? panel.contentView?.fittingSize ?? NSSize(width: 340, height: 1)
        let width: CGFloat = 340
        let anchor = StatusItemController.shared.anchorFrame ?? NSRect(x: NSScreen.main?.frame.midX ?? 600, y: NSScreen.main?.visibleFrame.maxY ?? 800, width: 24, height: 24)
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? anchor
        let height = min(max(1, size.height), max(1, visible.height - 40))
        let x = min(visible.maxX - width, max(visible.minX, anchor.midX - width / 2))
        let y = min(anchor.minY - 4 - height, visible.maxY - height)
        let frame = NSRect(x: x.rounded(), y: max(visible.minY, y).rounded(), width: width, height: height)
        guard panel.frame != frame else { return }
        panel.setFrame(frame, display: true)
    }

    private func installMouseMonitors() {
        removeMouseMonitors()
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.closeIfOutside() }
        }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.closeIfOutside() }
            return event
        }) {
            monitors.append(monitor)
        }
    }

    private func closeIfOutside() {
        let location = NSEvent.mouseLocation
        if panel?.frame.contains(location) == true { return }
        if StatusItemController.shared.anchorWindow?.frame.contains(location) == true { return }
        close()
    }

    private func removeMouseMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }
}

@MainActor
private final class VaelenMenuPanel: NSPanel {
    var onEscape: () -> Void = {}

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape()
        } else {
            super.keyDown(with: event)
        }
    }
}

@MainActor
private final class StatusPanel: NSPanel {
    var onEscape: () -> Void = {}

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape()
        } else {
            super.keyDown(with: event)
        }
    }
}
