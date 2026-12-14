import SwiftUI
import WinnowKit

/// Free space, with the purgeable part kept separate from the free part.
///
/// Finder reports free space *including* whatever macOS thinks it could purge,
/// which is why people believe they have more room than they do. The headline
/// number here is strictly free space, and purgeable is named in the line
/// below it.
///
/// The bar carries the same split, but it is the weaker signal of the two: a
/// few hundred megabytes of purgeable space on a 245 GB disk is a sliver far
/// under a pixel wide. It gets a minimum width so it does not vanish entirely,
/// which is why the text, not the bar, is what states the amount.
struct SpaceHeaderView: View {
    let space: VolumeSpace
    let isLow: Bool
    /// Larger type and a thicker bar, for the window. The popover keeps the
    /// compact form.
    var isProminent = false

    var body: some View {
        VStack(alignment: .leading, spacing: isProminent ? 10 : 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(space.volumeName)
                    .font(isProminent ? .title2.weight(.semibold) : .headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 12)
                Text("\(ByteFormat.string(space.strictlyFree)) free")
                    .font(isProminent ? .title2.weight(.semibold) : .headline)
                    .foregroundStyle(isLow ? .orange : .primary)
                    .monospacedDigit()
                    .fixedSize()
                    .layoutPriority(1)
            }

            capacityBar

            HStack(spacing: 4) {
                Text("\(ByteFormat.string(space.used)) used of \(ByteFormat.string(space.total))")
                    .lineLimit(1)
                if space.purgeable > 0 {
                    Text("·")
                    Text("\(ByteFormat.string(space.purgeable)) purgeable")
                        .lineLimit(1)
                        .help("""
                            Snapshots and evictable iCloud files. Finder counts this as free \
                            space; macOS only releases it when something needs the room. \
                            Deleting your own files does not reduce it.
                            """)
                }
            }
            .font(isProminent ? .callout : .caption)
            .foregroundStyle(.secondary)
        }
    }

    private var capacityBar: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let total = max(space.total, 1)
            let usedWidth = width * CGFloat(space.used) / CGFloat(total)
            let rawPurgeable = width * CGFloat(space.purgeable) / CGFloat(total)
            // Visible when it exists, without inflating a sliver into a slab.
            let purgeableWidth = space.purgeable > 0 ? max(rawPurgeable, 2) : 0

            HStack(spacing: 0) {
                Rectangle().fill(isLow ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary.opacity(0.55)))
                    .frame(width: usedWidth)
                Rectangle().fill(.tertiary)
                    .frame(width: purgeableWidth)
                Rectangle().fill(.quaternary)
            }
            .clipShape(.capsule)
        }
        .frame(height: isProminent ? 8 : 6)
    }
}
