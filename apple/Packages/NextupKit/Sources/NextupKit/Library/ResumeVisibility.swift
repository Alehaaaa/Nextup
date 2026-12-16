import Foundation

/// A user intent, separate from playback and watched history. An Undo is a newer visible record.
public struct ResumeVisibility: Codable, Equatable, Sendable {
    public var item: MediaItem
    public var hidden: Bool
    public var updatedAt: Date

    public init(item: MediaItem, hidden: Bool, updatedAt: Date = Date()) {
        // Only the title identity belongs in this record, never links or account data.
        self.item = MediaItem(kind: item.kind, tmdbID: item.tmdbID, imdbID: item.imdbID,
                              title: item.title, year: item.year)
        self.hidden = hidden
        self.updatedAt = updatedAt
    }

    public static func merged(_ values: [Self]) -> [Self] {
        let sorted = values.sorted { a, b in
            if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            if a.hidden != b.hidden { return a.hidden }
            return a.item.id < b.item.id
        }
        var result: [Self] = []
        for value in sorted {
            if let index = result.firstIndex(where: { $0.item.isSameTitle(as: value.item) }) {
                result[index].item = result[index].item.filled(from: value.item)
            } else {
                result.append(value)
            }
        }
        return result
    }
}
