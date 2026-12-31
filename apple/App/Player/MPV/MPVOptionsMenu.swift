import SwiftUI
import NextupKit

/// Audio, subtitles (the file's own and downloaded), timing, speed and chapters in one system menu.
struct MPVOptionsMenu: View {
    let session: MPVSession
    @State private var episodes: [Episode] = []
    var timeline = false
    #if os(iOS)
    var landscapePills = false
    #endif

    var body: some View {
        #if os(iOS)
        if landscapePills {
            landscapeControls
        } else if timeline {
            timelineControls
        } else {
            options
        }
        #else
        if timeline { timelineControls } else { options }
        #endif
    }

    @ViewBuilder
    private var options: some View {
        Menu { optionsContent } label: {
            PlayerGlyph(symbol: "ellipsis")
        }
        .accessibilityLabel("Options")
        .menuStyle(.button)
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
    }

    @ViewBuilder
    private var optionsContent: some View {
        let player = session.player
        Menu("Playback Speed", systemImage: "gauge.with.dots.needle.67percent") {
            ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { value in
                Button { player.setSpeed(value) } label: { row(value == 1 ? "Normal" : String(format: "%gx", value), player.speed == value) }
            }
        }
        Button { withAnimation { player.fillsScreen.toggle() } } label: {
            Label(player.fillsScreen ? "Fit to Screen" : "Zoom to Fill",
                  systemImage: player.fillsScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
        }
        Section {
            ForEach(ExternalPlayer.options(for: session.request.url).filter { $0.name != "Browser" }) { option in
                Link(destination: option.url) { Label("Open in \(option.name)", systemImage: "arrow.up.forward.app") }
            }
            Button("Copy Stream Link", systemImage: "link") { Clipboard.copy(session.request.url.absoluteString) }
        }
    }

    var timelineControls: some View {
        let audio = session.player.tracks.filter { $0.kind == .audio }
        return HStack(spacing: 8) {
            timelineMenu("Subtitles", symbol: "captions.bubble") { subtitlesContent }
            if audio.count > 1 {
                timelineMenu("Audio", symbol: "waveform") { audioTracks(audio) }
            }
            if !session.chapters.isEmpty {
                timelineMenu("Chapters", symbol: "list.bullet.rectangle") { chapters }
            }
            if hasEpisodes {
                timelineMenu("Episodes", symbol: "rectangle.stack") { episodeChoices }
            }
        }
        .task(id: session.request.playbackKey) { await loadEpisodes() }
    }

    private var hasEpisodes: Bool { session.request.season != nil && !session.request.isClip }

    @ViewBuilder
    private var subtitlesContent: some View {
        subtitleTracks
        Divider()
        Menu("Subtitle Style", systemImage: "textformat") { subtitleAppearance }
        Menu("Subtitle Timing", systemImage: "timer") { subtitleTiming }
    }

    @ViewBuilder
    private func audioTracks(_ tracks: [MPVPlayer.Track]) -> some View {
        ForEach(tracks) { track in
            Button { session.player.select(track, kind: .audio) } label: { row(track.title, track.selected) }
        }
    }

    @ViewBuilder
    private var episodeChoices: some View {
        if episodes.isEmpty { Text("Episodes Unavailable") }
        ForEach(episodes) { episode in
            let current = episode.number == session.request.episode
            Button {
                Task { await session.play(episode: episode, finished: false) }
            } label: {
                row("\(episode.code) · \(episode.title)", current)
            }
            .disabled(current || session.isAdvancing)
        }
    }

    private func loadEpisodes() async {
        episodes = []
        let request = session.request
        guard let season = request.season, !request.isClip else { return }
        let result = await session.appModel.episodes(of: request.item, season: season)
        guard !Task.isCancelled, session.request.playbackKey == request.playbackKey else { return }
        episodes = result ?? []
    }

    #if os(iOS)
    /// This is deliberately separate from the icon-only toolbar on portrait and Mac.
    /// On a wide screen the actual track selections are visible at a glance. At larger
    /// accessibility sizes labels collapse to symbols; the complete menu names remain in VoiceOver.
    private var landscapeControls: some View {
        ViewThatFits(in: .horizontal) {
            landscapeRow(compact: false)
                .frame(maxWidth: .infinity)
            landscapeRow(compact: true)
                .frame(maxWidth: .infinity)
            ScrollView(.horizontal, showsIndicators: false) {
                landscapeRow(compact: true)
                    .padding(.horizontal, 2)
            }
        }
        .task(id: session.request.playbackKey) { await loadEpisodes() }
    }

    private func landscapeRow(compact: Bool) -> some View {
        let audio = session.player.tracks.filter { $0.kind == .audio }
        let selectedAudio = audio.first(where: \.selected)
        let selectedSubtitle = session.player.tracks.first { $0.kind == .sub && $0.selected }
        let audioLabel = trackLabel(selectedAudio, isAudio: true)
        let subtitleLabel = trackLabel(selectedSubtitle, isAudio: false)
        return HStack(spacing: 9) {
            if let next = session.nextEpisode, !session.request.isClip {
                Button {
                    session.showControls()
                    // Unlike an automatic credits advance, manually leaving early keeps the
                    // current episode's resume position rather than marking it watched.
                    Task {
                        if session.upNextVisible { await session.playNext() }
                        else { await session.skipToNext() }
                    }
                } label: {
                    pillLabel(session.upNextVisible ? "Play Now" : "Next Episode",
                              symbol: "forward.end.fill", compact: compact)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .disabled(session.isAdvancing)
                .accessibilityLabel(session.upNextVisible ? "Play next episode now" : "Next episode")
                .accessibilityHint(next.title)
                Spacer(minLength: 12)
            } else {
                Spacer(minLength: 0)
            }
            if hasEpisodes {
                pillMenu("Episodes", title: "Episodes", symbol: "rectangle.stack", compact: compact) { episodeChoices }
            }
            if !audio.isEmpty {
                pillMenu("Audio", title: audioLabel, symbol: "waveform", compact: compact,
                         value: selectedAudio?.title ?? "Not selected") { audioTracks(audio) }
            }
            pillMenu("Subtitles", title: subtitleLabel, symbol: "captions.bubble", compact: compact,
                     value: selectedSubtitle?.title ?? "Off", prominent: selectedSubtitle != nil) { subtitlesContent }
            pillMenu("Settings", title: "Settings", symbol: "gearshape", compact: compact) {
                optionsContent
                if !session.chapters.isEmpty {
                    Menu("Chapters", systemImage: "list.bullet.rectangle") { chapters }
                }
            }
        }
    }

    private func trackLabel(_ track: MPVPlayer.Track?, isAudio: Bool) -> String {
        guard let track else { return isAudio ? "Audio" : "Off" }
        guard let raw = track.language, !raw.isEmpty else { return isAudio ? "Audio" : "On" }
        let code = MPVPlayer.normalized(raw)
        guard !["und", "zxx", "mul"].contains(code), code.count == 2 || code.count == 3 else {
            return isAudio ? "Audio" : "On"
        }
        // This is an audio-track picker, not a rendition switch. Name it explicitly.
        return isAudio ? "Audio · \(code.uppercased())" : code.uppercased()
    }

    private func pillLabel(_ title: String, symbol: String, compact: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).font(.body.weight(.medium))
            if !compact { Text(title).font(.subheadline.weight(.semibold)).lineLimit(1) }
        }
        .padding(.horizontal, compact ? 13 : 15)
        .frame(minWidth: 44, minHeight: 44)
        .fixedSize(horizontal: true, vertical: false)
        .contentShape(.capsule)
    }

