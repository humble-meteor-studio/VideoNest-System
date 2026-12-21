// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Combine
import AppKit
import SwiftUI

enum PlayerPreferences {
    static let startPaused = "startPaused"
    static let loadMatchingSubtitles = "loadMatchingSubtitles"
    static let preferredAudioLanguage = "preferredAudioLanguage"
    static let preferredSubtitleLanguage = "preferredSubtitleLanguage"
    static let keepBottomBarVisible = "keepBottomBarVisible"
    static let skipInterval = "skipInterval"
    static let archiveFolder = "archiveFolder"
    static let archiveShortcut = "archiveShortcut"
    static let defaultSkipSeconds = 5
    static let defaultArchiveFolder = "archive"
    static let defaultArchiveShortcut = "a"

    static var skipSeconds: Int {
        let defaults = UserDefaults.standard
        return max(1, defaults.object(forKey: skipInterval) as? Int ?? defaultSkipSeconds)
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            "reviewAdvance": true, loadMatchingSubtitles: true, skipInterval: defaultSkipSeconds,
            archiveFolder: defaultArchiveFolder, archiveShortcut: defaultArchiveShortcut
        ])
    }
}

enum ArchiveShortcut {
    static var current: String {
        let value = UserDefaults.standard.string(forKey: PlayerPreferences.archiveShortcut)
        if value == "" { return "" }
        return value.flatMap(normalized) ?? PlayerPreferences.defaultArchiveShortcut
    }

    static func normalized(_ value: String) -> String? {
        guard value.count == 1, let character = value.first else { return nil }
        if functionNumber(value) != nil { return value }
        guard !character.isWhitespace, character.unicodeScalars.allSatisfy({
            !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .privateUse
        }) else { return nil }
        return value.lowercased()
    }

    static func label(for key: String) -> String {
        if key.isEmpty { return "Unassigned" }
        if let number = functionNumber(key) { return "F\(number)" }
        return key.uppercased()
    }

    private static func functionNumber(_ key: String) -> UInt32? {
        guard key.unicodeScalars.count == 1, let code = key.unicodeScalars.first?.value,
              (0xF704...0xF726).contains(code) else { return nil }
        return code - 0xF704 + 1
    }
}

struct ArchiveKeyRecorder: NSViewRepresentable {
    @Binding var key: String

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.bezelStyle = .rounded
        button.target = button
        button.action = #selector(RecorderButton.startRecording)
        button.toolTip = "Record a letter, number, symbol, or function key. Escape cancels."
        return button
    }

    func updateNSView(_ button: RecorderButton, context: Context) {
        button.key = key
        button.onRecording = { key = $0 }
    }

    final class RecorderButton: NSButton {
        var key = PlayerPreferences.defaultArchiveShortcut {
            didSet { if !isRecording { title = ArchiveShortcut.label(for: key) } }
        }
        var onRecording: ((String) -> Void)?
        private var isRecording = false

        override var acceptsFirstResponder: Bool { true }

        @objc func startRecording() {
            guard window?.makeFirstResponder(self) == true else { return }
            isRecording = true
            title = "Press a Key…"
        }

        override func resignFirstResponder() -> Bool {
            stopRecording()
            return super.resignFirstResponder()
        }

        override func keyDown(with event: NSEvent) {
            guard isRecording else { super.keyDown(with: event); return }
            if event.keyCode == 53 {
                stopRecording()
                return
            }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard !event.isARepeat, modifiers.isEmpty,
                  let shortcut = event.charactersIgnoringModifiers.flatMap(ArchiveShortcut.normalized) else { return }
            key = shortcut
            stopRecording()
            onRecording?(shortcut)
        }

        private func stopRecording() {
            guard isRecording else { return }
            isRecording = false
            title = ArchiveShortcut.label(for: key)
        }
    }
}

/// The settings window is independent of the playback clock. Only the two
/// live Review controls observe the player directly.
struct PlayerSettings: View {
    let playback: Playback
    @State private var page: SettingsPage65
    @State private var query: String
    @State private var rows: [Setting65] = []
    @State private var confirming = false
    @State private var helpFailed = false
    @FocusState private var searching: Bool
    @AppStorage("settings.tips") private var tips = true

    init(playback: Playback, initial: SettingsPage65 = .general, search: String = "") {
        self.playback = playback
        _page = State(initialValue:initial)
        _query = State(initialValue:search)
    }

