// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import SwiftUI
import AppKit
import UniformTypeIdentifiers

@main @MainActor enum CheckSettings65 {
    static func main() async throws {
        let root = URL.currentDirectory().standardizedFileURL, env = ProcessInfo.processInfo.environment
        precondition(env["VIDEONEST_REGRESSION_DIR"] == root.appending(path:"profile").path &&
                     env["CFFIXED_USER_HOME"] == root.appending(path:"home").path &&
                     ReviewStore.storageDirectory.path.hasPrefix(root.path + "/"))
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named:.darkAqua)
        PlayerPreferences.registerDefaults()
        let player = Playback(), d = UserDefaults.standard
        let owner = NSPanel(contentRect:NSRect(x:0,y:0,width:400,height:300),styleMask:[.nonactivatingPanel],backing:.buffered,defer:false)
        VideoDisplays.shared.attach(owner, to:player)
        defer { owner.orderOut(nil) }
        precondition(d.object(forKey:SequenceDependencies.foldersKey) == nil)
        let rows = SettingsCatalog65.make(player)
        let pages = SettingsPage65.groups.flatMap { $0.1 }
        precondition(pages.count == 13 && Set(pages) == Set(SettingsPage65.allCases))
        precondition(Set(rows.map(\.id)).count == rows.count)
        precondition(Set(rows.map(\.page)) == Set(pages))
        let search = { (q:String) in SettingsCatalog65.search(rows,text:q,page:.general) }
        precondition(search("  ARCHeologY_NoMaTcH ").isEmpty)
        precondition(search("  fOLder  Archive ").contains { $0.id == PlayerPreferences.archiveFolder })
        precondition(search("  ").allSatisfy { $0.page == .general })
        precondition(search("proxy").contains { $0.page == .studio || $0.page == .storage })
        let groups = FinderPlayer65.groups
        let selectable = groups.compactMap { FinderPlayer65.type(for:$0) }
        precondition(Set(selectable).count == groups.count)
        precondition(Set(selectable) == Set(FinderPlayer65.video.compactMap { UTType(filenameExtension:$0) }))
        precondition(FinderPlayer65.type(for:"mp3") == nil && FinderPlayer65.type(for:"vnedit") == nil)
        precondition(!FinderPlayer65.canChange(Bundle.main.bundleURL))
        precondition(search("Finder mkv").contains { $0.id == "finder.player" && $0.reset == nil })
        print("PASS Finder groups, user-only defaults, changes locked outside Applications")
        d.set("studio",forKey:"home.startSection")
        d.set(true,forKey:"resumeFolder")
        d.set(true,forKey:"sidebarPinned")
        d.set(2000,forKey:"player.edgeDelayMS")
        d.set(root,forKey:ProjectSetupModel.folderKey)
        SettingsCatalog65.reset(.general,in:rows)
        precondition(!d.bool(forKey:"resumeFolder") && d.bool(forKey:"sidebarPinned") && d.integer(forKey:"player.edgeDelayMS") == 2000)
        rows.first { $0.id == "sidebarPinned" }!.reset!()
        precondition(!d.bool(forKey:"sidebarPinned") && d.integer(forKey:"player.edgeDelayMS") == 2000)
        SettingsCatalog65.reset(.appearance,in:rows)
        precondition(d.url(forKey:ProjectSetupModel.folderKey) != nil)
        SettingsCatalog65.reset(.studio,in:rows)
        precondition(d.url(forKey:ProjectSetupModel.folderKey) == nil)
        print("PASS search, isolated resets and \(rows.count) distinct rows")
        for (page,query,w,h) in pages.map({ ($0,"",974,706) }) + [(.playback,"",760,480),(.general,"archive",760,480),(.review,"",760,480),(.audio,"zzz_nomatch",760,480)] {
            let frame = NSRect(x:-30000,y:-30000,width:w,height:h)
            let panel = NSPanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.alphaValue = 0
            panel.hidesOnDeactivate = false
            let host = NSHostingView(rootView:PlayerSettings(playback:player,initial:page,search:query).environment(\.colorScheme,.dark))
            panel.contentView = host
            panel.setContentSize(frame.size)
            panel.orderFrontRegardless()
            try await Task.sleep(for:.milliseconds(230))
            host.layoutSubtreeIfNeeded()
            let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:w,pixelsHigh:h,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
            host.cacheDisplay(in:host.bounds,to:rep)
            try rep.representation(using:.png,properties:[:])!.write(to:root.appending(path:"\(page.anchor)-\(w)\(query).png"))
            print(page.id,query,host.bounds.size)
            precondition(host.bounds.size == frame.size)
            panel.orderOut(nil)
            panel.contentView = nil
        }
        let folder = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let source = try String(contentsOf:folder.appending(path:"index.html"),encoding:.utf8)
        for page in pages {
            let link = page.guideURL(in:folder)!
            precondition(link.fragment == page.anchor && source.components(separatedBy:"id=\"\(page.anchor)\"").count == 2, page.anchor)
        }
        print("PASS 13 Settings pages, compact layouts, search, guide links")
    }
}
