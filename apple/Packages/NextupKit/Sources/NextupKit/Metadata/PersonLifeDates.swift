import Foundation

public enum PersonLifeDates {
    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    /// Keep a provider's date-only value on the same calendar day in every time zone.
    public static func parse(_ raw: String?) -> Date? {
        guard let raw, raw.count == 10 else { return nil }
        let format = DateFormatter()
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        guard let result = format.date(from: raw), format.string(from: result) == raw else { return nil }
        return result
    }

    public static func age(born: Date?, died: Date?, now: Date = Date()) -> Int? {
        guard let born else { return nil }
        let start = calendar.startOfDay(for: born)
        let end = calendar.startOfDay(for: died ?? now)
        guard start <= end, end <= calendar.startOfDay(for: now) else { return nil }
        return calendar.dateComponents([.year], from: start, to: end).year
    }
}

public struct PersonReference: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        case website, imdb = "IMDb", instagram = "Instagram", x = "X", facebook = "Facebook"
        case wikidata = "Wikidata", tmdb = "TMDB"
    }

    public let kind: Kind
    public let url: URL
    public var id: Kind { kind }

    public static func make(tmdbID: Int, homepage: String? = nil, imdb: String? = nil,
                            instagram: String? = nil, x: String? = nil, facebook: String? = nil,
                            wikidata: String? = nil) -> [Self] {
        func token(_ value: String?, _ pattern: String) -> String? {
            guard let value, value.count <= 100,
                  value.range(of: pattern, options: .regularExpression) == value.startIndex..<value.endIndex
            else { return nil }
            return value
        }

        func reference(_ kind: Kind, _ base: String, _ id: String?) -> Self? {
            guard let id, let url = URL(string: base + id) else { return nil }
            return Self(kind: kind, url: url)
        }

        let website: Self? = homepage.flatMap { raw in
            guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  components.scheme?.lowercased() == "https",
                  let host = components.host, host.contains("."),
                  components.user == nil, components.password == nil else { return nil }
            return Self(kind: .website, url: url)
        }

        return [
            website,
            reference(.imdb, "https://www.imdb.com/name/", token(imdb, "nm[0-9]+")),
            reference(.instagram, "https://www.instagram.com/", token(instagram, "[A-Za-z0-9_][A-Za-z0-9_.]*")),
            reference(.x, "https://x.com/", token(x, "[A-Za-z0-9_]{1,15}")),
            reference(.facebook, "https://www.facebook.com/", token(facebook, "[A-Za-z0-9][A-Za-z0-9.]*")),
            reference(.wikidata, "https://www.wikidata.org/wiki/", token(wikidata, "Q[0-9]+")),
            reference(.tmdb, "https://www.themoviedb.org/person/", tmdbID > 0 ? String(tmdbID) : nil)
        ].compactMap { $0 }
    }
}
