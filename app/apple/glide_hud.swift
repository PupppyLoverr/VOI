import QuartzCore
import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import CoreText
import Foundation

private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

/// Reads a JSON number whether it arrived as an integer or a double.
private func num(_ value: Any?) -> Double? {
    if let n = value as? NSNumber { return n.doubleValue }
    if let d = value as? Double { return d }
    if let i = value as? Int { return Double(i) }
    return nil
}

/// The engine sends screen pixels; older callers send fractions of the
/// screen. Values are fractions only when both are within 0...1.
private func isFraction(_ x: Double, _ y: Double) -> Bool {
    return x >= 0 && x <= 1 && y >= 0 && y <= 1
}

/// A point for CGEvent: global display space, top-left origin, in points.
/// Pixel values are taken in the main display's point space.
private func screenPoint(_ x: Double, _ y: Double) -> CGPoint {
    let bounds = CGDisplayBounds(CGMainDisplayID())
    if isFraction(x, y) {
        return CGPoint(x: bounds.origin.x + bounds.size.width * CGFloat(x),
                       y: bounds.origin.y + bounds.size.height * CGFloat(y))
    }
    return CGPoint(x: bounds.origin.x + CGFloat(x), y: bounds.origin.y + CGFloat(y))
}

/// The same point as a fraction of the main display, top-left origin, for
/// the overlay.
private func overlayFraction(_ x: Double, _ y: Double) -> (CGFloat, CGFloat) {
    if isFraction(x, y) { return (CGFloat(x), CGFloat(y)) }
    let bounds = CGDisplayBounds(CGMainDisplayID())
    guard bounds.width > 0, bounds.height > 0 else { return (0.5, 0.5) }
    return ((CGFloat(x) - bounds.origin.x) / bounds.width, (CGFloat(y) - bounds.origin.y) / bounds.height)
}

/// A width or height for the overlay: fractions pass through, pixels are
/// divided by the main display's size.
private func overlayExtent(_ value: Double, horizontal: Bool) -> CGFloat {
    if value >= 0 && value <= 1 { return CGFloat(value) }
    let bounds = CGDisplayBounds(CGMainDisplayID())
    let side = horizontal ? bounds.width : bounds.height
    return side > 0 ? CGFloat(value) / side : 0.1
}

/// A scroll amount for CGEvent, clamped so odd input can't trap.
private func wheelDelta(_ value: Any?, _ fallback: Double) -> Int32 {
    let v = num(value) ?? fallback
    guard v.isFinite else { return Int32(fallback) }
    return Int32(max(-100_000, min(100_000, v)))
}

/// How long the agent cursor halo takes to reach a target. A click waits
/// for it so the user sees where Glide acts first.
private func haloLead() -> CFTimeInterval {
    return reduceMotion ? 0 : 0.12
}

/// Eases the halo to a point. Drawing only: the system pointer is not moved.
private func showHalo(_ x: Double, _ y: Double, press: Bool) {
    let (fx, fy) = overlayFraction(x, y)
    let lead = haloLead()
    GlideAnnotationOverlay.shared.halo(x: fx, y: fy, press: press, duration: lead)
    if press && lead > 0 && !Thread.isMainThread {
        usleep(useconds_t(lead * 1_000_000))
    }
}

private struct GlideAnnotation {
    let kind: String
    let x: CGFloat
    let y: CGFloat
    let w: CGFloat
    let h: CGFloat
    let text: String
    let expiresAt: TimeInterval
}

private final class GlideAnnotationCanvas: NSView {
    var items: [GlideAnnotation] = []
    private var halo: CAShapeLayer?

    /// A thin accent border around the screen while Glide is acting.
    func illuminate() {
        wantsLayer = true
        guard let layer else { return }
        layer.sublayers?.filter { $0.name == "edge" }.forEach { $0.removeFromSuperlayer() }
        let edge = CAShapeLayer()
        edge.name = "edge"
        edge.frame = bounds
        edge.path = CGPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5), transform: nil)
        edge.fillColor = NSColor.clear.cgColor
        edge.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.5).cgColor
        edge.lineWidth = 3
        layer.addSublayer(edge)
        if !reduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.25
            edge.add(fade, forKey: "fade")
        }
    }

    /// Moves the agent cursor halo to a point in view coordinates. It eases
    /// from where it was, or from the pointer the first time.
    func moveHalo(to target: CGPoint, press: Bool, duration: CFTimeInterval) {
        wantsLayer = true
        guard let layer else { return }
        let ring: CAShapeLayer
        if let existing = halo {
            ring = existing
        } else {
            ring = CAShapeLayer()
            ring.name = "halo"
            let size: CGFloat = 26
            ring.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            ring.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 2, dy: 2), transform: nil)
            ring.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
            ring.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.9).cgColor
            ring.lineWidth = 2
            ring.shadowColor = NSColor.black.cgColor
            ring.shadowOpacity = 0.18
            ring.shadowRadius = 3
            ring.shadowOffset = .zero
            ring.contentsScale = window?.backingScaleFactor ?? 2
            var start = target
            if let window {
                let mouse = window.convertPoint(fromScreen: NSEvent.mouseLocation)
                start = convert(mouse, from: nil)
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ring.position = start
            CATransaction.commit()
            layer.addSublayer(ring)
            halo = ring
        }
        let from = ring.presentation()?.position ?? ring.position
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.position = target
        ring.opacity = 1
        CATransaction.commit()
        if duration > 0 {
            let slide = CABasicAnimation(keyPath: "position")
            slide.fromValue = NSValue(point: from)
            slide.toValue = NSValue(point: target)
            slide.duration = duration
            slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ring.add(slide, forKey: "slide")
        }
        if press {
            let tap = CABasicAnimation(keyPath: "transform.scale")
            tap.fromValue = 1.0
            tap.toValue = 0.78
            tap.duration = 0.09
            tap.autoreverses = true
            tap.beginTime = CACurrentMediaTime() + duration
            ring.add(tap, forKey: "press")
        }
    }

    func clearHalo() {
        halo?.removeFromSuperlayer()
        halo = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let now = Date().timeIntervalSince1970
        items.removeAll { $0.expiresAt < now }
        if items.isEmpty { return }
        let W = bounds.width
        let H = bounds.height

        for item in items {
            let rx = item.x * W
            let ry = H - (item.y * H)
            let rw = max(24.0, item.w * W)
            let rh = max(24.0, item.h * H)
            let rect = NSRect(x: rx - rw * 0.5, y: ry - rh * 0.5, width: rw, height: rh)

            NSColor.controlAccentColor.withAlphaComponent(0.10).setFill()
            NSColor.controlAccentColor.withAlphaComponent(0.85).setStroke()
            let path = item.kind == "circle"
                ? NSBezierPath(ovalIn: rect)
                : NSBezierPath(roundedRect: rect, xRadius: 10.0, yRadius: 10.0)
            path.lineWidth = 2.0
            path.fill()
            path.stroke()

            if !item.text.isEmpty {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: NSColor.white,
                ]
                let str = NSAttributedString(string: item.text, attributes: attrs)
                let sz = str.size()
                let pill = NSRect(x: rect.midX - (sz.width + 16) * 0.5, y: rect.maxY + 6, width: sz.width + 16, height: sz.height + 6)
                NSColor.black.withAlphaComponent(0.78).setFill()
                NSBezierPath(roundedRect: pill, xRadius: pill.height * 0.5, yRadius: pill.height * 0.5).fill()
                str.draw(at: NSPoint(x: pill.minX + 8, y: pill.minY + 3))
            }
        }
    }
}

