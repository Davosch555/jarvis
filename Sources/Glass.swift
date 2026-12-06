import AppKit
import SwiftUI

/// The accent colour: a techy mint green, used for everything that is "live" or working.
enum Mint {
    static let glow = Color(red: 0.24, green: 0.96, blue: 0.72)
    static let deep = Color(red: 0.00, green: 0.74, blue: 0.56)
    static let ice = Color(red: 0.74, green: 1.00, blue: 0.92)
    static let aqua = Color(red: 0.16, green: 0.84, blue: 0.82)
}

/// Tunables of the glass look, shared by every window of the app.
enum GlassStyle {
    static var material: NSVisualEffectView.Material = .hudWindow
    /// Neutral darkening that keeps text readable on bright backgrounds.
    static var shade: Double = 0.36
    /// White veil that gives the glass its frosted body.
    static var frost: Double = 0.11
    /// Colour of that veil: white with a breath of cool mint.
    static var veil = Color(red: 0.90, green: 0.98, blue: 0.96)
}

// MARK: - AppKit side

final class GlassPanel: NSPanel {
    var allowsKey = true
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
}

/// Hosting view that reacts to the very first click, even while its window is not the key window.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

enum GlassWindow {
    /// A borderless floating panel: system blur underneath, SwiftUI content on top, rounded by a mask.
    static func make<V: View>(
        size: NSSize, radius: CGFloat, allowsKey: Bool, resizable: Bool, movable: Bool, root: V
    ) -> GlassPanel {
        var mask: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]
        if resizable { mask.insert(.resizable) }
        let panel = GlassPanel(
            contentRect: NSRect(origin: .zero, size: size), styleMask: mask, backing: .buffered, defer: false)
        panel.allowsKey = allowsKey
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // No system shadow: it draws a hard dark line around the glass.
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = movable
        panel.isMovableByWindowBackground = movable
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .vibrantDark)

        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        effect.material = GlassStyle.material
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = maskImage(radius: radius)

        let host = FirstMouseHostingView(rootView: root)
        host.sizingOptions = []
        host.frame = effect.bounds
        host.autoresizingMask = [.width, .height]
        effect.addSubview(host)
        panel.contentView = effect
        return panel
    }

    private static func maskImage(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

enum Clipboard {
    /// Change count of the last write this app made itself (so the text watcher can ignore it).
    static var ownChangeCount = -1

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        markOwn()
    }

    static func markOwn() { ownChangeCount = NSPasteboard.general.changeCount }
}

// MARK: - SwiftUI side

/// The glass body drawn over the system blur: a light, slightly milky pane. Light falls in from
/// the top-left, pools along the inside of the rim (which makes the pane look thick and wet)
/// and leaves as a faint mint-tinted glow at the bottom-right.
struct GlassSurface: View {
    var radius: CGFloat
    var live = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        ZStack {
            Color.black.opacity(GlassStyle.shade)
            GlassStyle.veil.opacity(GlassStyle.frost)

            // A cool tint, so the pane reads as glass and not as grey: icy at the top-left, mint at the bottom-right.
            LinearGradient(
                colors: [Color(red: 0.72, green: 0.92, blue: 1.0).opacity(0.10), Mint.glow.opacity(0.08)],
                startPoint: .topLeading, endPoint: .bottomTrailing)

            // Body: bright at the top, clear in the middle, lifted again at the bottom edge.
            LinearGradient(
                stops: [
                    .init(color: Color.white.opacity(0.20), location: 0),
                    .init(color: Color.white.opacity(0.06), location: 0.38),
                    .init(color: Color.white.opacity(0.0), location: 0.72),
                    .init(color: Color.white.opacity(0.07), location: 1),
                ],
                startPoint: .top, endPoint: .bottom)

            // Sheen from the light source in the top-left corner.
            RadialGradient(
                colors: [Color.white.opacity(0.24), Color.white.opacity(0.06), .clear],
                center: UnitPoint(x: 0.06, y: -0.3), startRadius: 0, endRadius: 400)

            // Where the light leaves the glass again.
            RadialGradient(
                colors: [Mint.ice.opacity(0.16), Mint.ice.opacity(0.04), .clear],
                center: UnitPoint(x: 0.95, y: 1.35), startRadius: 0, endRadius: 320)

            // Light pooling inside the rim ...
            shape
                .stroke(Color.white.opacity(0.46), lineWidth: 6)
                .blur(radius: 6)
            // ... and the faint shadow next to it that gives the pane its thickness.
            shape
                .inset(by: 11)
                .stroke(Color.black.opacity(0.06), lineWidth: 6)
                .blur(radius: 8)

            // Wet edge: a soft bright band just inside the top edge, a thinner one at the bottom.
            shape
                .inset(by: 2.4)
                .stroke(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(0.60), location: 0),
                            .init(color: Color.white.opacity(0.0), location: 0.30),
                            .init(color: Color.white.opacity(0.0), location: 0.78),
                            .init(color: Color.white.opacity(0.32), location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: 2.2
                )
                .blur(radius: 1.8)

            // Specular rim: bright where the light hits (top-left) and where it leaves (bottom-right).
            shape
                .inset(by: 0.6)
                .stroke(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(1.0), location: 0),
                            .init(color: Color.white.opacity(0.50), location: 0.22),
                            .init(color: Color.white.opacity(0.20), location: 0.55),
                            .init(color: Color.white.opacity(0.38), location: 0.80),
                            .init(color: Color.white.opacity(0.85), location: 1),
                        ],
                        startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 1.3)

            if live {
                shape.stroke(Mint.glow.opacity(0.45), lineWidth: 7).blur(radius: 8)
                shape.inset(by: 0.75).stroke(Mint.glow.opacity(0.9), lineWidth: 1.5)
            }
        }
        .clipShape(shape)
        .animation(.easeInOut(duration: 0.3), value: live)
        .allowsHitTesting(false)
    }
}

