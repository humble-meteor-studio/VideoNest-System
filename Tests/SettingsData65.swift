// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import SwiftUI

@main @MainActor enum DataChecks65 {
    enum Failure: Error { case failed(String) }
    static func check(_ condition:Bool,_ why:String) throws {
        if !condition { throw Failure.failed(why) }
    }
    static func main() async {
        do { try await exercise() }
        catch { print("FAIL",error); exit(1) }
    }
    private static func exercise() async throws {
        let root = URL.currentDirectory().standardizedFileURL, profile = root.appending(path:"profile")
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path,
              ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == root.appending(path:"home").path,
              ReviewStore.storageDirectory.path.hasPrefix(profile.path) else { throw Failure.failed("isolated profile required") }
        let manager = FileManager.default
        func dir(_ name:String) throws -> URL {
            let folder = root.appending(path:name,directoryHint:.isDirectory)
            try manager.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            return folder
        }
        let cache = try dir("cache"), temp = try dir("playback")
        let empty = try SettingsStorage65.scan(cache:cache,temporary:temp)
        try check(empty.library == 0 && empty.proxies == 0 && empty.playback == 0,"empty")
        let thumbs = try dir("cache/Library/Previews-v1"), proxies = try dir("cache/Preview Proxies")
        let temporary = try dir("playback/VideoNest-System-" + UUID().uuidString)
        let original = root.appending(path:"Original.mp4")
        let content = Data(repeating:1,count:512)
        try content.write(to:original)
        try Data(count:24).write(to:thumbs.appending(path:"109"))
        try Data(count:16).write(to:cache.appending(path:"Library/Library-v1.plist"))
        try Data(count:11).write(to:proxies.appending(path:UUID().uuidString + ".mov"))
        try content.write(to:proxies.appending(path:"Not-a-proxy.mov"))
        try manager.createSymbolicLink(at:proxies.appending(path:UUID().uuidString + ".mov"),withDestinationURL:original)
        try content.write(to:temporary.appending(path:"Original.mov"))
        try Data(count:72).write(to:temporary.appending(path:"Playback.mp4"))
        try Data(count:9).write(to:temporary.appending(path:"Preview.mov"))
        try content.write(to:temp.appending(path:"Playback.mp4"))
        let measurement = try SettingsStorage65.scan(cache:cache,temporary:temp)
        try check(measurement.library == 40 && measurement.proxies == 11 && measurement.playback == 81,"storage")
        let spoof = temp.appending(path:"VideoNest-System-"+UUID().uuidString)
        try manager.createSymbolicLink(at:spoof,withDestinationURL:temporary)
        let unsafe = try SettingsStorage65.scan(cache:cache,temporary:temp)
        try check(unsafe.playback == nil,"followed directory link")
        print("PASS known cache and temporary files, unrelated data ignored, symlink directory unavailable")

        let defaults = UserDefaults.standard
        defaults.set([String](),forKey:SequenceDependencies.foldersKey)
        let live = try dir("profiles/VideoNest 10.0 Development 77")
        let earlier = try dir("profiles/VideoNest 9.0 Development 75/NLE Projects/References")
        let record = earlier.appending(path:"Test.json")
        let file = root.appending(path:"Test.vnedit")
        try content.write(to:file)
        var st = stat()
        try check(lstat(file.path,&st)==0,"test project")
        let ref = NLEReference(url:file,draft:false,stamp:try .init(st),paths:[NLEReference.key(original)])
        let data = try JSONEncoder().encode(ref)
        try data.write(to:record)
        let protection = SequenceDependencies(directory:live,preferences:true,active:{[]})
        defaults.set(false,forKey:SequenceDependencies.legacyKey)
        try protection.check(original)
        defaults.set(true,forKey:SequenceDependencies.legacyKey)
        do {
            try protection.check(original)
            throw Failure.failed("prior project ignored")
        } catch let warning as SequenceDependencies.Warning {
            try check(!warning.affected.isEmpty && !warning.unchecked,"unrelated warning")
        }
        try check(try Data(contentsOf:record) == data && manager.contentsOfDirectory(atPath:earlier.path) == ["Test.json"],"prior index changed")
        defaults.set(false,forKey:SequenceDependencies.legacyKey)
        try protection.check(original)
        print("PASS 77 opt-in checks a synthetic 75 index only when requested, no index changes")

        let player = Playback()
        let rows = SettingsData65.rows(player)
        let folderList = [root.path]
        defaults.set(true,forKey:SequenceDependencies.legacyKey)
        defaults.set(folderList,forKey:SequenceDependencies.foldersKey)
        defaults.set(true,forKey:"homeHidePreviews")
        try check(player.reviews.setStatus(.keep,for:original),"rating")
        player.reviews.save(ReviewSession(file:original,position:1,sort:"test",search:"",reviewFilter:nil,
                                         smartFilters:nil,sidebarVisible:false),for:root)
        player.reviews.flush()
        try check(player.reviews.session(for:root) != nil,"history")
        let proxy = SequenceProxyController.shared
        proxy.setLimit(17)
        try check(proxy.limit == 17,"proxy change")
        for page in [SettingsPage65.storage,.protection,.advanced] { SettingsCatalog65.reset(page,in:rows) }
        try check(proxy.limit == NLEProxyCache.defaultLimit,"proxy reset")
        try check(defaults.bool(forKey:SequenceDependencies.legacyKey) &&
                  defaults.stringArray(forKey:SequenceDependencies.foldersKey) == folderList,"protection reset")
        try check(!defaults.bool(forKey:"homeHidePreviews"),"history visibility reset")
        try check(player.reviews.status(for:original) == .keep && player.reviews.session(for:root) != nil,"reset erased data")
        defaults.set(true,forKey:"resumeFolder")
        player.reviews.clearHistory { defaults.set(false,forKey:"resumeFolder") }
        player.reviews.flush()
        try check(!defaults.bool(forKey:"resumeFolder") && player.reviews.session(for:root) == nil &&
                  player.reviews.status(for:original) == .keep,"clear history")
        player.clearRatings()
        player.reviews.flush()
        let final = try Data(contentsOf:original)
        try check(player.reviews.status(for:original) == .unreviewed && final == content,"review")
        print("PASS resets preserve folder checks, history and ratings. Explicit erase actions leave the original intact.")
    }
}