private final class GlideAnnotationOverlay {
    static let shared = GlideAnnotationOverlay()
    private var window: NSWindow?
    private var canvas: GlideAnnotationCanvas?
    private var clearTimer: Timer?

    private func ensureWindow() {
        if window != nil { return }
        guard let screen = NSScreen.screens.first else { return }
        let w = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.ignoresMouseEvents = true
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let c = GlideAnnotationCanvas(frame: NSRect(origin: .zero, size: screen.frame.size))
        w.contentView = c
        window = w
        canvas = c
    }

    /// Shows the overlay over the main screen. Main thread only.
    private func present() -> (NSWindow, GlideAnnotationCanvas)? {
        ensureWindow()
        guard let win = window, let c = canvas else { return nil }
        if let screen = NSScreen.screens.first {
            win.setFrame(screen.frame, display: false)
            c.frame = NSRect(origin: .zero, size: screen.frame.size)
        }
        if !win.isVisible { c.illuminate() }
        GlideHUDController.shared.showActivity()
        win.orderFrontRegardless()
        return (win, c)
    }

    private func scheduleClear(_ win: NSWindow, _ c: GlideAnnotationCanvas) {
        clearTimer?.invalidate()
        clearTimer = Timer.scheduledTimer(withTimeInterval: 3.3, repeats: false) { _ in
            c.items.removeAll()
            c.clearHalo()
            c.needsDisplay = true
            win.orderOut(nil)
            c.layer?.sublayers?.filter { $0.name == "edge" }.forEach { $0.removeFromSuperlayer() }
            GlideHUDController.shared.endActivity()
        }
    }

    func add(kind: String, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, text: String) {
        DispatchQueue.main.async {
            guard let shown = self.present() else { return }
            let (win, c) = shown
            if kind == "pointer" {
                let target = CGPoint(x: x * c.bounds.width, y: c.bounds.height - y * c.bounds.height)
                c.moveHalo(to: target, press: false, duration: haloLead())
            } else if kind != "activity" {
                c.items.removeAll { $0.text.isEmpty }
                c.items.append(GlideAnnotation(kind: kind, x: x, y: y, w: w, h: h, text: text, expiresAt: Date().timeIntervalSince1970 + 3.2))
            }
            c.needsDisplay = true
            self.scheduleClear(win, c)
        }
    }

    func halo(x: CGFloat, y: CGFloat, press: Bool, duration: CFTimeInterval) {
        DispatchQueue.main.async {
            guard let shown = self.present() else { return }
            let (win, c) = shown
            let target = CGPoint(x: x * c.bounds.width, y: c.bounds.height - y * c.bounds.height)
            c.moveHalo(to: target, press: press, duration: duration)
            self.scheduleClear(win, c)
        }
    }

    func clear() {
        DispatchQueue.main.async {
            self.clearTimer?.invalidate()
            self.canvas?.layer?.sublayers?.filter { $0.name == "edge" }.forEach { $0.removeFromSuperlayer() }
            GlideHUDController.shared.endActivity()
            self.canvas?.items.removeAll()
            self.canvas?.clearHalo()
            self.canvas?.needsDisplay = true
            self.window?.orderOut(nil)
        }
    }
}

