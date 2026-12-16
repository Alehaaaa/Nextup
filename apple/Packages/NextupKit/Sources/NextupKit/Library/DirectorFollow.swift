import Foundation
import CryptoKit

/// Keep an unfollow as a dated entry so an offline device cannot restore an old follow.
public struct DirectorFollow: Codable, Equatable, Sendable {
    public var director: TMDBRef
    public var isFollowing: Bool
    public var updatedAt: Date

    public init(director: TMDBRef, isFollowing: Bool, updatedAt: Date) {
        self.director = director
        self.isFollowing = isFollowing
        self.updatedAt = updatedAt
    }

    public static func merged(_ records: [Self]) -> [Self] {
        var byID: [Int: Self] = [:]
        for record in records {
            if let current = byID[record.director.id] {
                if current.updatedAt > record.updatedAt { continue }
                if current.updatedAt == record.updatedAt, record.isFollowing || !current.isFollowing { continue }
            }
            byID[record.director.id] = record
        }
        return byID.values.sorted { $0.director.id < $1.director.id }
    }
}

extension NativeSync {
    public static func syncDirectorFollows(_ local: [DirectorFollow], client: WebDAVClient,
                                           folder: String) async throws -> [DirectorFollow] {
        let base = FlutterSync.join(folder, folderName)
        let path = FlutterSync.join(base, "director-follows.enc")
        let context = Data("nextup-native-director-follows-v1".utf8)
        for _ in 0..<5 {
            let remote = try await client.getRevision(path)
            if remote.data == nil, local.isEmpty { return [] }
            let key = try await sharedKey(client: client, base: base)
            let saved: [DirectorFollow]
            if let data = remote.data {
                guard let box = try? AES.GCM.SealedBox(combined: data),
                      let clear = try? AES.GCM.open(box, using: key, authenticating: context),
                      let decoded = try? JSONDecoder().decode([DirectorFollow].self, from: clear)
                else { throw Failure.damaged }
                saved = decoded
            } else { saved = [] }
            let resolved = DirectorFollow.merged(saved + local)
            if resolved == saved { return resolved }
            let box = try AES.GCM.seal(try JSONEncoder().encode(resolved), using: key, authenticating: context)
            guard let encrypted = box.combined else { throw Failure.damaged }
            if try await client.putRevision(path, data: encrypted, etag: remote.etag, exists: remote.data != nil) {
                return resolved
            }
        }
        throw Failure.contention
    }
}
