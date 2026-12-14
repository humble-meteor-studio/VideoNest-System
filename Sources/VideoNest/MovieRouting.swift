// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension VirtualRemux: MovieBytes {}

extension LocalMovie {
    @concurrent static func open(_ source: URL, stamp: CacheStamp, route: ContainerRoute,
                                 videoOnly: Bool) async throws -> LocalMovie? {
        if route == .asf {
            let input = try await ASFContainer.index(source, videoOnly: videoOnly)
            return try LocalMovie(input: input, source: source, stamp: stamp)
        }
        let input = try await VirtualRemux.open(source, route: route, videoOnly: videoOnly)
        return try LocalMovie(input: input, source: source, stamp: stamp, mp4: route == .matroska)
    }
}
extension ASFContainer.Indexed: MovieBytes {}
