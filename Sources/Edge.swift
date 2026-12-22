// SPDX-License-Identifier: Apache-2.0
// Modified for To me, my skydive, a native adaptation of Parachute v0.3.0. See NOTICE.
// Two mirrored, occlusion-free sweeps. No screen capture and no focus changes.
import AppKit
import QuartzCore

enum EdgePulse { case acquire, release }

enum EdgeArt {
    static func duration(_ pulse: EdgePulse) -> Double { pulse == .acquire ? 1.08 : 0.72 }

    static func path(_ size: CGSize, right: Bool, closing: Bool) -> CGPath {
        let x: CGFloat = right ? size.width - 1.85 : 1.85
        let radius: CGFloat = min(25, size.height * 0.035)
        let p = CGMutablePath()
        let top = closing ? 1.85 : size.height - 1.85
        let bottom = size.height - top
        let middle = size.width / 2
        p.move(to: CGPoint(x: middle, y: top))
        p.addArc(tangent1End: CGPoint(x: x, y: top), tangent2End: CGPoint(x: x, y: bottom), radius: radius)
        p.addArc(tangent1End: CGPoint(x: x, y: bottom), tangent2End: CGPoint(x: middle, y: bottom), radius: radius)
        p.addLine(to: CGPoint(x: middle, y: bottom))
        return p
    }
    private static func clamp(_ t: Double) -> Double { max(0, min(1, t)) }
    private static func curve(_ t: Double) -> Double {
        let k = clamp(t)
        return k * k * (3 - 2 * k)
    }
    private static func travel(_ t: Double) -> Double {
        let x = clamp(t)
        return 0.52 * x + 0.48 * curve(x)
    }
    struct Trace {
        let rgb: (CGFloat, CGFloat, CGFloat)
        let thickness: CGFloat, opacity: Double, blur: CGFloat, lag: Double
    }
    static let traces: [Trace] = [
        .init(rgb: (0.24, 0.31, 1), thickness: 17, opacity: 0.23, blur: 38, lag: 0.46),
        .init(rgb: (0.24, 0.48, 1), thickness: 8, opacity: 0.39, blur: 17, lag: 0.38),
        .init(rgb: (0.48, 0.45, 1), thickness: 2.3, opacity: 0.86, blur: 5.4, lag: 0.39),
        .init(rgb: (0.16, 0.79, 1), thickness: 3.6, opacity: 0.85, blur: 9.5, lag: 0.265),
        .init(rgb: (0.30, 0.94, 1), thickness: 2.2, opacity: 0.98, blur: 3.6, lag: 0.166),
        .init(rgb: (0.92, 0.99, 1), thickness: 1.7, opacity: 1, blur: 0, lag: 0.081),
    ]
    struct Frame { var head: Double, tail: Double, opacity: Double }
    static func progress(_ k: Double, _ lag: Double, still: Bool) -> Frame {
        if still {
            return Frame(head: 1, tail: 0, opacity: 0.42 * curve(k / 0.19) * (1 - curve((k - 0.20) / 0.78)))
        }
        // First glint lands with the 125 ms second note. The two heads meet before the tail fades.
        let head = travel(k / 0.74)
        let tail = travel((k - lag * 0.61) / (0.74 + lag * 0.06))
        let light = curve(k / 0.105) * (1 - curve((k - 0.655) / 0.345))
        return Frame(head: head, tail: min(tail, head), opacity: light)
    }

    // Both the live Core Animation paths and the still-frame test use the same timeline.
    @MainActor static func install(on root: CALayer, pulse: EdgePulse, reduceMotion: Bool, sample: Double? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let extent = root.bounds.size
        let duration = duration(pulse)
        func animate(_ layer: CALayer, _ key: String, _ values: [Double]) {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values.map { NSNumber(value: $0) }
            animation.duration = duration
            animation.calculationMode = .linear
            layer.add(animation, forKey: key)
        }
        for right in [false, true] {
            let line = path(extent, right: right, closing: pulse == .release)
            for trace in traces {
                let shape = CAShapeLayer()
                shape.frame = root.bounds
                shape.contentsScale = root.contentsScale
                shape.path = line
                let (r, g, b) = trace.rgb
                let color = CGColor(red: r, green: g, blue: b, alpha: 1)
                shape.fillColor = nil
                shape.strokeColor = color
                shape.lineWidth = trace.thickness * (pulse == .release ? 0.82 : 1)
                shape.lineCap = .round
                shape.lineJoin = .round
                if trace.blur > 0 {
                    shape.shadowRadius = trace.blur
                    shape.shadowOffset = .zero
                    shape.shadowColor = color
                    shape.shadowOpacity = 1
                    // Diffuse glows only, with a fine sharp line above.
                    if trace.thickness > 4 { shape.strokeColor = color.copy(alpha: 0.24) }
                }
                shape.opacity = 0
                root.addSublayer(shape)
                if let sample {
                    let f = progress(sample, trace.lag, still: reduceMotion)
                    shape.strokeStart = f.tail
                    shape.strokeEnd = f.head
                    shape.opacity = Float(f.opacity * trace.opacity)
                } else {
                    let states = (0...72).map { progress(Double($0) / 72.0, trace.lag, still: reduceMotion) }
                    animate(shape, "strokeStart", states.map(\.tail))
                    animate(shape, "strokeEnd", states.map(\.head))
                    animate(shape, "opacity", states.map { $0.opacity * trace.opacity })
                }
            }
        }
        // Cool ambient rim, hand-tapered so it reads on both a dark desktop and a white window.
        let full = CGPath(
            roundedRect: root.bounds.insetBy(dx: 1.3, dy: 1.3), cornerWidth: 23, cornerHeight: 23, transform: nil)
        for (width, alpha) in [(2.0, 0.50), (6.0, 0.17), (13.0, 0.08), (25.0, 0.037)] {
            let rim = CAShapeLayer()
            rim.frame = root.bounds
            rim.path = full
            rim.strokeColor = CGColor(red: 0.31, green: 0.65, blue: 1, alpha: 1)
            rim.fillColor = nil
            rim.lineWidth = width
            rim.opacity = 0
            root.insertSublayer(rim, at: 0)
            func value(_ t: Double) -> Double {
                curve(t / 0.19) * (1 - curve((t - 0.19) / 0.80)) * alpha * (reduceMotion ? 0.55 : 1)
            }
            if let sample {
                rim.opacity = Float(value(sample))
            } else {
                animate(rim, "opacity", (0...72).map { value(Double($0) / 72.0) })
            }
        }
    }
}

private final class GlassPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var acceptsFirstResponder: Bool { false }
}

@MainActor final class EdgeOverlay {
    private var panel: GlassPanel?
    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
    func play(_ pulse: EdgePulse) {
        hide()
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let window = GlassPanel(
            contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        window.isFloatingPanel = true
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        window.animationBehavior = .none
        window.setFrame(screen.frame, display: false)
        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        let root = CALayer()
        root.frame = view.bounds
        root.contentsScale = screen.backingScaleFactor
        root.masksToBounds = true
        view.layer = root
        view.wantsLayer = true
        window.contentView = view
        panel = window
        window.orderFrontRegardless()
        EdgeArt.install(
            on: root, pulse: pulse, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        DispatchQueue.main.asyncAfter(deadline: .now() + EdgeArt.duration(pulse) + 0.03) {
            [weak self, weak window] in
            if self?.panel === window { self?.hide() }
        }
    }
}
