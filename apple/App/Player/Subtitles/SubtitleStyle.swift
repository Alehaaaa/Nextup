import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A ready-made look for subtitles, picked from tiles the way Books (and Folio) pick a reading theme.
/// Picking one sets every field of `SubtitleStyle`; the advanced window changes them one by one.
enum SubtitlePreset: String, CaseIterable, Codable, Identifiable {
    case classic, yellow, boxed, soft, bold, cinema
    var id: String { rawValue }

    var label: String {
        switch self {
        case .classic: "Classic"
        case .yellow: "Yellow"
        case .boxed: "Boxed"
        case .soft: "Soft"
        case .bold: "Bold"
        case .cinema: "Cinema"
        }
    }

    /// The whole look, keeping the viewer's size and position.
    func apply(to style: inout SubtitleStyle) {
        let size = style.sizeIndex, position = style.position, override = style.overrideFileStyles
        let useScreenMargins = style.useScreenMargins
        style = SubtitleStyle()
        style.preset = self
        style.sizeIndex = size
        style.position = position
        style.useScreenMargins = useScreenMargins
        style.overrideFileStyles = override
        switch self {
        case .classic:
            break
        case .yellow:
            style.textColor = "#FFE14D"
        case .boxed:
            style.font = .system
            style.outlineSize = 0
            style.shadow = 0
            style.background = true
            style.backgroundColor = "#000000"
            style.backgroundOpacity = 0.75
        case .soft:
            style.font = .rounded
            style.textColor = "#F2F2F2"
            style.outlineSize = 1.2
            style.outlineColor = "#202020"
            style.shadow = 2
        case .bold:
            style.bold = true
            style.outlineSize = 3.5
        case .cinema:
            style.font = .serif
            style.textColor = "#FFFFFF"
            style.outlineSize = 0
            style.shadow = 2.5
            style.shadowOpacity = 0.9
        }
    }
}

enum SubtitleFont: String, CaseIterable, Codable, Identifiable {
    case system, rounded, serif, helvetica, avenir, georgia, gillSans, menlo
    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: "San Francisco"
        case .rounded: "SF Rounded"
        case .serif: "New York"
        case .helvetica: "Helvetica Neue"
        case .avenir: "Avenir Next"
        case .georgia: "Georgia"
        case .gillSans: "Gill Sans"
        case .menlo: "Menlo"
        }
    }

    /// The family name mpv asks CoreText for.
    var mpvName: String {
        switch self {
        case .system: ".AppleSystemUIFont"
        case .rounded: "SF Pro Rounded"
        case .serif: "New York"
        case .helvetica: "Helvetica Neue"
        case .avenir: "Avenir Next"
        case .georgia: "Georgia"
        case .gillSans: "Gill Sans"
        case .menlo: "Menlo"
        }
    }

    func font(size: CGFloat, bold: Bool) -> Font {
        let weight: Font.Weight = bold ? .bold : .semibold
        switch self {
        case .system: return .system(size: size, weight: weight)
        case .rounded: return .system(size: size, weight: weight, design: .rounded)
        case .serif: return .system(size: size, weight: weight, design: .serif)
        case .menlo: return .system(size: size, weight: weight, design: .monospaced)
        default: return .custom(mpvName, size: size).weight(weight)
        }
    }
}

/// How subtitles look in the player: mpv's `sub-*` options. Stored in Preferences, so it syncs and
/// is the same on iPhone, iPad and Mac. Sizes are mpv's (points on a 720-line picture).
struct SubtitleStyle: Codable, Equatable {
    static let sizes: [Double] = [26, 30, 34, 37, 40, 44, 48, 54, 60, 68, 76]

    /// The tile the look started from; nil once the advanced window has changed it.
    var preset: SubtitlePreset? = .classic
    var sizeIndex = 4
    var font: SubtitleFont = .system
    var bold = false
    var textColor = "#FFFFFF"
    var outlineColor = "#000000"
    var outlineSize = 2.5
    var shadow = 1.0
    var shadowOpacity = 0.6
    var background = false
    var backgroundColor = "#000000"
    var backgroundOpacity = 0.6
    /// mpv's sub-pos: 100 at the bottom, smaller moves the lines up.
    var position = 100.0
    var useScreenMargins = true
    /// Also restyle subtitles that bring their own styling (ASS/SSA, often anime).
    var overrideFileStyles = false

