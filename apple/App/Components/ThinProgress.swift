import SwiftUI

/// The app's progress bar: 0.6× the system bar's height, in the current tint. It sits in the same
/// space as the system's, so cards and rows keep their layout.
struct ThinProgressStyle: ProgressViewStyle {
    #if os(macOS)
    static let height: CGFloat = 4.8  // The system's is 8, centred in 20.
    static let space: CGFloat = 20
    #else
    static let height: CGFloat = 2.4  // The system's is 4.
    static let space: CGFloat = 4
    #endif

    func makeBody(configuration: Configuration) -> some View {
        let fraction = min(1, max(0, configuration.fractionCompleted ?? 0))
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22))
                // Never shorter than a dot, so a title just started still shows.
                Capsule().fill(.tint)
                    .frame(width: fraction > 0 ? max(Self.height, geometry.size.width * fraction) : 0)
            }
        }
        .frame(height: Self.height)
        .frame(height: Self.space)
    }
}

/// A card's progress, along its foot. The bar's round ends sit on the centres of the card's bottom
/// corners, so the gap is the same at the sides and below.
struct CardProgressBar: View {
    let value: Double

    var body: some View {
        ProgressView(value: min(max(value, 0), 1))
            .progressViewStyle(.thin)
            .frame(height: ThinProgressStyle.height)
            .tint(.white)
            .padding(Theme.corner - ThinProgressStyle.height / 2)
    }
}

extension ProgressViewStyle where Self == ThinProgressStyle {
    static var thin: ThinProgressStyle { ThinProgressStyle() }
}
