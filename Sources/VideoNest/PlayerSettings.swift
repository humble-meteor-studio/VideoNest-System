// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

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

struct PlayerSettings: View {
    let playback: Playback
    @State private var keyConflict = false
    @AppStorage(PlayerPreferences.startPaused) private var startPaused = false
    @AppStorage(PlayerPreferences.loadMatchingSubtitles) private var loadMatchingSubtitles = true
    @AppStorage(PlayerPreferences.keepBottomBarVisible) private var keepBottomBarVisible = false
    @AppStorage(PlayerPreferences.skipInterval) private var skipSeconds = PlayerPreferences.defaultSkipSeconds
    @AppStorage(PlayerPreferences.archiveFolder) private var archiveFolder = PlayerPreferences.defaultArchiveFolder
    @AppStorage(PlayerPreferences.archiveShortcut) private var archiveShortcut = PlayerPreferences.defaultArchiveShortcut

    @AppStorage(ProjectSetupModel.skipKey) private var skipSetup = false
    @AppStorage("archiveSubtitles") private var archiveSubtitles = false

    var body: some View {
        TabView {
            general.tabItem { Label("General", systemImage: "gearshape") }
            PlaybackSettings().tabItem { Label("Playback", systemImage: "play.circle") }
            Form {
                ProjectProtectionSettings()
                Section("New Project") {
                    Toggle("Skip setup for the next new project", isOn: $skipSetup).amberControl()
                    Text("Open an unsaved timeline with your last settings. Media and the project name are never reused.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Reset Project Defaults") {
                        skipSetup = false
                        UserDefaults.standard.removeObject(forKey: ProjectSetupModel.defaultKey)
                    }
                    Text("Saved presets and existing projects stay unchanged.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.formStyle(.grouped).tabItem { Label("Studio", systemImage: "timeline.selection") }
            SidebarSettings().tabItem { Label("Sidebar", systemImage: "sidebar.left") }
            ReviewSettings(playback: playback).tabItem { Label("Review", systemImage: "checkmark.circle") }
        }.frame(width: 490, height: 520)
            .alert("This shortcut is already in use.", isPresented: $keyConflict) {}
    }

    private var general: some View {
        Form {
            Section("Controls") {
                Toggle("Start new files paused", isOn: $startPaused).amberControl()
                Toggle("Automatically load matching subtitle files", isOn: $loadMatchingSubtitles).amberControl()
                LabeledContent("Skip Interval") {
                    TextField("Skip interval in seconds", value: Binding(
                        get: { max(1, skipSeconds) },
                        set: { skipSeconds = max(1, $0) }
                    ), format: .number.grouping(.never))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 72)
                    Text("seconds").foregroundStyle(.secondary)
                }
            }
            Section("Appearance") {
                Toggle("Keep the bottom bar visible", isOn: $keepBottomBarVisible).amberControl()
            }
            Section("Archiving") {
                Toggle("Include matching SRT subtitles", isOn: $archiveSubtitles).amberControl()
                LabeledContent("Folder Name") {
                    TextField("Archive folder name", text: $archiveFolder)
                        .labelsHidden()
                        .frame(width: 170)
                }
                if MediaArchive.folderName(archiveFolder) == nil {
                    Text("Enter a single folder name.").font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("Archive Key") {
                    ArchiveKeyRecorder(key: Binding(get: { archiveShortcut }, set: { value in
                        if ReviewKey.allCases.contains(where: { $0.key == value }) { keyConflict = true }
                        else {
                            for action in ReviewKey.allCases where action.key.isEmpty {
                                UserDefaults.standard.set("", forKey: action.setting)
                            }
                            archiveShortcut = value
                        }
                    })).frame(width: 105)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PlaybackSettings: View {
    @AppStorage("allowLosslessRemux") private var allowRemux = true
    @AppStorage(PlayerPreferences.preferredAudioLanguage) private var audio = ""
    @AppStorage(PlayerPreferences.preferredSubtitleLanguage) private var subtitles = ""
    @AppStorage("audioDelayMS") private var delay = 0

    private static let languages: [(code: String, name: String)] = {
        let english = Locale(identifier: "en")
        return Locale.LanguageCode.isoLanguageCodes.compactMap { language -> (String, String)? in
            let code = language.identifier
            guard code.count == 2, let name = english.localizedString(forLanguageCode: code) else { return nil }
            return (code, name)
        }.sorted { $0.1 < $1.1 }
    }()

    var body: some View {
        Form {
            Section {
                LabeledContent("Playback Engine", value: "macOS · AVFoundation")
                Toggle("Allow Compatibility Playback", isOn: $allowRemux).amberControl()
            } header: {
                Text("System Playback")
            } footer: {
                Text("Uses remuxing or the built-in decoder for compatible AVI, MKV, WebM and WMV/ASF files. Can recover some H.264 recordings with incorrect headers, resolution changes or damaged frames. Some layouts require a temporary copy. Supported HEVC tracks in MKV use Apple hardware decoding. Applies to the next file.")
            }
            Section("Preferred Languages") {
                languagePicker("Audio", selection: $audio)
                languagePicker("Subtitles", selection: $subtitles)
            }
            Section {
                LabeledContent("Audio Delay") {
                    Text("\(delay) ms").monospacedDigit()
                    Stepper("Audio Delay", value: $delay, in: -2000...2000, step: 50)
                        .labelsHidden()
                        .accessibilityValue("\(delay) milliseconds")
                    Button("Reset") { delay = 0 }
                        .accessibilityLabel("Reset Audio Delay")
                        .disabled(delay == 0)
                }
            } footer: {
                Text("Positive values play audio later. Applies to local files with one video track, one audio track and no embedded subtitles.")
            }
        }
        .formStyle(.grouped)
    }

    private func languagePicker(_ title: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text("Automatic").tag("")
            Divider()
            ForEach(Self.languages, id: \.code) { language in
                Text(language.name).tag(language.code)
            }
        }
    }
}


private struct SidebarSettings: View {
    @AppStorage("sidebarShowFolders") private var showFolders = true
    @AppStorage("sidebarShowArchive") private var showArchive = false
    @AppStorage("sidebarRecursive") private var recursive = false
    @AppStorage("sidebarRemember") private var remember = true
    @AppStorage("sidebarAutoplay") private var autoplay = false

    var body: some View {
        Form {
            Section {
                Toggle("Show Subfolders", isOn: $showFolders).amberControl()
                Toggle("Show Archive Folder", isOn: $showArchive).amberControl()
                Toggle("Include Videos in Subfolders", isOn: $recursive).amberControl()
            } header: {
                Text("Folders")
            } footer: {
                Text("Include videos from nested folders in one list. Large folders can take longer to load. Hidden archive folders are skipped.")
            }
            Section {
                Toggle("Remember Folder Position", isOn: $remember).amberControl()
                Toggle("Auto-play When Entering Folder", isOn: $autoplay).amberControl()
            } header: {
                Text("Browsing")
            } footer: {
                Text("VideoNest remembers the selected file and scroll position during this session. With auto-play off, browsing leaves the current video playing until you choose another file.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct ProjectProtectionSettings: View {
    @AppStorage(SequenceDependencies.legacyKey) private var previous = false
    @State private var folders = UserDefaults.standard.stringArray(forKey: SequenceDependencies.foldersKey) ?? []

    var body: some View {
        Section("Protect Original Media") {
            Toggle("Check earlier VideoNest project indexes", isOn: $previous).amberControl()
            Text("Include registered Studio projects and queued exports from earlier local profiles, including 8.0 test builds. These profiles stay read-only.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(folders, id: \.self) { path in
                HStack {
                    Text(path).lineLimit(1).truncationMode(.middle).help(path)
                    Spacer()
                    Button("Stop Checking") { update(folders.filter { $0 != path }) }
                }
            }
            Button("Add Project Folders…") {
                let picker = NSOpenPanel()
                picker.canChooseFiles = false
                picker.canChooseDirectories = true
                picker.allowsMultipleSelection = true
                if picker.runModal() == .OK {
                    update(Set(folders + picker.urls.map { $0.resolvingSymlinksInPath().path }).sorted())
                }
            }
            Text("Checks Studio, Quick Edit and portable projects directly in selected folders. Add subfolders separately. Other unregistered projects are excluded. Reconnect offline folders before cleanup.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func update(_ paths: [String]) {
        folders = paths
        UserDefaults.standard.set(paths, forKey: SequenceDependencies.foldersKey)
    }
}