private final class GlideHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// A view that lets clicks fall through to what is behind it.
private final class GlidePassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The space dot and label. One click toggles Live and Ghost; it never
/// starts a window drag.
private final class GlideSpaceView: NSView {
    var onClick: (() -> Void)?
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

/// The round Stop button: a filled circle with a small square. Ink follows
/// the system appearance (dark on light, light on dark).
private final class GlideStopView: NSView {
    var onClick: (() -> Void)?
    override var mouseDownCanMoveWindow: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
        NSColor.windowBackgroundColor.setFill()
        let side: CGFloat = 10
        let square = NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        NSBezierPath(roundedRect: square, xRadius: 2.5, yRadius: 2.5).fill()
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

/// The status capsule shown while Glide works: the Vouy mark floating above
/// a pill with the task in a few words and a round Stop button. It sits near
/// the top centre of the screen and never takes focus.
/// Vouy's own colours and font for the native Glide parts. The app may
/// send its theme's accent and warn colours ("colors" in the models JSON);
/// without them the Vouy defaults are used: the text colour as the accent
/// (Graphite and Paper) and Vouy's warn, darker in light mode so small text
/// stays readable.
enum GlideTheme {
    static var accent: NSColor?
    static var warnColor: NSColor?

    static var dot: NSColor { accent ?? .labelColor }

    static var warn: NSColor {
        if let w = warnColor { return w }
        return NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return dark ? hex(0xfbbf24) : hex(0x92400e)
        }
    }

