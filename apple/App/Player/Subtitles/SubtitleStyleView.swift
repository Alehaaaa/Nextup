import SwiftUI

/// Subtitle styling, laid out like Books' (and Folio's) Themes & Settings: a live preview, the text
/// size, a grid of preset tiles, then every option one by one. Changes apply to the playing video
/// straight away. On the Mac it is its own window; on iPhone and iPad a sheet.
struct SubtitleStyleView: View {
    @Environment(AppModel.self) private var model
    var showsDone = false
    @Environment(\.dismiss) private var dismiss

    private var style: SubtitleStyle { model.preferences.subtitleStyle }

    var body: some View {
        Form {
            Section {
                SubtitlePreview(style: style)
                    .listRowInsets(EdgeInsets())
            }
            Section {
                HStack(spacing: 12) {
                    sizeButton(smaller: true)
                    VStack(spacing: 2) {
                        Text("\(Int(style.size))").font(.headline.monospacedDigit())
                        Text("Text Size").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
                    sizeButton(smaller: false)
                }
                .padding(.vertical, 2)
                presetGrid
                    .padding(.vertical, 6)
            }
            Section("Text") {
                Picker("Font", selection: binding(\.font)) {
                    ForEach(SubtitleFont.allCases) { font in
                        Text(font.label).tag(font)
                    }
                }
                Toggle("Bold", isOn: binding(\.bold))
                ColorPicker("Colour", selection: colorBinding(\.textColor), supportsOpacity: false)
            }
            Section("Outline & Shadow") {
                ColorPicker("Outline Colour", selection: colorBinding(\.outlineColor), supportsOpacity: false)
                slider("Outline", value: binding(\.outlineSize), in: 0...6, step: 0.5)
                slider("Shadow", value: binding(\.shadow), in: 0...5, step: 0.5)
                slider("Shadow Strength", value: binding(\.shadowOpacity), in: 0...1, step: 0.05, percent: true)
            }
            Section("Background") {
                Toggle("Box Behind Text", isOn: binding(\.background))
                if style.background {
                    ColorPicker("Box Colour", selection: colorBinding(\.backgroundColor), supportsOpacity: false)
                    slider("Box Opacity", value: binding(\.backgroundOpacity), in: 0.1...1, step: 0.05, percent: true)
                }
            }
            Section {
                slider("Height", value: Binding(get: { 100 - style.position }, set: { set(\.position, 100 - $0) }),
                       in: 0...40, step: 1, suffix: "%")
                Toggle("Restyle Styled Subtitles", isOn: binding(\.overrideFileStyles))
            } header: {
                Text("Position")
            } footer: {
                Text("Height lifts the lines up from the bottom of the picture. Some subtitles, often anime, bring their own fonts and colours; Restyle uses yours for those too.")
            }
            Section {
                Button("Reset to Classic") { pick(.classic) }
                    .disabled(style == { var s = SubtitleStyle(); s.sizeIndex = style.sizeIndex; s.position = style.position; return s }())
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Subtitle Style")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsDone { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #endif
    }

    // MARK: Editing

    private func set<T>(_ key: WritableKeyPath<SubtitleStyle, T>, _ value: T) {
        var s = model.preferences.subtitleStyle
        s[keyPath: key] = value
        if key != \SubtitleStyle.sizeIndex && key != \SubtitleStyle.position { s.preset = nil }
        model.preferences.subtitleStyle = s
    }

    private func binding<T>(_ key: WritableKeyPath<SubtitleStyle, T>) -> Binding<T> {
        Binding(get: { model.preferences.subtitleStyle[keyPath: key] }, set: { set(key, $0) })
    }

    private func colorBinding(_ key: WritableKeyPath<SubtitleStyle, String>) -> Binding<Color> {
        Binding(get: { Color(subtitleHex: model.preferences.subtitleStyle[keyPath: key]) },
                set: { set(key, $0.subtitleHex) })
    }

    private func pick(_ preset: SubtitlePreset) {
        var s = model.preferences.subtitleStyle
        preset.apply(to: &s)
        model.preferences.subtitleStyle = s
    }

    private func slider(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double,
                        percent: Bool = false, suffix: String = "") -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: range, step: step)
                    .frame(minWidth: 140)
                Text(percent ? "\(Int((value.wrappedValue * 100).rounded()))%"
                             : (step < 1 ? String(format: "%.1f", value.wrappedValue) : "\(Int(value.wrappedValue))") + suffix)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)
            }
        }
    }

    private func sizeButton(smaller: Bool) -> some View {
        let index = style.sizeIndex
        let limit = smaller ? 0 : SubtitleStyle.sizes.count - 1
        return Button {
            set(\.sizeIndex, max(0, min(SubtitleStyle.sizes.count - 1, index + (smaller ? -1 : 1))))
        } label: {
            Text("A")
                .font(.system(size: smaller ? 15 : 24, weight: .semibold))
                .frame(width: 52, height: 40)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .disabled(index == limit)
        .accessibilityLabel(smaller ? "Smaller Subtitles" : "Larger Subtitles")
    }

    private var presetGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
            ForEach(SubtitlePreset.allCases) { preset in
                var look = SubtitleStyle()
                let _ = preset.apply(to: &look)
                let selected = style.preset == preset
                Button { pick(preset) } label: {
                    VStack(spacing: 6) {
                        SubtitleText(text: "Aa", style: look, scale: 0.55)
                        Text(preset.label).font(.caption2).foregroundStyle(.white.opacity(0.8))
                    }
                    .frame(maxWidth: .infinity, minHeight: 68)
                    .background(
                        LinearGradient(colors: [Color(white: 0.32), Color(white: 0.14)], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: 14)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: selected ? 2.5 : 1)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(preset.label) subtitles")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// A frame of "picture" with two lines of subtitles in the current style, scaled as the player draws them.
struct SubtitlePreview: View {
    let style: SubtitleStyle

    var body: some View {
        GeometryReader { geometry in
            // mpv sizes subtitles against a 720-line picture.
            let scale = geometry.size.height / 720
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [Color(red: 0.2, green: 0.32, blue: 0.42), Color(red: 0.55, green: 0.45, blue: 0.32),
                                        Color(red: 0.12, green: 0.1, blue: 0.1)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                SubtitleText(text: "We never really left, did we?\nNot for a single day.", style: style, scale: scale)
                    .padding(.bottom, geometry.size.height * (0.04 + (100 - style.position) / 100))
                    .padding(.horizontal)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 10))
        .padding(10)
        .animation(.smooth(duration: 0.2), value: style)
        .accessibilityHidden(true)
    }
}

/// Subtitle text drawn the way mpv will: font, colour, outline, shadow or box.
struct SubtitleText: View {
    let text: String
    let style: SubtitleStyle
    var scale: CGFloat = 1

    var body: some View {
        let size = style.size * scale
        let outline = style.background ? 0 : style.outlineSize * scale
        let outlineColor = Color(subtitleHex: style.outlineColor)
        Text(text)
            .font(style.font.font(size: size, bold: style.bold))
            .multilineTextAlignment(.center)
            .foregroundStyle(Color(subtitleHex: style.textColor))
            .shadow(color: outline > 0 ? outlineColor : .clear, radius: outline / 2)
            .shadow(color: outline > 0 ? outlineColor : .clear, radius: outline / 2)
            .shadow(color: outline > 0 ? outlineColor : .clear, radius: outline / 3)
            .shadow(color: .black.opacity(style.shadow > 0 && !style.background ? style.shadowOpacity : 0),
                    radius: 0, x: style.shadow * scale, y: style.shadow * scale)
            .padding(.horizontal, style.background ? size * 0.25 : 0)
            .padding(.vertical, style.background ? size * 0.08 : 0)
            .background(Color(subtitleHex: style.backgroundColor).opacity(style.background ? style.backgroundOpacity : 0),
                        in: .rect(cornerRadius: style.background ? size * 0.12 : 0))
            .lineLimit(2)
            .minimumScaleFactor(0.5)
    }
}

enum SubtitleStyleWindow {
    static let id = "subtitle-style"
}