/// Fill and rim of the raised glass controls (round buttons, pills, bubbles): small drops of
/// glass sitting on the pane, bright on top with a soft highlight.
struct GlassControl<S: InsettableShape>: ViewModifier {
    let shape: S
    var active = false
    var selected = false
    var hover = false
    /// The one control that should catch the eye: a bright, almost solid drop.
    var prominent = false

    func body(content: Content) -> some View {
        let top: Double = selected ? 0.52 : (hover ? 0.42 : 0.30)
        let bottom: Double = selected ? 0.30 : (hover ? 0.22 : 0.13)
        content
            .background(
                shape.fill(
                    active
                        ? AnyShapeStyle(LinearGradient(colors: [Mint.ice, Mint.glow], startPoint: .top, endPoint: .bottom))
                        : AnyShapeStyle(
                            LinearGradient(
                                colors: prominent
                                    ? [Color.white.opacity(hover ? 1.0 : 0.96), Color.white.opacity(hover ? 0.92 : 0.82)]
                                    : [Color.white.opacity(top), Color.white.opacity(bottom)],
                                startPoint: .top, endPoint: .bottom))
                )
                .shadow(color: Color.black.opacity(0.14), radius: 4, y: 2)
                .shadow(color: prominent ? Color.white.opacity(0.35) : .clear, radius: 6)
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(0.85), location: 0),
                            .init(color: Color.white.opacity(0.22), location: 0.5),
                            .init(color: Color.white.opacity(0.34), location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.9)
            )
            .shadow(color: active ? Mint.glow.opacity(0.5) : .clear, radius: 7)
            .animation(.easeOut(duration: 0.18), value: hover)
    }
}

/// Buttons give a little under the finger and spring back, like a drop of liquid.
struct LiquidPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.91 : 1)
            .animation(.spring(response: 0.26, dampingFraction: 0.58), value: configuration.isPressed)
    }
}

/// The Claude mark for the "hand over to Claude" button. It is read from the Claude app installed on
/// this Mac (its menu bar glyph) and only recoloured, so nothing of it ships with Jarvis.
enum ClaudeMark {
    static let image: NSImage? = {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop")
        else { return nil }
        for name in ["TrayIconTemplate@3x.png", "TrayIconTemplate@2x.png", "TrayIconTemplate.png"] {
            let url = app.appendingPathComponent("Contents/Resources/\(name)")
            guard let source = NSImage(contentsOf: url),
                let cgImage = source.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { continue }
            let trimmed = trim(cgImage) ?? cgImage
            let image = NSImage(cgImage: trimmed, size: NSSize(width: trimmed.width, height: trimmed.height))
            image.isTemplate = true
            return image
        }
        return nil
    }()