    static func hex(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    /// "#rrggbb" or nil.
    static func parse(_ any: Any?) -> NSColor? {
        guard var s = any as? String else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return hex(v)
    }

    static func apply(_ info: [String: Any]) {
        let colors = info["colors"] as? [String: Any] ?? [:]
        accent = parse(colors["accent"])
        warnColor = parse(colors["warn"])
    }

    private static var registered = false

    /// Geist Medium when it can be found (installed, or shipped in the
    /// bundle's Resources), else the system font.
    static func font(size: CGFloat) -> NSFont {
        if let f = NSFont(name: "Geist-Medium", size: size) { return f }
        if !registered {
            registered = true
            if let url = Bundle.main.url(forResource: "Geist-Medium", withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
            if let f = NSFont(name: "Geist-Medium", size: size) { return f }
        }
        return NSFont.systemFont(ofSize: size, weight: .medium)
    }
}

private final class GlideCapsule {
    static let shared = GlideCapsule()
    private let width: CGFloat = 320
    private let height: CGFloat = 108
    private let pillWidth: CGFloat = 280
    private let pillHeight: CGFloat = 44
    private var panel: NSPanel?
    private var markView: NSImageView?
    private var dot: NSView?
    private var text: NSTextField?
    private var stop: GlideStopView?
    var onStop: (() -> Void)?

    private func build() {
        if panel != nil { return }
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(x: screen.midX - width / 2, y: screen.maxY - height - 8)
        let p = NSPanel(
            contentRect: NSRect(origin: origin, size: NSSize(width: width, height: height)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .floating
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let root = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        root.wantsLayer = true

        // The pill: material, a hairline edge and a soft shadow.
        let pillFrame = NSRect(x: (width - pillWidth) / 2, y: 6, width: pillWidth, height: pillHeight)
        let effect = NSVisualEffectView(frame: pillFrame)
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = pillHeight / 2
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor.separatorColor.cgColor
        root.addSubview(effect)

        let dotView = GlidePassthroughView(frame: NSRect(x: 16, y: (pillHeight - 8) / 2, width: 8, height: 8))
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 4
        dotView.layer?.backgroundColor = GlideTheme.dot.cgColor
        effect.addSubview(dotView)

        let label = NSTextField(labelWithString: "")
        label.frame = NSRect(x: 32, y: (pillHeight - 18) / 2, width: pillWidth - 32 - 46, height: 18)
        label.font = GlideTheme.font(size: 14)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        effect.addSubview(label)

        let stopView = GlideStopView(frame: NSRect(x: pillWidth - 38, y: (pillHeight - 32) / 2, width: 32, height: 32))
        stopView.setAccessibilityElement(true)
        stopView.setAccessibilityRole(.button)
        stopView.setAccessibilityLabel("Stop")
        stopView.onClick = { [weak self] in self?.onStop?() }
        effect.addSubview(stopView)

        // The mark: Vouy's own app icon, floating clear above the pill.
        let markSize: CGFloat = 44
        let mark = NSImageView(frame: NSRect(x: (width - markSize) / 2, y: 6 + pillHeight + 6, width: markSize, height: markSize))
        mark.image = NSApp.applicationIconImage
        mark.imageScaling = .scaleProportionallyUpOrDown
        mark.wantsLayer = true
        mark.layer?.shadowColor = NSColor.black.cgColor
        mark.layer?.shadowOpacity = 0.25
        mark.layer?.shadowRadius = 6
        mark.layer?.shadowOffset = CGSize(width: 0, height: -2)
        root.addSubview(mark)

        p.contentView = root
        panel = p
        markView = mark
        dot = dotView
        text = label
        stop = stopView
    }

    /// A gentle float while working; still with reduced motion.
    private func animateMark(_ on: Bool) {
        guard let layer = markView?.layer else { return }
        if on && !reduceMotion {
            if layer.animation(forKey: "float") == nil {
                let float = CABasicAnimation(keyPath: "transform.translation.y")
                float.fromValue = -1.5
                float.toValue = 1.5
                float.duration = 1.2
                float.autoreverses = true
                float.repeatCount = .infinity
                float.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.add(float, forKey: "float")
            }
        } else {
            layer.removeAnimation(forKey: "float")
        }
    }

    /// Call on the main thread.
    func update(visible: Bool, label: String, ghost: Bool, waiting: Bool) {
        guard visible else {
            animateMark(false)
            panel?.orderOut(nil)
            return
        }
        build()
        text?.stringValue = label
        text?.textColor = waiting ? GlideTheme.warn : NSColor.labelColor
        if let layer = dot?.layer {
            if ghost {
                layer.backgroundColor = NSColor.clear.cgColor
                layer.borderWidth = 1
                layer.borderColor = NSColor.secondaryLabelColor.cgColor
            } else {
                layer.backgroundColor = GlideTheme.dot.cgColor
                layer.borderWidth = 0
            }
        }
        animateMark(!waiting)
        panel?.orderFrontRegardless()
    }
}

/// The compact Glide pill: space dot and label (click toggles Live and
/// Ghost), status or input in the middle, then Continue (when a step needs
/// confirmation), voice, more and stop.
private final class GlideHUDController: NSObject, NSTextFieldDelegate {
    static let shared = GlideHUDController()
    private let height: CGFloat = 40
    private let expandedWidth: CGFloat = 460
    private let compactWidth: CGFloat = 190
    private let lock = NSLock()
    private var events: [String] = []
    private var panel: GlideHUDPanel?
    private var spaceView: GlideSpaceView?
    private var dot: NSView?
    private var spaceLabel: NSTextField?
    private var separator: NSView?
    private var inputField: NSTextField?
    private var confirmBtn: NSButton?
    private var mic: NSButton?
    private var menuButton: NSButton?
    private var stopBtn: NSButton?
    private var compact = false
    private var running = false
    private var activityOn = false
    private var labels = [String:String]()
    private var models = [String]()
    private var selectedModel = ""
    private var dictating = false
    private var lastFlags: Int32 = -1
    private var globalEscMonitor: Any?
    private var lastEscTime: TimeInterval = 0
    private var lastTranscript: String = ""
    private var isOpen: Bool = false

    private func label(_ key: String) -> String { labels[key] ?? key }

    @objc private func toggleDictation() {
        dictating.toggle()
        inputField?.isEditable = !dictating
        if dictating { panel?.makeFirstResponder(nil) }
        if !dictating { inputField?.stringValue = "" }
        pushEvent(["type": "dictation", "enabled": dictating])
    }

    @objc private func copyText() {
        let text = inputField?.stringValue ?? ""
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func chooseModel(_ sender: NSMenuItem) {
        selectedModel = sender.title
        pushEvent(["type": "model", "model": selectedModel])
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func item(_ name: String, _ symbol: String, _ action: Selector?) -> NSMenuItem {
            let entry = NSMenuItem(title: label(name), action: action, keyEquivalent: "")
            entry.target = self
            entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(entry)
            return entry
        }
        let model = item("Model", "cpu", nil)
        let choices = NSMenu()
        for name in models {
            let option = NSMenuItem(title: name, action: #selector(chooseModel(_:)), keyEquivalent: "")
            option.target = self
            option.state = name == selectedModel ? .on : .off
            choices.addItem(option)
        }
        model.submenu = choices
        menu.addItem(.separator())
        item("Screen", "display", #selector(onToggleScreen)).state = (lastFlags >= 0 && lastFlags & 8 != 0) ? .on : .off
        item("Dictation", "text.cursor", #selector(toggleDictation)).state = dictating ? .on : .off
        item("Copy", "doc.on.doc", #selector(copyText)).isEnabled = !(inputField?.stringValue.isEmpty ?? true)
        menu.addItem(.separator())
        _ = item(compact ? "Expand" : "Collapse", compact ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left", #selector(toggleSize))
        return menu
    }

    @objc private func showMenu() {
        guard let button = menuButton else { return }
        makeMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 6), in: button)
    }

    /// The dot pulses while Glide works or acts on screen.
    private func refreshDot() {
        guard let layer = dot?.layer else { return }
        let flags = max(lastFlags, 0)
        let ghost = flags & 32 != 0
        let busy = flags & 2 != 0 || activityOn
        layer.backgroundColor = (ghost ? NSColor.secondaryLabelColor : GlideTheme.dot).cgColor
        if busy && !reduceMotion {
            if layer.animation(forKey: "pulse") == nil {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 1.0
                pulse.toValue = 0.3
                pulse.duration = 0.7
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.add(pulse, forKey: "pulse")
            }
        } else {
            layer.removeAnimation(forKey: "pulse")
        }
    }

    func showActivity() {
        activityOn = true
        refreshDot()
    }

    func endActivity() {
        activityOn = false
        refreshDot()
    }

    /// Places the controls for the current width, right to left.
    private func layoutControls(width: CGFloat) {
        let y = (height - 28) / 2
        stopBtn?.frame = NSRect(x: width - 34, y: y, width: 28, height: 28)
        menuButton?.frame = NSRect(x: width - 64, y: y, width: 28, height: 28)
        mic?.frame = NSRect(x: width - 94, y: y, width: 28, height: 28)
        mic?.isHidden = compact
        var right = compact ? width - 66 : width - 98
        if let confirm = confirmBtn, !confirm.isHidden {
            let w = max(64, confirm.intrinsicContentSize.width + 12)
            confirm.frame = NSRect(x: right - w, y: (height - 22) / 2, width: w, height: 22)
            right -= w + 6
        }
        spaceView?.frame = NSRect(x: 6, y: 6, width: min(120, right - 6), height: 28)
        separator?.frame = NSRect(x: 128, y: 12, width: 1, height: 16)
        separator?.isHidden = compact
        inputField?.frame = NSRect(x: 138, y: 11, width: max(0, right - 142), height: 18)
        inputField?.isHidden = compact
    }

    @objc private func toggleSize() {
        guard let panel else { return }
        compact.toggle()
        let width = compact ? compactWidth : expandedWidth
        var frame = panel.frame
        frame.origin.x = frame.midX - width / 2
        frame.size.width = width
        if let visible = panel.screen?.visibleFrame {
            frame.origin.x = max(visible.minX, min(frame.minX, visible.maxX - width))
        }
        panel.setFrame(frame, display: true, animate: !reduceMotion)
        layoutControls(width: width)
    }

    private func pushEvent(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let s = String(data: data, encoding: .utf8) else { return }
        lock.lock()
        events.append(s)
        lock.unlock()
    }

    func popEvent() -> String? {
        lock.lock()
        defer { lock.unlock() }
        if events.isEmpty { return nil }
        return events.removeFirst()
    }

    func openState() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isOpen
    }

    private func buildPanel() {
        if panel != nil { return }
        let width = expandedWidth
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(x: screenFrame.midX - width * 0.5, y: screenFrame.minY + 34)

        let p = GlideHUDPanel(
            contentRect: NSRect(origin: origin, size: NSSize(width: width, height: height)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isMovableByWindowBackground = true

        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        container.wantsLayer = true
        container.layer?.cornerRadius = height * 0.5
        container.layer?.masksToBounds = true

        let content = NSView(frame: container.bounds)
        content.autoresizingMask = [.width, .height]
        content.wantsLayer = true
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: container.bounds)
            glass.style = .clear
            glass.cornerRadius = height / 2
            glass.autoresizingMask = [.width, .height]
            glass.contentView = content
            container.addSubview(glass)
        } else {
            let effect = NSVisualEffectView(frame: container.bounds)
            effect.material = .hudWindow
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.autoresizingMask = [.width, .height]
            effect.addSubview(content)
            container.addSubview(effect)
        }

        let space = GlideSpaceView(frame: NSRect(x: 6, y: 6, width: 120, height: 28))
        space.setAccessibilityElement(true)
        space.setAccessibilityRole(.button)
        space.setAccessibilityLabel(label("Local · Live"))
        space.onClick = { [weak self] in self?.onToggleSpace() }
        let dotView = GlidePassthroughView(frame: NSRect(x: 9, y: 10, width: 8, height: 8))
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 4
        dotView.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        space.addSubview(dotView)
        let spaceText = NSTextField(labelWithString: label("Local · Live"))
        spaceText.frame = NSRect(x: 23, y: 6, width: 94, height: 16)
        spaceText.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        spaceText.textColor = .secondaryLabelColor
        spaceText.lineBreakMode = .byTruncatingTail
        space.addSubview(spaceText)
        content.addSubview(space)

        let line = GlidePassthroughView(frame: NSRect(x: 128, y: 12, width: 1, height: 16))
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor.separatorColor.cgColor
        content.addSubview(line)

        let field = NSTextField(frame: NSRect(x: 138, y: 11, width: width - 240, height: 18))
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        field.placeholderString = "Glide"
        field.lineBreakMode = .byTruncatingTail
        field.delegate = self
        field.target = self
        field.action = #selector(onSubmitText)
        content.addSubview(field)

        let confirm = NSButton(title: label("Continue"), target: self, action: #selector(onConfirm))
        confirm.bezelStyle = .inline
        confirm.controlSize = .small
        confirm.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        confirm.isHidden = true
        content.addSubview(confirm)

        func control(_ symbol: String, _ title: String, _ action: Selector) -> NSButton {
            let button = NSButton(frame: NSRect(x: 0, y: 6, width: 28, height: 28))
            button.title = ""
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            button.symbolConfiguration = .init(pointSize: 13, weight: .medium)
            button.target = self
            button.action = action
            button.toolTip = title
            content.addSubview(button)
            return button
        }
        mic = control("waveform", "Voice", #selector(onToggleVoice))
        menuButton = control("ellipsis", "More", #selector(showMenu))
        stopBtn = control("xmark", "Close", #selector(onCloseOrStop))

        GlideCapsule.shared.onStop = { [weak self] in self?.pushEvent(["type": "stop"]) }
        p.contentView = container
        panel = p
        spaceView = space
        dot = dotView
        spaceLabel = spaceText
        separator = line
        inputField = field
        confirmBtn = confirm
        layoutControls(width: width)
    }

    func show(modelsJson: String, selected: String) {
        lock.lock()
        isOpen = true
        lock.unlock()
        DispatchQueue.main.async {
            self.buildPanel()
            self.updateModels(modelsJson: modelsJson, selected: selected)
            self.panel?.orderFrontRegardless()
            self.lastFlags = -1
            if self.globalEscMonitor == nil {
                self.globalEscMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { ev in
                    guard ev.keyCode == 53 else { return }
                    // Escape keys the engine posts carry its tag ("VOUY"); only
                    // the user's own double Esc stops a run.
                    if let cg = ev.cgEvent, cg.getIntegerValueField(.eventSourceUserData) == 0x564F5559 { return }
                    let now = Date().timeIntervalSince1970
                    if now - self.lastEscTime < 0.48 {
                        self.lastEscTime = 0
                        GlideAnnotationOverlay.shared.clear()
                        self.pushEvent(["type": "stop"])
                    } else {
                        self.lastEscTime = now
                    }
                }
            }
        }
    }

    func hide() {
        lock.lock()
        isOpen = false
        lock.unlock()
        DispatchQueue.main.async {
            self.endActivity()
            GlideCapsule.shared.update(visible: false, label: "", ghost: false, waiting: false)
            self.panel?.orderOut(nil)
            GlideAnnotationOverlay.shared.clear()
            if let m = self.globalEscMonitor {
                NSEvent.removeMonitor(m)
                self.globalEscMonitor = nil
            }
        }
    }

    func updateModels(modelsJson: String, selected: String) {
        guard let data = modelsJson.data(using: .utf8),
              let info = try? JSONSerialization.jsonObject(with: data) as? [String:Any] else { return }
        models = info["models"] as? [String] ?? []
        labels = info["labels"] as? [String:String] ?? [:]
        GlideTheme.apply(info)
        selectedModel = selected
        dictating = false
        inputField?.isEditable = true
        menuButton?.toolTip = label("More")
        confirmBtn?.title = label("Continue")
    }

    func setState(status: String, transcript: String, flags: Int32, level: Float) {
        DispatchQueue.main.async {
            let listening = (flags & 1) != 0
            let busy = (flags & 2) != 0
            let speaking = (flags & 4) != 0
            let ghost = (flags & 32) != 0
            let confirming = (flags & 64) != 0

            self.running = busy || speaking
            if self.lastFlags != flags {
                self.mic?.image = NSImage(systemSymbolName: listening ? "waveform" : "mic.slash", accessibilityDescription: self.label(listening ? "Pause" : "Resume"))
            }

            if self.dictating && !transcript.isEmpty {
                self.inputField?.stringValue = transcript
            } else if self.inputField?.currentEditor() == nil {
                if !transcript.isEmpty && transcript != self.lastTranscript {
                    self.inputField?.stringValue = transcript
                } else if transcript.isEmpty && !self.lastTranscript.isEmpty && self.inputField?.stringValue == self.lastTranscript {
                    self.inputField?.stringValue = ""
                }
                if !status.isEmpty && self.inputField?.placeholderString != status {
                    self.inputField?.placeholderString = status
                }
            }
            self.inputField?.toolTip = status.isEmpty ? nil : status
            self.lastTranscript = transcript
            // The capsule shows the task (the status up to its first " · ").
            let head = status.components(separatedBy: " · ").first?.trimmingCharacters(in: .whitespaces) ?? ""
            let task = confirming ? self.label("Waiting for you") : (head.isEmpty ? self.label("Working") : head)
            GlideCapsule.shared.update(visible: busy || confirming, label: task, ghost: ghost, waiting: confirming)
            guard self.lastFlags != flags else { return }
            let confirmChanged = self.lastFlags < 0 || ((self.lastFlags & 64) != 0) != confirming
            self.lastFlags = flags
            let space = self.label(ghost ? "Local · Ghost" : "Local · Live")
            self.spaceLabel?.stringValue = space
            self.spaceView?.setAccessibilityLabel(space)
            self.refreshDot()
            self.mic?.toolTip = self.label(listening ? "Pause" : "Resume")
            self.mic?.contentTintColor = listening ? .labelColor : .secondaryLabelColor
            self.stopBtn?.toolTip = self.label(self.running ? "Stop" : "Close")
            self.stopBtn?.image = NSImage(
                systemSymbolName: self.running ? "stop.fill" : "xmark",
                accessibilityDescription: self.label(self.running ? "Stop" : "Close")
            )
            self.stopBtn?.contentTintColor = self.running ? NSColor.labelColor : NSColor.secondaryLabelColor
            if confirmChanged {
                self.confirmBtn?.isHidden = !confirming
                self.layoutControls(width: self.compact ? self.compactWidth : self.expandedWidth)
            }
        }
    }

    @objc private func onToggleVoice() {
        pushEvent(["type": "toggle_voice"])
    }

    @objc private func onToggleScreen() {
        pushEvent(["type": "toggle_screen"])
    }

    @objc private func onToggleSpace() {
        pushEvent(["type": "toggle_space"])
    }

    @objc private func onConfirm() {
        pushEvent(["type": "confirm"])
    }

    @objc private func onCloseOrStop() {
        if running || (lastFlags >= 0 && lastFlags & 64 != 0) {
            pushEvent(["type": "stop"])
        } else {
            hide()
            pushEvent(["type": "close"])
        }
    }

    /// Typed text is sent even while Glide works: it steers the running task.
    @objc private func onSubmitText() {
        guard let field = inputField else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return }
        if dictating { copyText(); return }
        field.stringValue = ""
        pushEvent(["type": "submit", "text": text])
    }
}

private func keyCodeForName(_ name: String) -> CGKeyCode? {
    switch name.lowercased() {
    case "a": return 0
    case "s": return 1
    case "d": return 2
    case "f": return 3
    case "h": return 4
    case "g": return 5
    case "z": return 6
    case "x": return 7
    case "c": return 8
    case "v": return 9
    case "b": return 11
    case "q": return 12
    case "w": return 13
    case "e": return 14
    case "r": return 15
    case "y": return 16
    case "t": return 17
    case "1": return 18
    case "2": return 19
    case "3": return 20
    case "4": return 21
    case "6": return 22
    case "5": return 23
    case "9": return 25
    case "7": return 26
    case "8": return 28
    case "0": return 29
    case "o": return 31
    case "u": return 32
    case "i": return 34
    case "p": return 35
    case "return", "enter": return 36
    case "l": return 37
    case "j": return 38
    case "k": return 40
    case "n": return 45
    case "m": return 46
    case "tab": return 48
    case "space": return 49
    case "delete", "backspace": return 51
    case "escape", "esc": return 53
    case "left": return 123
    case "right": return 124
    case "down": return 125
    case "up": return 126
    default: return nil
    }
}

private func execDesktopAction(_ dict: [String: Any]) -> Bool {
    guard let op = dict["op"] as? String else { return false }
    let src = CGEventSource(stateID: .hidSystemState)

    switch op {
    case "open_app":
        guard let appName = dict["app"] as? String, !appName.isEmpty else { return false }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-a", appName]
        do { try proc.run(); return true } catch { return false }

    case "open_url":
        guard let urlStr = dict["url"] as? String, let url = URL(string: urlStr) else { return false }
        return NSWorkspace.shared.open(url)

    case "halo":
        guard let x = num(dict["x"]), let y = num(dict["y"]) else { return false }
        showHalo(x, y, press: (dict["press"] as? Bool) ?? false)
        return true

    case "move":
        let x = num(dict["x"]) ?? 0.5
        let y = num(dict["y"]) ?? 0.5
        showHalo(x, y, press: false)
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: screenPoint(x, y), mouseButton: .left)?.post(tap: .cghidEventTap)
        return true

    case "click", "double_click", "right_click", "middle_click":
        let x = num(dict["x"]) ?? 0.5
        let y = num(dict["y"]) ?? 0.5
        let pt = screenPoint(x, y)
        showHalo(x, y, press: true)
        let isRight = op == "right_click"
        let middle = op == "middle_click"
        let downType: CGEventType = middle ? .otherMouseDown : isRight ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = middle ? .otherMouseUp : isRight ? .rightMouseUp : .leftMouseUp
        let btn: CGMouseButton = middle ? .center : isRight ? .right : .left
        let clicks = op == "double_click" ? 2 : 1
        for c in 1...clicks {
            if let down = CGEvent(mouseEventSource: src, mouseType: downType, mouseCursorPosition: pt, mouseButton: btn) {
                down.setIntegerValueField(.mouseEventClickState, value: Int64(c))
                down.post(tap: .cghidEventTap)
            }
            if let up = CGEvent(mouseEventSource: src, mouseType: upType, mouseCursorPosition: pt, mouseButton: btn) {
                up.setIntegerValueField(.mouseEventClickState, value: Int64(c))
                up.post(tap: .cghidEventTap)
            }
        }
        return true

    case "drag":
        guard let x = num(dict["x1"] ?? dict["x"]), let y = num(dict["y1"] ?? dict["y"]),
              let tx = num(dict["x2"] ?? dict["to_x"]), let ty = num(dict["y2"] ?? dict["to_y"]) else { return false }
        let p1 = screenPoint(x, y)
        let p2 = screenPoint(tx, ty)
        let f1 = overlayFraction(x, y)
        let f2 = overlayFraction(tx, ty)
        showHalo(x, y, press: true)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p1, mouseButton: .left)?.post(tap: .cghidEventTap)
        let steps = 10
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let pt = CGPoint(x: p1.x + (p2.x - p1.x) * t, y: p1.y + (p2.y - p1.y) * t)
            CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cghidEventTap)
            GlideAnnotationOverlay.shared.halo(x: f1.0 + (f2.0 - f1.0) * t, y: f1.1 + (f2.1 - f1.1) * t, press: false, duration: 0)
            usleep(8000)
        }
        CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p2, mouseButton: .left)?.post(tap: .cghidEventTap)
        return true

    case "scroll":
        let dy = wheelDelta(dict["dy"], -240)
        let dx = wheelDelta(dict["dx"], 0)
        CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)?.post(tap: .cghidEventTap)
        return true

    case "type":
        guard let text = dict["text"] as? String, !text.isEmpty else { return false }
        for scalar in text.unicodeScalars {
            let units = Array(String(scalar).utf16)
            if let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true) {
                down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                down.post(tap: .cghidEventTap)
            }
            if let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false) {
                up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                up.post(tap: .cghidEventTap)
            }
        }
        return true

    case "key":
        guard let combo = dict["combo"] as? String, !combo.isEmpty else { return false }
        let parts = combo.lowercased().split(separator: "+").map(String.init)
        var flags: CGEventFlags = []
        var keyName = ""
        for p in parts {
            switch p {
            case "cmd", "command", "meta": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "alt", "opt", "option": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: keyName = p
            }
        }
        guard let code = keyCodeForName(keyName) else { return false }
        if let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true) {
            down.flags = flags
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false) {
            up.flags = flags
            up.post(tap: .cghidEventTap)
        }
        return true

    case "annotate":
        let kind = (dict["kind"] as? String) ?? "box"
        let (x, y) = overlayFraction(num(dict["x"]) ?? 0.5, num(dict["y"]) ?? 0.5)
        let w = overlayExtent(num(dict["w"]) ?? 0.14, horizontal: true)
        let h = overlayExtent(num(dict["h"]) ?? 0.08, horizontal: false)
        let text = (dict["text"] as? String) ?? ""
        GlideAnnotationOverlay.shared.add(kind: kind, x: x, y: y, w: w, h: h, text: text)
        return true

    default:
        return false
    }
}

private func collectAXElements(_ root: AXUIElement, screenBounds: CGRect, depth: Int, out: inout [[String: Any]]) {
    if depth > 4 || out.count >= 24 { return }
    var roleRef: CFTypeRef?
    AXUIElementCopyAttributeValue(root, kAXRoleAttribute as CFString, &roleRef)
    let role = (roleRef as? String) ?? ""

    if ["AXButton", "AXTextField", "AXTextArea", "AXLink", "AXCheckBox", "AXPopUpButton", "AXTabGroup"].contains(role) {
        var titleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(root, kAXTitleAttribute as CFString, &titleRef)
        var descRef: CFTypeRef?
        AXUIElementCopyAttributeValue(root, kAXDescriptionAttribute as CFString, &descRef)
        let label = ((titleRef as? String)?.isEmpty == false ? (titleRef as? String) : (descRef as? String)) ?? ""

        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        AXUIElementCopyAttributeValue(root, kAXPositionAttribute as CFString, &posRef)
        AXUIElementCopyAttributeValue(root, kAXSizeAttribute as CFString, &sizeRef)
        if !label.isEmpty, let pVal = posRef, let sVal = sizeRef,
           CFGetTypeID(pVal) == AXValueGetTypeID(), CFGetTypeID(sVal) == AXValueGetTypeID() {
            var pt = CGPoint.zero
            var sz = CGSize.zero
            AXValueGetValue(pVal as! AXValue, .cgPoint, &pt)
            AXValueGetValue(sVal as! AXValue, .cgSize, &sz)
            if sz.width > 4 && sz.height > 4 && screenBounds.width > 0 && screenBounds.height > 0 {
                let cx = Double((pt.x + sz.width * 0.5 - screenBounds.origin.x) / screenBounds.width)
                let cy = Double((pt.y + sz.height * 0.5 - screenBounds.origin.y) / screenBounds.height)
                if cx >= 0 && cx <= 1 && cy >= 0 && cy <= 1 {
                    out.append([
                        "role": role.replacingOccurrences(of: "AX", with: ""),
                        "label": String(label.prefix(48)),
                        "x": (cx * 1000).rounded() / 1000,
                        "y": (cy * 1000).rounded() / 1000,
                    ])
                }
            }
        }
    }

    var childrenRef: CFTypeRef?
    if AXUIElementCopyAttributeValue(root, kAXChildrenAttribute as CFString, &childrenRef) == .success,
       let children = childrenRef as? [AXUIElement] {
        for child in children.prefix(18) {
            if out.count >= 24 { break }
            collectAXElements(child, screenBounds: screenBounds, depth: depth + 1, out: &out)
        }
    }
}

@_cdecl("vouy_glide_hud_show")
public func vouyGlideHudShow(_ modelsJson: UnsafePointer<CChar>?, _ selected: UnsafePointer<CChar>?) {
    let m = modelsJson.map { String(cString: $0) } ?? "[]"
    let s = selected.map { String(cString: $0) } ?? ""
    GlideHUDController.shared.show(modelsJson: m, selected: s)
}

@_cdecl("vouy_glide_hud_hide")
public func vouyGlideHudHide() {
    GlideHUDController.shared.hide()
}

@_cdecl("vouy_glide_hud_is_open")
public func vouyGlideHudIsOpen() -> Int32 {
    return GlideHUDController.shared.openState() ? 1 : 0
}

@_cdecl("vouy_glide_hud_set_state")
public func vouyGlideHudSetState(_ status: UnsafePointer<CChar>?, _ transcript: UnsafePointer<CChar>?, _ flags: Int32, _ level: Float) {
    let st = status.map { String(cString: $0) } ?? ""
    let tr = transcript.map { String(cString: $0) } ?? ""
    GlideHUDController.shared.setState(status: st, transcript: tr, flags: flags, level: level)
}

@_cdecl("vouy_glide_hud_poll_event")
public func vouyGlideHudPollEvent(_ buf: UnsafeMutablePointer<CChar>?, _ cap: Int) -> Int {
    guard let ev = GlideHUDController.shared.popEvent(), let buf = buf, cap > 1 else { return 0 }
    let utf8 = Array(ev.utf8)
    let n = min(utf8.count, cap - 1)
    if n > 0 {
        _ = utf8.withUnsafeBytes { ptr in memcpy(buf, ptr.baseAddress!, n) }
    }
    buf[n] = 0
    return n
}

@_cdecl("vouy_glide_exec_action")
public func vouyGlideExecAction(_ jsonPtr: UnsafePointer<CChar>?) -> Int32 {
    guard let jsonPtr = jsonPtr,
          let data = String(cString: jsonPtr).data(using: .utf8),
          let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return 0 }
    let op = dict["op"] as? String
    if op == "activity" {
        GlideAnnotationOverlay.shared.add(kind: "activity", x: 0, y: 0, w: 0, h: 0, text: "")
        return 1
    }
    guard execDesktopAction(dict) else { return 0 }
    if op != "halo" && GlideHUDController.shared.openState() {
        GlideAnnotationOverlay.shared.add(kind: "activity", x: 0, y: 0, w: 0, h: 0, text: "")
    }
    return 1
}

@_cdecl("vouy_glide_clear_annotations")
public func vouyGlideClearAnnotations() {
    GlideAnnotationOverlay.shared.clear()
}

@_cdecl("vouy_glide_screen_context")
public func vouyGlideScreenContext(_ buf: UnsafeMutablePointer<CChar>?, _ cap: Int) -> Int {
    let bounds = CGDisplayBounds(CGMainDisplayID())
    let app = NSWorkspace.shared.frontmostApplication
    let appName = app?.localizedName ?? "Desktop"
    var elements: [[String: Any]] = []
    if AXIsProcessTrusted(), let pid = app?.processIdentifier {
        let axApp = AXUIElementCreateApplication(pid)
        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winRef) == .success, let win = winRef {
            collectAXElements(win as! AXUIElement, screenBounds: bounds, depth: 0, out: &elements)
        }
    }
    let payload: [String: Any] = [
        "app": appName,
        "ax_trusted": AXIsProcessTrusted(),
        "screen_w": Int(bounds.width),
        "screen_h": Int(bounds.height),
        "elements": elements,
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: payload),
          let s = String(data: data, encoding: .utf8),
          let buf = buf, cap > 1 else { return 0 }
    let utf8 = Array(s.utf8)
    let n = min(utf8.count, cap - 1)
    if n > 0 {
        _ = utf8.withUnsafeBytes { ptr in memcpy(buf, ptr.baseAddress!, n) }
    }
    buf[n] = 0
    return n
}
