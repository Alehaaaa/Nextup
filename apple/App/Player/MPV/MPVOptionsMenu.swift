import SwiftUI
import NextupKit

/// Audio, subtitles (the file's own and downloaded), timing, speed and chapters in one system menu.
struct MPVOptionsMenu: View {
    let session: MPVSession
    var body: some View {
        let player = session.player
        Menu {
            let audio = player.tracks.filter { $0.kind == .audio }
            if audio.count > 1 {
                Menu("Audio", systemImage: "waveform") {
                    ForEach(audio) { track in
                        Button { player.select(track, kind: .audio) } label: { row(track.title, track.selected) }
                    }
                }
            }
            Menu("Subtitles", systemImage: "captions.bubble") {
                let subs = player.tracks.filter { $0.kind == .sub }
                Button { player.select(nil, kind: .sub) } label: { row("Off", !subs.contains(where: \.selected)) }
                ForEach(subs) { track in
                    Button { player.select(track, kind: .sub) } label: { row(track.title, track.selected) }
                }
                if !session.subtitleTracks.isEmpty {
                    Menu("Download Subtitles", systemImage: "arrow.down.circle") {
                        ForEach(session.subtitleTracks.map(\.lang).uniquedInOrder(), id: \.self) { code in
                            let tracks = session.subtitleTracks.filter { $0.lang == code }
                            Menu("\(SubtitleTrack.languageName(code)) (\(tracks.count))") {
                                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                                    Button { session.add(track) } label: { row("\(track.source) \(index + 1)", session.addedSubtitleID == track.id) }
                                }
                            }
                        }
                    }
                }
            }
            Menu("Subtitle Style", systemImage: "textformat") { subtitleAppearance }
            Menu("Subtitle Timing", systemImage: "timer") {
                ForEach([-1.0, -0.5, -0.1, 0.1, 0.5, 1.0], id: \.self) { step in
                    Button(String(format: step < 0 ? "Earlier by %.1f s" : "Later by %.1f s", abs(step))) { session.subtitleDelay += step }
                }
                Button("Reset") { session.subtitleDelay = 0 }.disabled(session.subtitleDelay == 0)
            }
            Menu("Playback Speed", systemImage: "gauge.with.dots.needle.67percent") {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { value in
                    Button { player.setSpeed(value) } label: { row(value == 1 ? "Normal" : String(format: "%gx", value), player.speed == value) }
                }
            }
            Button { withAnimation { player.fillsScreen.toggle() } } label: {
                Label(player.fillsScreen ? "Fit to Screen" : "Zoom to Fill",
                      systemImage: player.fillsScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            if !session.chapters.isEmpty {
                Menu("Chapters", systemImage: "list.bullet.rectangle") {
                    ForEach(session.chapters) { chapter in
                        Button { session.seek(to: chapter.time) } label: {
                            Text("\(chapter.title)  \(Self.clock(chapter.time))")
                        }
                    }
                }
            }
            Section {
                ForEach(ExternalPlayer.options(for: session.request.url).filter { $0.name != "Browser" }) { option in
                    Link(destination: option.url) { Label("Open in \(option.name)", systemImage: "arrow.up.forward.app") }
                }
                Button("Copy Stream Link", systemImage: "link") { Clipboard.copy(session.request.url.absoluteString) }
            }
        } label: {
            PlayerGlyph(symbol: "ellipsis")
        }
        .accessibilityLabel("Options")
        .menuStyle(.button)
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
    }

    @ViewBuilder
    private var subtitleAppearance: some View {
        let style = session.subtitleStyle
        Picker(selection: Binding(get: { session.subtitleStyle.preset }, set: { preset in
            guard let preset else { return }
            var updated = session.subtitleStyle
            preset.apply(to: &updated)
            session.subtitleStyle = updated
        })) {
            if style.preset == nil { Text("Custom").tag(nil as SubtitlePreset?) }
            ForEach(SubtitlePreset.allCases) { Text($0.label).tag(Optional($0)) }
        } label: { Label("Preset", systemImage: "swatchpalette") }
        Picker(selection: styleValue(\.sizeIndex, customizesPreset: false)) {
            ForEach(SubtitleStyle.sizes.indices, id: \.self) { Text("\(Int(SubtitleStyle.sizes[$0]))").tag($0) }
        } label: { Label("Text Size", systemImage: "textformat.size") }
        Picker(selection: styleValue(\.font)) {
            ForEach(SubtitleFont.allCases) { Text($0.label).tag($0) }
        } label: { Label("Font", systemImage: "textformat") }
        Toggle(isOn: styleValue(\.bold)) { Label("Bold", systemImage: "bold") }
        Toggle(isOn: styleValue(\.background)) { Label("Background Box", systemImage: "rectangle.fill") }
        Menu("Advanced", systemImage: "slider.horizontal.3") {
            subtitleColor("Text Color", \.textColor)
            subtitleColor("Outline Color", \.outlineColor)
            Picker("Outline Width", selection: styleValue(\.outlineSize)) {
                let widths = Array(Set([0.0, 1, 2, 2.5, 3.5, 5, style.outlineSize])).sorted()
                ForEach(widths, id: \.self) { Text($0, format: .number).tag($0) }
            }
            Picker("Shadow", selection: styleValue(\.shadow)) {
                let offsets = Array(Set([0.0, 1, 2, 2.5, 3, 5, style.shadow])).sorted()
                ForEach(offsets, id: \.self) { Text($0, format: .number).tag($0) }
            }
            subtitleOpacity("Shadow Opacity", \.shadowOpacity)
            if style.background {
                subtitleColor("Background Color", \.backgroundColor)
                subtitleOpacity("Background Opacity", \.backgroundOpacity)
            }
        }
        Divider()
        Picker(selection: styleValue(\.useScreenMargins, customizesPreset: false)) {
            Text("Bottom of Screen").tag(true)
            Text("Inside Video").tag(false)
        } label: { Label("Placement", systemImage: "captions.bubble") }
        Picker(selection: styleValue(\.position, customizesPreset: false)) {
            let positions = Array(Set([100.0, 95, 90, 85, 80, style.position])).sorted(by: >)
            ForEach(positions, id: \.self) { value in
                Text(value == 100 ? "Bottom" : "Raise \(Int(100 - value))%").tag(value)
            }
        } label: { Label("Vertical Offset", systemImage: "arrow.up.and.down") }
        Toggle(isOn: styleValue(\.overrideFileStyles, customizesPreset: false)) {
            Label("Apply Style to Styled Tracks", systemImage: "paintbrush")
        }
        Button("Reset Subtitle Style", systemImage: "arrow.counterclockwise") { session.subtitleStyle = SubtitleStyle() }
    }

    private func subtitleColor(_ title: String, _ key: WritableKeyPath<SubtitleStyle, String>) -> some View {
        let colors = [("White", "#FFFFFF"), ("Yellow", "#FFE14D"), ("Black", "#000000"),
                      ("Soft White", "#F2F2F2"), ("Charcoal", "#202020")]
        let current = session.subtitleStyle[keyPath: key]
        return Picker(title, selection: styleValue(key)) {
            if !colors.contains(where: { $0.1 == current }) { Text("Custom").tag(current) }
            ForEach(colors, id: \.1) { name, hex in Text(name).tag(hex) }
        }
    }

    private func subtitleOpacity(_ title: String, _ key: WritableKeyPath<SubtitleStyle, Double>) -> some View {
        let current = session.subtitleStyle[keyPath: key]
        let levels = Array(Set([0.0, 0.25, 0.5, 0.75, 1, current])).sorted()
        return Picker(title, selection: styleValue(key)) {
            ForEach(levels, id: \.self) { Text($0, format: .percent).tag($0) }
        }
    }

    private func styleValue<Value>(_ key: WritableKeyPath<SubtitleStyle, Value>,
                                   customizesPreset: Bool = true) -> Binding<Value> {
        Binding(get: { session.subtitleStyle[keyPath: key] }, set: { value in
            var style = session.subtitleStyle
            style[keyPath: key] = value
            if customizesPreset { style.preset = nil }
            session.subtitleStyle = style
        })
    }

    @ViewBuilder
    private func row(_ title: String, _ on: Bool) -> some View {
        if on { Label(title, systemImage: "checkmark") } else { Text(title) }
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(max(0, seconds).rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