    /// Cuts away the transparent margin around the glyph.
    private static func trim(_ image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard
            let context = CGContext(
                data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 8 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return image.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
    }
}

struct GlassCircleButton: View {
    let symbol: String
    /// Shown instead of the symbol when given (drawn in the button's own colour).
    var glyph: NSImage?
    var active = false
    var selected = false
    var prominent = false
    var size: CGFloat = 32
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Group {
                if let glyph {
                    Image(nsImage: glyph)
                        .renderingMode(.template)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: size * 0.5, height: size * 0.5)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.42, weight: .semibold))
                }
            }
                .foregroundStyle(
                    prominent
                        ? AnyShapeStyle(LinearGradient(colors: [Mint.deep, Color(red: 0.0, green: 0.52, blue: 0.44)], startPoint: .top, endPoint: .bottom))
                        : AnyShapeStyle(active ? Color.black.opacity(0.85) : Color.white.opacity(0.96))
                )
                .frame(width: size, height: size)
                .modifier(GlassControl(shape: Circle(), active: active, selected: selected, hover: hover, prominent: prominent))
                .contentShape(Circle())
        }
        .buttonStyle(LiquidPress())
        .scaleEffect(hover ? 1.05 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: hover)
        .onHover { hover = $0 }
        .help(help)
    }
}

struct GlassTextButton: View {
    let title: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .modifier(GlassControl(shape: Capsule(), hover: hover))
                .contentShape(Capsule())
        }
        .buttonStyle(LiquidPress())
        .onHover { hover = $0 }
    }
}

/// A recessed track with one stop per choice and a thumb you can drag; it snaps to the nearest stop.
struct StepSlider: View {
    let ids: [String]
    @Binding var selection: String
    @State private var dragFraction: CGFloat?

    private let trackHeight: CGFloat = 28
    private let thumbSize: CGFloat = 24

    private var index: Int { ids.firstIndex(of: selection) ?? 0 }

    var body: some View {
        let steps = max(1, ids.count - 1)
        GeometryReader { geo in
            let inset = trackHeight / 2
            let usable = max(1, geo.size.width - 2 * inset)
            let fraction = dragFraction ?? CGFloat(index) / CGFloat(steps)
            let thumbX = inset + usable * fraction

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.black.opacity(0.20))
                    .overlay(
                        Capsule().strokeBorder(
                            LinearGradient(
                                colors: [Color.black.opacity(0.30), Color.white.opacity(0.16)],
                                startPoint: .top, endPoint: .bottom),
                            lineWidth: 0.75))

                Capsule()
                    .fill(LinearGradient(colors: [Mint.deep, Mint.glow], startPoint: .leading, endPoint: .trailing))
                    .frame(width: thumbX + inset)
                    .shadow(color: Mint.glow.opacity(0.4), radius: 6)

                ForEach(ids.indices, id: \.self) { i in
                    let x = inset + usable * CGFloat(i) / CGFloat(steps)
                    Circle()
                        .fill(x <= thumbX ? Color.black.opacity(0.35) : Color.white.opacity(0.45))
                        .frame(width: 4, height: 4)
                        .position(x: x, y: trackHeight / 2)
                }

                Circle()
                    .fill(Color.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .scaleEffect(dragFraction == nil ? 1 : 1.1)
                    .shadow(color: Color.black.opacity(0.35), radius: 4, y: 1.5)
                    .position(x: thumbX, y: trackHeight / 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let raw = min(1, max(0, (value.location.x - inset) / usable))
                        withAnimation(.interactiveSpring(response: 0.2, dampingFraction: 0.86)) {
                            dragFraction = raw
                        }
                        let nearest = min(steps, max(0, Int((raw * CGFloat(steps)).rounded())))
                        if ids[nearest] != selection {
                            selection = ids[nearest]
                            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                        }
                    }
                    .onEnded { _ in
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.68)) { dragFraction = nil }
                    }
            )
        }
        .frame(height: trackHeight)
    }
}

/// Three small dots that softly light up one after another.
struct ThinkingDots: View {
    var body: some View {
        TimelineView(.animation) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { index in
                    let phase = time / 2.6 - Double(index) * 0.16
                    let wave = 0.5 + 0.5 * sin(phase * 2 * .pi)
                    Circle()
                        .fill(Mint.glow)
                        .frame(width: 4, height: 4)
                        .opacity(0.25 + 0.70 * wave)
                        .scaleEffect(0.86 + 0.14 * wave)
                        .shadow(color: Mint.glow.opacity(0.45 * wave), radius: 2.5)
                }
            }
            .frame(height: 14)
        }
    }
}

struct PulseDot: View {
    var body: some View {
        TimelineView(.animation) { context in
            let wave = 0.5 + 0.5 * sin(context.date.timeIntervalSinceReferenceDate * 2.4)
            Circle()
                .fill(Mint.glow)
                .frame(width: 6, height: 6)
                .opacity(0.45 + 0.55 * wave)
                .shadow(color: Mint.glow.opacity(0.7 * wave), radius: 3.5)
        }
    }
}
