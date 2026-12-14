import Foundation

/// What a stream is, read from the free text addons put in `name`, `title` and `description`
/// (Torrentio, Comet, MediaFusion and friends all use the same release-name vocabulary).
public struct StreamTraits: Hashable, Sendable {
    public enum Cache: String, Sendable { case cached, notCached, unknown }

    public var quality: StreamQuality
    /// "DV", "HDR10+", "HDR10", "HDR".
    public var hdr: [String] = []
    /// "HEVC", "AV1", "AVC".
    public var codec: String?
    /// "Atmos", "TrueHD", "DTS-HD MA", "DTS", "DD+", "DD", "AAC", plus "7.1"/"5.1".
    public var audio: [String] = []
    /// "REMUX", "BluRay", "WEB-DL", "WEBRip", "HDTV", "CAM".
    public var source: String?
    public var container: String?
    public var seeders: Int?
    public var sizeBytes: Int64?
    public var cache: Cache = .unknown
    /// Flags found in the text (🇬🇧, 🇪🇸…) or language words ("Multi", "Dual Audio").
    public var languages: [String] = []
    /// Language tags explicitly identified by the addon as audio or subtitle hints.
    public var audioLanguages: [String] = []
    public var subtitleLanguages: [String] = []
    /// Release group, when the filename ends with "-GROUP".
    public var group: String?

    /// Camera and telesync copies, hidden by default.
    public var isLowQualitySource: Bool { source == "CAM" || source == "TS" }

