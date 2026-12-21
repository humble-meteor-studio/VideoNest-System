// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import SwiftUI
import AppKit
import AVFoundation

@main @MainActor enum CheckSettingsMedia65 {
    struct Fault: Error { let message: String }
    static func check(_ pass: Bool, _ why: String) throws {
        if !pass { throw Fault(message: why) }
    }
    static func main() async {
        do { try await exercise() }
        catch { print("FAIL", error); exit(1) }
    }
    static func exercise() async throws {
        let root = URL.currentDirectory().standardizedFileURL, env = ProcessInfo.processInfo.environment
        try check(env["VIDEONEST_REGRESSION_DIR"] == root.appending(path:"profile").path &&
                  env["CFFIXED_USER_HOME"] == root.appending(path:"home").path &&
                  ReviewStore.storageDirectory.path.hasPrefix(root.path + "/"),"isolated profile")
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        let playback = Playback(), defaults = UserDefaults.standard
        let rows = SettingsMedia65.rows(playback)
        let resettable = rows.filter { $0.reset != nil }
        try check(resettable.count == 8 && resettable.allSatisfy{ !$0.changed },"initial defaults")
        defaults.set(150, forKey:"audioDelayMS")
        defaults.set("sv",forKey:PlayerPreferences.preferredAudioLanguage)
        defaults.set("sv",forKey:PlayerPreferences.preferredSubtitleLanguage)
        defaults.set(false,forKey:PlayerPreferences.loadMatchingSubtitles)
        defaults.set(5,forKey:VideoDisplays.badgeDurationKey)
        defaults.set(true,forKey:"displayMetadataFolder")
        defaults.set(true,forKey:PlayerSubtitleLabel.contrastKey)
        defaults.set("Extra large",forKey:PlayerSubtitleLabel.sizeKey)
        try check(resettable.allSatisfy(\.changed),"changed values")
        let prior = PlaybackPolicy()
        try check(prior.delayMS == 150,"audio delay")
        SettingsCatalog65.reset(.audio,in:rows)
        try check(prior.delayMS == 150 && PlaybackPolicy().delayMS == 0 &&
                  defaults.string(forKey:PlayerPreferences.preferredAudioLanguage) == nil,"next open")
        try check(VideoDisplays.badgeDuration == 5 && defaults.bool(forKey:"displayMetadataFolder"),"reset leaked")
        print("PASS audio reset, next-open policy, other categories preserved")
        let media = root.appending(path:"Lake.mp4")
        let file = root.appending(path:"Lake.sv.srt")
        let cue = "1\n00:00:00,000 --> 00:00:02,000\nHej!\n"
        try cue.write(to:file,atomically:true,encoding:.utf8)
        try cue.write(to:root.appending(path:"Lake.en.srt"),atomically:true,encoding:.utf8)
        let player = SubtitlePlayback(player:AVPlayer(),onReadError:{},trackCleanup:{_ in})
        player.open(media)
        for _ in 0..<60 where player.options.isEmpty { try await Task.sleep(for:.milliseconds(25)) }
        try check(player.options.count == 4 && player.selection == .automatic,"matching off and manual choice")
        player.reset()
        rows.first{$0.id == "subtitles.match"}?.reset?()
        player.externalTime = { 1.0 }
        player.open(media)
        for _ in 0..<60 where player.text.isEmpty { try await Task.sleep(for:.milliseconds(25)) }
        try check(player.selection == .external(file) && player.text == "Hej!","Swedish subtitle")
        player.reset()
        let subtitle = NSHostingView(rootView:PlayerSubtitleLabel(text:"The lake"))
        let large = subtitle.fittingSize.height
        SettingsCatalog65.reset(.subtitles,in:rows)
        try await Task.sleep(for:.milliseconds(100))
        let normal = NSHostingView(rootView:PlayerSubtitleLabel(text:"The lake")).fittingSize.height
        try check(large > normal && defaults.bool(forKey:PlayerPreferences.loadMatchingSubtitles),"subtitle size/reset")
        print("PASS manual subtitle option, automatic Swedish match, text heights",large,normal)
        let displays = VideoDisplays.shared
        let panel = NSPanel(contentRect: NSRect(x:-30000,y:-30000,width:520,height:280),
                            styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        displays.attach(panel,to:playback)
        let before = displays.assignments
        try check(!displays.screens.isEmpty && before.isEmpty,"displays")
        let menu = NSMenu()
        displays.menuNeedsUpdate(menu)
        try check(menu.items.contains{ $0.title == "Audio · " + displays.systemOutputDescription },"audio status")
        for pane in ["Sound","Displays"] {
            let url = URL(string:"x-apple.systempreferences:com.apple.\(pane)-Settings.extension")!
            try check(NSWorkspace.shared.urlForApplication(toOpen:url) != nil,"settings URL handler")
        }
        SettingsCatalog65.reset(.displays,in:rows)
        try check(displays.assignments == before && VideoDisplays.badgeDuration == 2 &&
                  !defaults.bool(forKey:"displayMetadataFolder") && resettable.allSatisfy{ !$0.changed },"display reset")
        print("PASS screens",displays.screens.count,"audio label, settings URL handler, badges and path reset. No routing changes.")
    }
}
