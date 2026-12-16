import SwiftUI
import NextupKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Layout constants only. Colours, materials and controls are the system's: the app sets the
/// accent colour (asset catalog) and dark appearance, and every surface is native.
enum Theme {
    /// The platform's own window background, used where artwork fades into the page.
    static var background: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
    static let accent = Color.accentColor

    static let posterAspect: CGFloat = 2.0 / 3.0
    static let corner: CGFloat = 14
    static let wideAspect: CGFloat = 16.0 / 9.0

    /// Side margin for rows and headers.
    static var gutter: CGFloat {
        #if os(macOS)
        return 28
        #else
        return 20
        #endif
    }

    /// Poster width for rails, sized per platform so iPhone, iPad and Mac all show a sensible count.
    /// Landscape card width for wide rows and Continue Watching.
    @MainActor static var railWideWidth: CGFloat {
        #if os(macOS)
        return 300
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? 300 : 260
        #endif
    }

    /// Columns for full-page poster grids (See All, Search, Watchlist, Downloads).
    @MainActor static var posterGrid: [GridItem] {
        [GridItem(.adaptive(minimum: railPosterWidth, maximum: railPosterWidth + 40), spacing: 16)]
    }

    @MainActor static var railPosterWidth: CGFloat {
        #if os(macOS)
        return 184
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? 170 : 118
        #endif
    }
}

extension View {
    /// Inline navigation title on iOS; no-op on the Mac, which has no title display modes.
    @ViewBuilder
    func inlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}

extension View {
    /// Tab roots: no large title in the top-left corner. The title stays for the back button
    /// and the Mac window, shown small and centered, or not at all when `hidden`.
    @ViewBuilder
    func rootTitle(hidden: Bool = false) -> some View {
        #if os(iOS)
        if hidden {
            // An empty principal item replaces the title view, so nothing is drawn even where
            // `toolbar(removing: .title)` still leaves the large title.
            navigationBarTitleDisplayMode(.inline)
                .toolbar(removing: .title)
                .toolbar { ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1) } }
        } else {
            navigationBarTitleDisplayMode(.inline)
        }
        #else
        self
        #endif
    }
}

extension EnvironmentValues {
    /// iPhone-width layout. Always false on the Mac, where windows use the regular layout.
    var isCompactWidth: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact
        #else
        return false
        #endif
    }
}

enum Format {
    static func bytes(_ value: Int64?) -> String? {
        guard let value, value > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    /// "2024 · ★ 7.4", the caption under a poster.
    static func yearAndRating(_ item: MediaItem) -> String {
        [item.year.map(String.init), item.rating.map { String(format: "★ %.1f", $0) }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    static func runtime(_ minutes: Int?) -> String? {
        guard let minutes, minutes > 0 else { return nil }
        let h = minutes / 60, m = minutes % 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }

    static func remaining(minutes: Int?) -> String? {
        guard let minutes else { return nil }
        let style = Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes], width: .narrow)
        let time = Duration.seconds(Double(minutes) * 60).formatted(style)
        return String(localized: "\(time) left")
    }
}

@MainActor
enum Clipboard {
    static func copy(_ string: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        #else
        UIPasteboard.general.string = string
        #endif
    }

    static var string: String? {
        #if os(macOS)
        NSPasteboard.general.string(forType: .string)
        #else
        UIPasteboard.general.string
        #endif
    }
}

#if os(macOS)
/// A single style for short Mac option rows. While dragging, preview the selected
/// segment locally; commit once when released so settings don't churn mid-gesture.
struct MacGlassSegmentedPicker<Option: Hashable, SegmentLabel: View>: View {
    @Binding var selection: Option
    let options: [Option]
    let title: LocalizedStringKey
    var segmentWidth: CGFloat = 88
    var compact = false
    @ViewBuilder let label: (Option) -> SegmentLabel
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var thumb
    @GestureState private var dragged: Option?

    var body: some View {
        let highlighted = dragged ?? selection
        HStack(spacing: spacing) {
            ForEach(options, id: \.self) { option in
                Button {
                    if isEnabled { selection = option }
                } label: {
                    label(option)
                        .font(compact ? .body : .subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 4)
                        .frame(width: segmentWidth, height: compact ? 22 : 28)
                        .contentShape(.capsule)
                        .background {
                            if highlighted == option {
                                Capsule()
                                    .fill(Theme.accent.opacity(compact ? 0.38 : 0.73))
                                    .matchedGeometryEffect(id: "selection", in: thumb)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
        .padding(inset)
        .contentShape(.capsule)
        .glassEffect((compact ? Glass.clear : Glass.regular).interactive(), in: .capsule)
        .coordinateSpace(.named(thumb))
        .simultaneousGesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .named(thumb))
                .updating($dragged) { drag, preview, _ in
                    guard isEnabled else { return }
                    preview = option(at: drag.location.x)
                }
                .onEnded { drag in
                    if isEnabled, let option = option(at: drag.location.x) { selection = option }
                }
        )
        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: highlighted)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private var inset: CGFloat { compact ? 2 : 4 }
    private var spacing: CGFloat { compact ? 1 : 3 }

    private func option(at x: CGFloat) -> Option? {
        guard !options.isEmpty else { return nil }
        let raw = Int(((x - inset) / (segmentWidth + spacing)).rounded(.down))
        let visible = min(max(raw, 0), options.count - 1)
        let index = layoutDirection == .rightToLeft ? options.count - 1 - visible : visible
        return options[index]
    }
}
#endif
