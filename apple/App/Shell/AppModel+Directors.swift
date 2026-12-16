import Foundation
import NextupKit

extension AppModel {
    var followedDirectors: [TMDBRef] { directorFollows.filter(\.isFollowing).map(\.director) }

    func isFollowingDirector(_ id: Int) -> Bool {
        directorFollows.contains { $0.director.id == id && $0.isFollowing }
    }

    func toggleDirectorFollow(_ director: TMDBRef) {
        let last = directorFollows.first { $0.director.id == director.id }
        let now = max(Date(), (last?.updatedAt ?? .distantPast).addingTimeInterval(0.001))
        let ref = TMDBRef(id: director.id, name: director.name, imageURL: director.imageURL ?? last?.director.imageURL,
                          role: director.role ?? last?.director.role)
        let change = DirectorFollow(director: ref, isFollowing: last?.isFollowing != true, updatedAt: now)
        directorFollows = DirectorFollow.merged(directorFollows + [change])
        profileSyncRequest += 1
    }
}