    private func pillMenu<Content: View>(_ accessibilityTitle: String, title: String, symbol: String,
                                          compact: Bool, value: String = "", prominent: Bool = false,
                                          @ViewBuilder content: () -> Content) -> some View {
        Menu(content: content) {
            pillLabel(title, symbol: symbol, compact: compact)
                .foregroundStyle(prominent ? .black : .white)
                .background(prominent ? Color.white : Color.clear, in: .capsule)
        }
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(value)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
    #endif

    private func timelineMenu<Content: View>(_ title: String, symbol: String,
                                              @ViewBuilder content: () -> Content) -> some View {
        Menu(content: content) {
            PlayerGlyph(symbol: symbol)
        }
        .accessibilityLabel(title)
        .help(title)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
    }

    @ViewBuilder
    private var subtitleTracks: some View {
        let player = session.player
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

    @ViewBuilder
    private var subtitleTiming: some View {
        ForEach([-1.0, -0.5, -0.1, 0.1, 0.5, 1.0], id: \.self) { step in
            Button(String(format: step < 0 ? "Earlier by %.1f s" : "Later by %.1f s", abs(step))) { session.subtitleDelay += step }
        }
        Button("Reset") { session.subtitleDelay = 0 }.disabled(session.subtitleDelay == 0)
    }

    @ViewBuilder
    private var chapters: some View {
        ForEach(session.chapters) { chapter in
            Button { session.seek(to: chapter.time) } label: {
                Text("\(chapter.title)  \(Self.clock(chapter.time))")
            }
        }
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
