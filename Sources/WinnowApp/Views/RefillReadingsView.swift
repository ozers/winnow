import SwiftUI
import WinnowKit

/// What came back since each target was last swept, measured on this Mac.
///
/// Its own section rather than a line inside each row: a cache swept an hour
/// ago is usually under the noise threshold, so its row is hidden exactly when
/// its reading is most worth seeing.
struct RefillReadingsView: View {
    let readings: [RefillReading]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Since your last sweep, measured here")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 10)

            ForEach(readings) { reading in
                VStack(alignment: .leading, spacing: 1) {
                    Text(reading.title)
                        .font(.callout)
                    Text(reading.observation.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