    private var filtering: Bool { !query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    private func show(_ next: SettingsPage65) {
        searching = false
        query = ""
        page = next
    }
    private func reload() { rows = SettingsCatalog65.make(playback) }

    var body: some View {
        let visible = SettingsCatalog65.search(rows,text:query,page:page)
        let changes = visible.filter { $0.changed }
        HStack(spacing:0) {
            sidebar
            Divider()
            VStack(spacing:0) {
                header(visible.count)
                Divider()
                if visible.isEmpty {
                    ContentUnavailableView {
                        Label("No matching settings",systemImage:"magnifyingglass")
                    } description: {
                        Text("Try a shorter term, such as audio, archive or proxy.")
                    } actions: {
                        Button("Show All Settings") { query = ""; searching = true }
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                } else {
                    contents(visible)
                        .id(filtering ? "search-" + query : page.id)
                }
                Divider()
                footer(changes)
            }
            .background(EditSurfaceStyle.base)
        }
        .font(.system(size:13))
        .frame(minWidth:760,idealWidth:974,maxWidth:.infinity,minHeight:480,idealHeight:706,maxHeight:.infinity)
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for:UserDefaults.didChangeNotification)
            .debounce(for:.milliseconds(75),scheduler:RunLoop.main)) { _ in reload() }
        .onReceive(SequenceProxyController.shared.$limit.dropFirst().receive(on:RunLoop.main)) { _ in reload() }
        .confirmationDialog("Reset \(page.rawValue)?",isPresented:$confirming,titleVisibility:.visible) {
            Button("Restore Defaults",role:.destructive) {
                SettingsCatalog65.reset(page,in:rows)
                reload()
            }
            Button("Cancel",role:.cancel) {}
        } message: {
            Text("Restore default values for " + changes.map(\.title).joined(separator:", ") + ". Files, ratings, saved projects and protected folders are kept.")
        }
        .alert("The local guide could not be opened.",isPresented:$helpFailed) { Button("OK") {} }
    }

    private var sidebar: some View {
        VStack(spacing:0) {
            HStack(spacing:7) {
                Image(systemName:"magnifyingglass").foregroundStyle(EditSurfaceStyle.secondary)
                TextField("Search settings",text:$query).textFieldStyle(.plain)
                    .focused($searching).onExitCommand { query = ""; searching = false }
                if !query.isEmpty {
                    Button { query = ""; searching = true } label: { Image(systemName:"xmark.circle.fill") }
                        .buttonStyle(.plain).help("Clear search").accessibilityLabel("Clear search")
                }
                Button("⌘F") { searching = true }.keyboardShortcut("f",modifiers:.command)
                    .buttonStyle(.plain).font(.caption).foregroundStyle(EditSurfaceStyle.secondary)
                    .help("Search all settings")
            }.padding(.horizontal,10).frame(height:33)
                .background(.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:8))
                .overlay(RoundedRectangle(cornerRadius:8).stroke(searching ? EditSurfaceStyle.accent : .primary.opacity(0.09)))
                .padding(.horizontal,14).padding(.top,18).padding(.bottom,5)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment:.leading,spacing:2) {
                        ForEach(SettingsPage65.groups,id:\.0) { group in
                            Text(group.0.uppercased()).font(.system(size:10.5,weight:.semibold)).tracking(0.9)
                                .foregroundStyle(EditSurfaceStyle.secondary).padding(.leading,11).padding(.top,15).padding(.bottom,4)
                            ForEach(group.1) { item in
                                SettingsNavigation65(page:item,active:!filtering && page == item) { show(item) }
                                    .id(item)
                            }
                        }
                    }.padding(.horizontal,10).padding(.bottom,16)
                }.onChange(of:page,initial:true) { reader.scrollTo(page) }
            }
        }.frame(width:218).background(EditSurfaceStyle.nav)
    }

    private func header(_ count: Int) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(filtering ? "Search results" : page.rawValue)
                .font(.system(size:24,weight:.semibold)).tracking(-0.5)
            Text(filtering ? "\(count) \(count == 1 ? "match" : "matches") across all settings" : page.summary)
                .font(.system(size:13)).foregroundStyle(EditSurfaceStyle.secondary).fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,26).padding(.vertical,19)
    }
    private func contents(_ visible:[Setting65]) -> some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:0) {
                ForEach(Array(visible.enumerated()),id:\.element.id) { index,item in
                    let first = index == 0 || !item.sameSection(as:visible[index-1])
                    let last = index == visible.count-1 || !item.sameSection(as:visible[index+1])
                    if first {
                        HStack(spacing:5) {
                            if filtering {
                                Button(item.page.rawValue) { show(item.page) }
                                    .buttonStyle(.plain).foregroundStyle(EditSurfaceStyle.accent)
                                Image(systemName:"chevron.right").font(.caption2)
                            }
                            Text(item.section)
                        }.font(.system(size:13,weight:.semibold)).foregroundStyle(EditSurfaceStyle.aboutSubtitle)
                            .padding(.bottom,8).padding(.top,index == 0 ? 0 : 20)
                    }
                    SettingLine65(item:item,first:first,last:last,refresh:reload)
                }
                if !filtering, tips, let tip = SettingsTip65.suggestion(for:page) {
                    Button { show(tip.destination) } label: {
                        HStack(alignment:.center,spacing:11) {
                            Image(systemName:"lightbulb").font(.system(size:16)).foregroundStyle(EditSurfaceStyle.accent)
                            VStack(alignment:.leading,spacing:3) {
                                Text(tip.title).font(.system(size:13,weight:.medium))
                                Text(tip.description).font(.callout).foregroundStyle(EditSurfaceStyle.secondary)
                                    .fixedSize(horizontal:false,vertical:true)
                            }
                            Spacer(minLength:4)
                            Image(systemName:"chevron.right").font(.callout).foregroundStyle(EditSurfaceStyle.secondary)
                        }.contentShape(Rectangle()).padding(.horizontal,7).padding(.vertical,16)
                    }.buttonStyle(.plain).help("Open " + tip.destination.rawValue)
                }
            }.padding(.horizontal,24).padding(.vertical,18)
        }
    }

    private func footer(_ changes:[Setting65]) -> some View {
        HStack(spacing:8) {
            Button { openGuide() } label: { Label("User Guide",systemImage:"book") }
                .buttonStyle(.plain).help("Open this topic in the local VideoNest guide")
            Spacer()
            if !filtering && rows.contains(where:{ $0.page == page && $0.reset != nil }) {
                Button("Reset Category…") { confirming = true }
                    .disabled(changes.isEmpty).help("Reset changed preferences in " + page.rawValue)
            }
        }.padding(.horizontal,24).frame(height:48).background(EditSurfaceStyle.nav)
    }
    private func openGuide() {
        guard let folder = Bundle.main.resourceURL?.appending(path:"UserGuide"),
              let url = page.guideURL(in:folder), FileManager.default.fileExists(atPath:url.path),
              NSWorkspace.shared.open(filtering ? folder.appending(path:"settings.html") : url) else {
            helpFailed = true
            return
        }
    }
}

