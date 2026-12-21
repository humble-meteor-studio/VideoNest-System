// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import AppKit

@MainActor @main enum ShortcutChecks65 {
    enum Failure: Error { case failed(String) }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure.failed(why) }
    }
    static func checkRecorder() throws {
        let window = NSWindow(contentRect: NSRect(x:0,y:0,width:150,height:50), styleMask:.titled,
                              backing:.buffered,defer:false)
        let button = ArchiveKeyRecorder.RecorderButton(frame: NSRect(x:0,y:0,width:120,height:24))
        window.contentView?.addSubview(button)
        var recorded: String?
        button.key = ""
        button.onRecording = { recorded = $0 }
        func send(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            guard let event = NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:flags,
                timestamp:0, windowNumber:window.windowNumber, context:nil, characters:text,
                charactersIgnoringModifiers:text, isARepeat:false, keyCode:code)
            else { throw Failure.failed("key event") }
            button.keyDown(with:event)
        }
        try check(button.title == "Unassigned","empty label")
        button.startRecording()
        try send("b",11,.command)
        try send("\u{1B}",53)
        try check(recorded == nil && button.title == "Unassigned","modifier and cancel")
        button.startRecording()
        try send("b",11)
        try check(recorded == "b" && button.title == "B","record key")
        print("PASS recorder, modified key ignored, Escape, unassigned label")
    }
    static func main() throws {
        let root = URL.currentDirectory().standardizedFileURL
        let env = ProcessInfo.processInfo.environment
        guard env["VIDEONEST_REGRESSION_DIR"] == root.appending(path:"profile").path,
              env["CFFIXED_USER_HOME"] == root.appending(path:"home").path else {
            throw Failure.failed("Run only in an isolated profile")
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        try checkRecorder()
        typealias Keys = SettingsKeys65
        let defaults = UserDefaults.standard
        PlayerPreferences.registerDefaults()
        defer { Keys.resetAll() }
        let player = Playback()
        let rows = Keys.rows(player)
        try check(Set(rows.map(\.id)).count == rows.count,"duplicate shortcut IDs")
        try check(rows.filter{$0.reset != nil}.count == 8 && !rows.contains(where: \.changed),"unexpected defaults")
        try check(Keys.actions.allSatisfy{$0.current == $0.standard},"defaults differ from event handlers")
        let find = { (query:String) in SettingsCatalog65.search(Keys.rows(player),text:query,page:.general) }
        try check(find("Studio option cut").contains{$0.id == "fixed.cut"},"search by modifier")
        try check(find("duplicate removal").contains{$0.id == "fixed.dupMark"},"duplicate review search")
        print("PASS",rows.count,"searchable shortcuts including 8 customizable actions")
        let archive = Keys.Action(review:nil), keep = Keys.Action(review:.keep)
        let again = Keys.Action(review:.again), trash = Keys.Action(review:.trash)
        for key in ["K","e","E"," ","\n","ab","\u{F701}"] {
            try check(Keys.change(archive,to:key) != nil && ArchiveShortcut.current == "a","invalid archive assignment")
        }
        try check(Keys.change(keep,to:"a") != nil && ReviewKey.keep.key == "k","review conflicts with archive")
        try check(Keys.change(trash,to:"R") != nil && ReviewKey.trash.key == "","trash conflicts with rating")
        try check(Keys.change(keep,to:"B") == nil && ReviewKey.keep.key == "b","assign key")
        try check(Keys.change(archive,to:"K") == nil && Keys.change(keep,to:keep.standard) != nil,"reset conflict")
        try check(Keys.change(archive,to:"") == nil && ArchiveShortcut.current == "","unassign archive")
        rows.first{$0.id == "key." + keep.setting}?.reset?()
        try check(ReviewKey.keep.key == "k","restore rating")
        try check(Keys.change(again,to:"\u{F704}") == nil && ReviewKey.again.shortcutLabel == "F1","function key")
        try check(Keys.change(trash,to:"j") == nil && ReviewKey.trash.shortcutLabel == "J","separate Studio context")
        try check(Keys.change(trash,to:"") == nil && ReviewKey.trash.shortcutLabel == "⌘Delete","preserve standard shortcut")
        try check(ReviewKey.undo.shortcutLabel == "⌘Z","preserve standard undo")
        print("PASS unassign, conflicts, row reset, modifier-free keys, fixed shortcuts")
        Keys.resetAll()
        defaults.set("k",forKey:archive.setting)
        try check(ReviewKey.keep.key == "","legacy masked binding")
        try check(Keys.change(archive,to:"y") == nil && ReviewKey.keep.key == "","masked binding unexpectedly activated")
        try check(Keys.change(keep,to:"a") == nil && Keys.change(archive,to:"k") == nil,"swap")
        SettingsCatalog65.reset(.keys,in:rows)
        try check(Keys.actions.allSatisfy{$0.current == $0.standard},"category reset")
        print("PASS safely release masked legacy keys and reset swapped shortcuts")
    }
}
