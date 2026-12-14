import AppKit
import SwiftUI
import WinnowKit

// Liquid Glass, where Apple puts it: on what floats over the content — the
// sidebar and toolbar, which the system draws, the bar with a page's one
// action, and the menu bar panel. Never on the cards, which are content.
//
// No colour is put behind it to show it off. What comes through is what is
// really there: the list scrolling under a bar, the desktop behind the panel.
// Before macOS 26 each of these falls back to the standard material.

extension View {
    /// Floats a page's action over the bottom of its scrolling content, which
    /// runs on underneath.
    @ViewBuilder
    func actionBar(@ViewBuilder _ content: () -> some View) -> some View {
        if #available(macOS 26.0, *) {
            safeAreaBar(edge: .bottom) { FloatingBar(content: content) }
        } else {
            safeAreaInset(edge: .bottom) { FloatingBar(content: content) }
        }
    }

    /// The material itself, for one floating shape. The hairline and shadow
    /// are for a light window, where glass over white is only more white.
    fileprivate func floatingSurface(in shape: some Shape) -> some View {
        material(in: shape)
            .overlay { shape.stroke(.primary.opacity(0.08), lineWidth: 1) }
            .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
    }

    @ViewBuilder
    private func material(in shape: some Shape) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }

    /// A round control on the panel, lit by the pointer where the system can.
    @ViewBuilder
    func glassControl() -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.interactive(), in: .circle)
        } else {
            background(.quaternary.opacity(0.6), in: .circle)
        }
    }
}

/// A figure and the button it is about, on one capsule.
///
/// The button is a plain prominent one: glass on glass has nothing to bend.
private struct FloatingBar<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 18) { content }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .padding(.leading, 20)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .floatingSurface(in: .capsule)
            .padding(.bottom, 16)
            .padding(.horizontal, 24)
    }
}

/// What a bar's button is about: how much, and what about it.
struct BarFigure: View {
    let bytes: Int64
    let caption: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(ByteFormat.string(bytes))
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(caption)
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .fixedSize()
        .animation(.snappy(duration: 0.2), value: bytes)
        .accessibilityElement(children: .combine)
    }
}

/// The desktop behind the window, frosted until nothing in it can be read.
///
/// A standard material, as Apple asks of an app's background. It follows the
/// system: solid with Reduce Transparency on, and in a window at the back.
struct DesktopMaterial: NSViewRepresentable {
    /// The harness's stand-in for the desktop, drawn in the window itself: the
    /// window server does not put windows together away from the screen.
    var wallpaper: NSImage?

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = wallpaper == nil ? .behindWindow : .withinWindow
        view.material = .underWindowBackground
        // The harness's window is never the active one.
        view.state = AppSnapshots.drawsActive ? .active : .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