    var size: Double { Self.sizes[max(0, min(Self.sizes.count - 1, sizeIndex))] }

    init() {}

    init(from decoder: Decoder) throws {
        // Every field optional on disk, so new options never reset the saved ones.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SubtitleStyle()
        preset = try c.decodeIfPresent(SubtitlePreset.self, forKey: .preset)
        sizeIndex = try c.decodeIfPresent(Int.self, forKey: .sizeIndex) ?? d.sizeIndex
        font = (try? c.decodeIfPresent(SubtitleFont.self, forKey: .font)) ?? d.font
        bold = try c.decodeIfPresent(Bool.self, forKey: .bold) ?? d.bold
        textColor = try c.decodeIfPresent(String.self, forKey: .textColor) ?? d.textColor
        outlineColor = try c.decodeIfPresent(String.self, forKey: .outlineColor) ?? d.outlineColor
        outlineSize = try c.decodeIfPresent(Double.self, forKey: .outlineSize) ?? d.outlineSize
        shadow = try c.decodeIfPresent(Double.self, forKey: .shadow) ?? d.shadow
        shadowOpacity = try c.decodeIfPresent(Double.self, forKey: .shadowOpacity) ?? d.shadowOpacity
        background = try c.decodeIfPresent(Bool.self, forKey: .background) ?? d.background
        backgroundColor = try c.decodeIfPresent(String.self, forKey: .backgroundColor) ?? d.backgroundColor
        backgroundOpacity = try c.decodeIfPresent(Double.self, forKey: .backgroundOpacity) ?? d.backgroundOpacity
        useScreenMargins = try c.decodeIfPresent(Bool.self, forKey: .useScreenMargins) ?? d.useScreenMargins
        position = try c.decodeIfPresent(Double.self, forKey: .position) ?? d.position
        overrideFileStyles = try c.decodeIfPresent(Bool.self, forKey: .overrideFileStyles) ?? d.overrideFileStyles
    }

    /// mpv option name and value pairs for this look.
    var mpvOptions: [(String, String)] {
        [
            ("sub-font", font.mpvName),
            ("sub-font-size", String(Int(size))),
            ("sub-bold", bold ? "yes" : "no"),
            ("sub-color", Self.mpvColor(textColor, opacity: 1)),
            ("sub-border-style", background ? "background-box" : "outline-and-shadow"),
            ("sub-outline-color", Self.mpvColor(outlineColor, opacity: 1)),
            ("sub-border-color", Self.mpvColor(outlineColor, opacity: 1)),
            ("sub-outline-size", String(format: "%.1f", outlineSize)),
            ("sub-border-size", String(format: "%.1f", outlineSize)),
            ("sub-shadow-offset", String(format: "%.1f", shadow)),
            ("sub-shadow-color", Self.mpvColor("#000000", opacity: shadowOpacity)),
            ("sub-back-color", Self.mpvColor(backgroundColor, opacity: background ? backgroundOpacity : 0)),
            ("sub-pos", String(Int(position))),
            ("sub-use-margins", useScreenMargins ? "yes" : "no"),
            ("sub-ass-force-margins", useScreenMargins ? "yes" : "no"),
            ("sub-ass-override", overrideFileStyles ? "force" : "scale"),
        ]
    }

    /// "#AARRGGBB", mpv's colour form.
    static func mpvColor(_ hex: String, opacity: Double) -> String {
        let rgb = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")).uppercased()
        return String(format: "#%02X", Int((max(0, min(1, opacity)) * 255).rounded())) + rgb
    }
}

// MARK: Colours as hex

extension Color {
    init(subtitleHex hex: String) {
        let value = UInt64(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0xFFFFFF
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }

    /// "#RRGGBB" in sRGB.
    var subtitleHex: String {
        #if os(macOS)
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .white
        let (r, g, b) = (c.redComponent, c.greenComponent, c.blueComponent)
        #else
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        #endif
        func byte(_ v: CGFloat) -> Int { Int((max(0, min(1, v)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}
