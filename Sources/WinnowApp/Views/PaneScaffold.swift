import SwiftUI

/// The look, in one place.
///
/// Grey and white, and one colour. The accent marks what Winnow can give
/// back and the one thing to press; orange marks something wrong, or
/// something that would be lost. Everything else is ink on paper, so those
/// two can be seen. There is no colour for a category: a legend of five
/// colours was five things to learn and none of them mattered.
enum Look {
    static let cardRadius: CGFloat = 18

    /// Steps of the accent, largest share first. One bar's parts are told
    /// apart by how dark they are, and by their order.
    static let steps: [Double] = [1, 0.66, 0.42, 0.26, 0.16]

    static func step(_ index: Int) -> Color {
        Color.accentColor.opacity(steps[min(index, steps.count - 1)])
    }

    /// What a figure is set in, wherever it is the point of its card.
    static func figure(_ size: CGFloat) -> Font {
        .system(size: size, weight: .medium)
    }
}

/// The surface behind a pane: the desktop, frosted, with enough of the
/// window's own grey over it that a card's edge shows on any wallpaper.
struct Backdrop: View {
    var body: some View {
        DesktopMaterial(wallpaper: AppSnapshots.wallpaper)
            .background {
                if let wallpaper = AppSnapshots.wallpaper {
                    Color.clear.overlay { Image(nsImage: wallpaper).resizable().scaledToFill() }.clipped()
                }
            }
            .overlay(Color(nsColor: .windowBackgroundColor).opacity(0.8))
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// A scrolling column of cards.
///
/// The column has a maximum width and centres itself, so a very wide window
/// gets margins rather than a bar chart a metre long; and a minimum, declared
/// on the split view, so a narrow one stops shrinking before the content
/// starts wrapping into nonsense.
struct PaneScaffold<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                content
            }
            .frame(maxWidth: 760)
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .background(Backdrop())
    }
}

/// One card.
struct Card<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface()
    }
}

/// A heading above a card.
struct CardTitle: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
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
    /// A card's surface: a shade off the window, and a hairline to hold its
    /// edge where the shade is too close to see.
    func cardSurface(cornerRadius: CGFloat = Look.cardRadius) -> some View {
        modifier(CardSurface(cornerRadius: cornerRadius))
    }
}

private struct CardSurface: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .background(scheme == .dark ? Color.white.opacity(0.07) : .white.opacity(0.85), in: .rect(cornerRadius: cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(.primary.opacity(scheme == .dark ? 0.08 : 0.07), lineWidth: 1)
            }
    }
}
