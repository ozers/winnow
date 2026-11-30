import SwiftUI

/// The colour behind a pane.
///
/// Glass is only visibly glass when there is something behind it to bend. On
/// a flat window background a glass card is a slightly lighter rectangle,
/// which is what the grouped forms here used to look like. So the detail
/// column sits on a few soft, slow blobs of colour, and the cards are lenses
/// over them.
struct Backdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let strength: Double = scheme == .dark ? 0.42 : 0.30
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            GeometryReader { geometry in
                let side = max(geometry.size.width, geometry.size.height)
                ZStack {
                    blob(.accentColor, strength, size: side * 0.75)
                        .position(x: geometry.size.width * 0.15, y: geometry.size.height * 0.10)
                    blob(.purple, strength * 0.9, size: side * 0.65)
                        .position(x: geometry.size.width * 0.95, y: geometry.size.height * 0.45)
                    blob(.teal, strength * 0.8, size: side * 0.6)
                        .position(x: geometry.size.width * 0.35, y: geometry.size.height * 1.0)
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private func blob(_ color: Color, _ opacity: Double, size: CGFloat) -> some View {
        Circle()
            .fill(color.opacity(opacity))
            .frame(width: size, height: size)
            .blur(radius: size * 0.28)
    }
}

/// A scrolling column of cards over the backdrop.
///
/// The column has a maximum width and centres itself, so a very wide window
/// gets margins rather than a bar chart a metre long; and a minimum, declared
/// on the split view, so a narrow one stops shrinking before the content
/// starts wrapping into nonsense.
struct PaneScaffold<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            GlassGroup(spacing: 16) {
                VStack(alignment: .leading, spacing: 16) {
                    content
                }
                .frame(maxWidth: 760)
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity)
            }
        }
        .background(extendedBackdrop)
    }

    /// On macOS 26 the backdrop continues under the floating sidebar, so the
    /// sidebar's glass has the same colour to work with as the cards do.
    @ViewBuilder
    private var extendedBackdrop: some View {
        if #available(macOS 26.0, *) {
            Backdrop().backgroundExtensionEffect()
        } else {
            Backdrop()
        }
    }
}

/// One glass card.
struct Card<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 22)
    }
}

/// A heading above a card.
struct CardTitle: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.headline)
            .padding(.leading, 6)
            .padding(.top, 6)
            .padding(.bottom, -6)
    }
}

/// Rows in a card, with hairlines between them and none after the last.
struct CardRows<Data: RandomAccessCollection, ID: Hashable, Row: View>: View {
    let data: Data
    let id: KeyPath<Data.Element, ID>
    @ViewBuilder let row: (Data.Element) -> Row

    var body: some View {
        let items = Array(data)
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                row(item)
                    .padding(.vertical, 10)
                if index < items.count - 1 {
                    Divider()
                }
            }
        }
        .padding(.vertical, -10)
    }
}

extension View {
    /// A secondary button: glass where the system has it.
    @ViewBuilder
    func secondaryActionStyle() -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
    }
}