    public init(stream: StremioStream) {
        let name = stream.name ?? ""
        let text = stream.releaseText
        let lower = text.lowercased()
        func has(_ pattern: String) -> Bool {
            lower.range(of: pattern, options: .regularExpression) != nil
        }

        quality = stream.quality
        sizeBytes = stream.sizeBytes

        if has(#"\b(dv|dovi|dolby[ ._-]?vision)\b"#) { hdr.append("DV") }
        if has(#"hdr10\+|hdr10plus"#) { hdr.append("HDR10+") }
        else if has(#"\bhdr10\b"#) { hdr.append("HDR10") }
        else if has(#"\bhdr\b"#) { hdr.append("HDR") }

        if has(#"\b(hevc|x265|h\.?265)\b"#) { codec = "HEVC" }
        else if has(#"\bav1\b"#) { codec = "AV1" }
        else if has(#"\b(avc|x264|h\.?264)\b"#) { codec = "AVC" }

        if has(#"\batmos\b"#) { audio.append("Atmos") }
        if has(#"\btruehd\b"#) { audio.append("TrueHD") }
        if has(#"dts[ ._-]?hd[ ._-]?ma|dts[ ._-]?x\b"#) { audio.append("DTS-HD") }
        else if has(#"\bdts\b"#) { audio.append("DTS") }
        if has(#"\b(ddp|dd\+|e-?ac-?3)"#) { audio.append("DD+") }
        else if has(#"\b(dd|ac-?3)\b"#) { audio.append("DD") }
        if audio.isEmpty, has(#"\baac\b"#) { audio.append("AAC") }
        if has(#"\b7[ .]1\b"#) { audio.append("7.1") } else if has(#"\b5[ .]1\b"#) { audio.append("5.1") }

        if has(#"\bremux\b"#) { source = "REMUX" }
        else if has(#"\b(blu-?ray|bdrip|brrip)\b"#) { source = "BluRay" }
        else if has(#"\bweb[ ._-]?dl\b"#) { source = "WEB-DL" }
        else if has(#"\bweb-?rip\b"#) { source = "WEBRip" }
        else if has(#"\bhdtv\b"#) { source = "HDTV" }
        else if has(#"\b(cam|camrip|hdcam)\b"#) { source = "CAM" }
        else if has(#"\b(telesync|hdts|ts|tc)\b"#) && !has(#"\bm2ts\b"#) { source = "TS" }

        if let ext = stream.behaviorHints?.filename.map({ ($0 as NSString).pathExtension.lowercased() }), !ext.isEmpty {
            container = ext.uppercased()
        } else if has(#"\.mkv\b|\bmkv\b"#) { container = "MKV" } else if has(#"\.mp4\b"#) { container = "MP4" }

        seeders = Self.firstInt(after: ["👤", "👥", "seeders:", "seeds:", "s:"], in: text)

        // Debrid addons mark cached results in the name: "[RD+]", "RD⚡", "[TB+]", "⚡", "Instant".
        let tag = name.uppercased()
        if tag.contains("⚡") || tag.range(of: #"\[(RD|TB|AD|PM|DL|OC|ED|PP)\+\]"#, options: .regularExpression) != nil
            || tag.contains("INSTANT") || tag.contains("CACHED") {
            cache = .cached
        } else if tag.range(of: #"\[(RD|TB|AD|PM|DL|OC|ED|PP)( DOWNLOAD)?\]"#, options: .regularExpression) != nil
                    || tag.contains("⏳") || tag.contains("UNCACHED") {
            cache = .notCached
        }

        let scalars = Array(text.unicodeScalars)
        var found: [String] = []
        var i = 0
        while i + 1 < scalars.count {
            if (0x1F1E6...0x1F1FF).contains(scalars[i].value), (0x1F1E6...0x1F1FF).contains(scalars[i + 1].value) {
                let flag = String(scalars[i]) + String(scalars[i + 1])
                if !found.contains(flag) { found.append(flag) }
                i += 2
            } else { i += 1 }
        }
        if has(#"\bmulti\b"#) { found.append("Multi") }
        if has(#"dual[ ._-]?audio"#) { found.append("Dual Audio") }
        let tracks = SourceTrackLanguages.parse(text)
        audioLanguages = tracks.audio
        subtitleLanguages = tracks.subtitles
        // These flags are redundant only when the source explicitly labeled Portuguese.
        if (audioLanguages + subtitleLanguages).contains(where: { $0 == "pt" || $0.hasPrefix("pt-") }) {
            found.removeAll { $0 == "🇧🇷" || $0 == "🇵🇹" }
        }
        languages = found

        if let file = stream.behaviorHints?.filename ?? stream.title?.components(separatedBy: "\n").first,
           let match = file.range(of: #"-([A-Za-z0-9]{2,12})(\.[a-z0-9]{2,4})?$"#, options: .regularExpression) {
            group = String(file[match]).dropFirst().components(separatedBy: ".").first
        }
    }

    /// Short chips for the source row, most telling first.
    public var badges: [String] {
        var out: [String] = []
        out += hdr
        if let codec { out.append(codec) }
        if let source { out.append(source) }
        out += audio
        if let container, container != "MP4" { out.append(container) }
        return out
    }

    static func firstInt(after markers: [String], in text: String) -> Int? {
        for marker in markers {
            guard let range = text.range(of: marker, options: .caseInsensitive) else { continue }
            let digits = text[range.upperBound...].drop(while: { $0 == " " }).prefix(while: \.isNumber)
            if let value = Int(digits) { return value }
        }
        return nil
    }
}

/// Interprets addon labels, not the actual embedded media tracks. Unqualified flags
/// and "Dual Audio"/"Multi" never imply a known language for either track type.
private enum SourceTrackLanguages {
    private static let english = Locale(identifier: "en_US_POSIX")
    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: english)
    }

    private static let aliases: [String: String] = {
        var names: [String: String] = [:]
        for language in Locale.LanguageCode.isoLanguageCodes {
            let code = language.identifier.lowercased()
            guard code.count == 2 else { continue }
            names[code] = code
            for locale in [english, Locale(identifier: code)] {
                if let name = locale.localizedString(forLanguageCode: code) {
                    names[fold(name)] = code
                }
            }
        }
        names.merge([
            "eng": "en", "spa": "es", "esp": "es", "castellano": "es",
            "latino": "es-419", "latam": "es-419", "es-419": "es-419",
            "fra": "fr", "fre": "fr", "deu": "de", "ger": "de", "ita": "it",
            "por": "pt", "pob": "pt-BR", "pt-br": "pt-BR", "ptbr": "pt-BR",
            "pt-pt": "pt-PT", "ptpt": "pt-PT", "jpn": "ja", "jp": "ja",
            "kor": "ko", "kr": "ko", "zho": "zh", "chi": "zh",
            "mandarin": "cmn", "cantonese": "yue", "rus": "ru", "ara": "ar",
            "hin": "hi", "cat": "ca", "euskara": "eu", "ukr": "uk",
            "🇧🇷": "pt-BR", "🇵🇹": "pt-PT", "🇪🇸": "es", "🇫🇷": "fr",
            "🇩🇪": "de", "🇮🇹": "it", "🇯🇵": "ja", "🇰🇷": "ko",
            "🇬🇧": "en", "🇺🇸": "en", "🇨🇳": "zh"
        ], uniquingKeysWith: { _, preferred in preferred })
        return names
    }()

    private static let languages = "(?:" + aliases.keys.sorted {
        $0.count == $1.count ? $0 < $1 : $0.count > $1.count
    }.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")"
    private static let audio = #"(?:audio|音声|音轨|오디오|dub(?:bed)?|dublad[oa]s?|dublagem|doblad[oa]s?|doblaje|doublee?|synchronisiert)"#
    private static let subtitles = #"(?:字幕|자막|subs?|subtitles?|subtitul(?:os|ad[oa]s?)|legendas?|legendad[oa]s?|sous-titres?|untertitel|sottotitoli)"#
    private static let portugueseShorthand = #"(?:dublad[oa]s?|dublagem|legendad[oa]s?)"#
    private static let markers = "(?:" + audio + "|" + subtitles + ")"
    private static let boundary = #"(?<![\p{L}\p{N}])"#
    private static let end = #"(?![\p{L}\p{N}])"#
    private static let gap = #"[ ._\-]{1,8}"#
    private static let listSeparator = #"[ \t]*[,/+&][ \t]*"#
    private static let regions = Set(Locale.Region.isoRegions.map { $0.identifier })
    private static let token = #"(?:[a-z]{2}[-_](?:[a-z]{2}|419)|"# + languages + ")" + end
    private static let list = token + "(?:" + listSeparator + token + "){0,7}"
    private static let labels = try! NSRegularExpression(pattern:
        // Marked headings may carry a list. Unpunctuated hints get only one language.
        boundary + "(" + markers + #")[ \t]*[:=：][ \t]*("# + list + ")"
        + "|" + boundary + "(" + token + ")" + gap + "(" + markers + ")" + end
        + #"|(?:^|[•|;+\n(\[])[ \t]*("# + markers + ")" + gap + "(" + token + ")"
        + "|" + boundary + "(" + portugueseShorthand + ")" + end)
    private static let split = try! NSRegularExpression(pattern: listSeparator)
    private static let audioMarker = try! NSRegularExpression(pattern: "^" + audio + "$")

    private static func languageTag(_ token: String) -> String? {
        if let known = aliases[token] { return known }
        let parts = token.split(whereSeparator: { $0 == "-" || $0 == "_" })
        guard parts.count == 2, aliases[String(parts[0])] == String(parts[0]) else { return nil }
        let region = parts[1].uppercased()
        guard regions.contains(region) || region == "419" else { return nil }
        return "\(parts[0])-\(region)"
    }

    static func parse(_ text: String) -> (audio: [String], subtitles: [String]) {
        let folded = fold(String(text.prefix(8_192)))
        let line = folded as NSString
        let range = NSRange(location: 0, length: line.length)
        var audio: [String] = []
        var subtitles: [String] = []
        func add(_ code: String, to track: inout [String]) {
            guard !track.contains(code) else { return }
            if code.contains("-") {
                let baseCode = String(code.prefix(while: { $0 != "-" }))
                track.removeAll { $0 == baseCode }
            } else if track.contains(where: { $0.hasPrefix(code + "-") }) { return }
            track.append(code)
        }

        for match in labels.matches(in: folded, range: range) {
            if match.range(at: 7).location != NSNotFound {
                // Some Portuguese addons use these words as standalone track hints.
                if line.substring(with: match.range(at: 7)).hasPrefix("dub") {
                    add("pt", to: &audio)
                } else {
                    add("pt", to: &subtitles)
                }
                continue
            }
            let markerGroup = match.range(at: 1).location != NSNotFound ? 1
                : (match.range(at: 4).location != NSNotFound ? 4 : 5)
            let languageGroup = markerGroup == 5 ? 6 : (markerGroup == 4 ? 3 : 2)
            let marker = line.substring(with: match.range(at: markerGroup))
            let codes = line.substring(with: match.range(at: languageGroup))
            let isAudio = audioMarker.firstMatch(in: marker, range: NSRange(location: 0, length: marker.utf16.count)) != nil
            // Require a complete alias, rather than matching words embedded in names.
            let pieces = split.stringByReplacingMatches(in: codes, range: NSRange(location: 0, length: codes.utf16.count),
                                                        withTemplate: "\u{001F}").components(separatedBy: "\u{001F}")
            for piece in pieces {
                guard let code = languageTag(piece) else { continue }
                if isAudio { add(code, to: &audio) } else { add(code, to: &subtitles) }
            }
        }

        return (audio, subtitles)
    }
}

public extension StremioStream {
    var traits: StreamTraits { StreamTraits(stream: self) }
}