private extension Setting65 {
    func sameSection(as other:Setting65) -> Bool { page == other.page && section == other.section }
}

private struct SettingsNavigation65: View {
    let page: SettingsPage65
    let active: Bool
    let open: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action:open) {
            HStack(spacing:10) {
                Image(systemName:page.symbol).font(.system(size:14,weight:.medium)).frame(width:20)
                    .foregroundStyle(active ? EditSurfaceStyle.accent : EditSurfaceStyle.icon)
                Text(page.rawValue).font(.system(size:13,weight:active ? .semibold : .regular))
                Spacer(minLength:0)
            }.padding(.horizontal,10).frame(height:33).contentShape(Rectangle())
                .background(active ? EditSurfaceStyle.accent.opacity(0.14) : Color.primary.opacity(hovering ? 0.06 : 0),
                            in:RoundedRectangle(cornerRadius:7))
        }.buttonStyle(.plain).onHover { hovering = $0 }
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct SettingLine65: View {
    let item: Setting65
    let first: Bool
    let last: Bool
    let refresh: () -> Void
    private var text: some View {
        VStack(alignment:.leading,spacing:5) {
            Text(item.title).font(.system(size:13,weight:.medium)).fixedSize(horizontal:false,vertical:true)
            if !item.detail.isEmpty {
                Text(item.detail).font(.system(size:12.5)).foregroundStyle(EditSurfaceStyle.secondary)
                    .lineSpacing(1.5).fixedSize(horizontal:false,vertical:true)
            }
            if !item.scope.isEmpty || !item.recommended.isEmpty {
                HStack(spacing:8) {
                    if !item.scope.isEmpty { Text(item.scope).foregroundStyle(EditSurfaceStyle.secondary) }
                    if !item.recommended.isEmpty {
                        Text("Recommended · " + item.recommended).foregroundStyle(EditSurfaceStyle.accent)
                    }
                }.font(.system(size:11,weight:.medium)).fixedSize(horizontal:false,vertical:true)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:12) {
                text
                if !item.stacked { item.control().frame(maxWidth:205,alignment:.trailing) }
                if let reset = item.reset {
                    Button { reset(); refresh() } label: {
                        Image(systemName:"arrow.counterclockwise").font(.system(size:12)).frame(width:22,height:24)
                    }.buttonStyle(.plain).disabled(!item.changed)
                        .foregroundStyle(EditSurfaceStyle.secondary)
                        .help("Restore default for " + item.title).accessibilityLabel("Reset " + item.title)
                }
            }
            if item.stacked { item.control() }
        }.padding(.horizontal,16).padding(.vertical,13)
            .background(EditSurfaceStyle.panel)
            .overlay(alignment:.bottom) { if !last { Divider().padding(.horizontal,16) } }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius:first ? 11 : 0,bottomLeadingRadius:last ? 11 : 0,
                                               bottomTrailingRadius:last ? 11 : 0,topTrailingRadius:first ? 11 : 0))
    }
}
