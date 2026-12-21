// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CoreAudio
import SwiftUI

@MainActor enum SettingsMedia65 {
    static func rows(_ playback: Playback) -> [Setting65] {
        let defaults = UserDefaults.standard
        let audio = PlayerPreferences.preferredAudioLanguage
        let subtitles = PlayerPreferences.preferredSubtitleLanguage
        let match = PlayerPreferences.loadMatchingSubtitles
        let delay = "audioDelayMS"
        let size = PlayerSubtitleLabel.sizeKey
        let contrast = PlayerSubtitleLabel.contrastKey
        let seconds = VideoDisplays.badgeDurationKey
        let folder = "displayMetadataFolder"
        return [
            Setting65("audio.output", .audio, "Listening", "System sound output",
                "Changing the output in macOS affects other apps too. Your project mix stays the same.",
                keywords: "device speakers headphones bluetooth HDMI channels", scope: "This Mac", stacked: true) {
                    SystemOutput65()
                },
            Setting65("audio.language", .audio, "Player", "Preferred audio language",
                "VideoNest looks for this language when the file has several audio tracks.",
                keywords: "sound track automatic", scope: "Next file", recommended: "Automatic",
                reset: { defaults.removeObject(forKey: audio) }, isDefault: { (defaults.string(forKey: audio) ?? "").isEmpty }) {
                    LanguageChoice65(key: audio, title: "Audio language")
                },
            Setting65("audio.sync", .audio, "Player", "Audio synchronization",
                "If you hear a clap before you see it, add delay. If you hear it late, subtract delay. Reopen the file to apply. Works with local files containing just one video and one audio track.",
                keywords: "sync delay offset lips ms milliseconds", scope: "Next file", recommended: "0 ms",
                reset: { defaults.removeObject(forKey: delay) }, isDefault: { defaults.integer(forKey: delay) == 0 }) {
                    AudioDelay65()
                },
            Setting65("subtitles.match", .subtitles, "Player", "Load matching subtitle files",
                "Keep subtitles beside the video. For example, Lake.mp4 pairs with Lake.srt or Lake.sv.vtt. You can still select a file manually when this is off.",
                keywords: "sidecar captions external automatic matching SRT VTT WebVTT ASS SSA", scope: "Next file", recommended: "On",
                reset: { defaults.set(true, forKey: match) }, isDefault: { defaults.object(forKey: match) as? Bool ?? true }) {
                    MatchingText65()
                },
            Setting65("subtitles.language", .subtitles, "Player", "Preferred subtitle language",
                "A matching external file takes priority when loading is on. Embedded tracks can also be selected.",
                keywords: "captions track automatic", scope: "Next file", recommended: "Automatic",
                reset: { defaults.removeObject(forKey: subtitles) }, isDefault: { (defaults.string(forKey: subtitles) ?? "").isEmpty }) {
                    LanguageChoice65(key: subtitles, title: "Subtitle language")
                },
            Setting65("subtitles.size", .subtitles, "External subtitles", "Text size",
                "Only changes separate subtitles in the player. Embedded tracks and exported titles keep their own style.",
                keywords: "font large captions", scope: "Player", recommended: "Standard",
                reset: { defaults.removeObject(forKey: size) }, isDefault: { defaults.string(forKey: size) ?? "Standard" == "Standard" }) {
                    SubtitleSize65()
                },
            Setting65("subtitles.contrast", .subtitles, "External subtitles", "Solid black background",
                "Use a solid background to keep text readable over bright scenes.",
                keywords: "contrast dark legibility", scope: "Player", recommended: "Off",
                reset: { defaults.removeObject(forKey: contrast) }, isDefault: { !defaults.bool(forKey: contrast) }) {
                    SubtitleContrast65()
                },
            Setting65("subtitles.preview", .subtitles, "External subtitles", "Preview",
                "The sample updates as you adjust the text.", keywords: "style captions", stacked: true) {
                    PlayerSubtitleLabel(text: "The sun is setting over the lake.")
                        .padding(12).frame(maxWidth: .infinity, minHeight: 74)
                        .background(LinearGradient(colors: [.init(white: 0.26), .init(white: 0.72)], startPoint: .leading, endPoint: .trailing),
                                    in: .rect(cornerRadius: 8))
                },
            Setting65("displays.screens", .displays, "Workspace", "Connected displays",
                "Use extended displays for separate video or studio panels. Output starts only when you choose a layout.",
                keywords: "monitor dual triple arrangement mirror external HDMI", scope: "This Mac", stacked: true) {
                    ScreenStatus65()
                },
            Setting65("displays.layout", .displays, "Workspace", "Display layout",
                "Choose, save or restore a layout for the current activity. A screen change stops external output so you can check the display and sound before resuming.",
                keywords: "clean video output panel timeline inspector mixer compare roles stop", scope: "Current activity",
                stacked: true) { DisplayActions65(playback: playback) },
            Setting65("displays.identify", .displays, "Identification", "Show screen numbers for",
                "Choose how long the numbers stay visible after you click Identify.",
                keywords: "badge duration identify displays", scope: "This Mac", recommended: "2 seconds",
                reset: { defaults.removeObject(forKey: seconds) }, isDefault: { VideoDisplays.badgeDuration == 2 }) {
                    BadgeDuration65()
                },
            Setting65("displays.path", .displays, "Privacy", "Show folder path on the other screen",
                "File Information always shows the file name. Keep this off to hide your folders and user name from viewers.",
                keywords: "metadata file location privacy", scope: "File Information", recommended: "Off",
                reset: { defaults.removeObject(forKey: folder) }, isDefault: { !defaults.bool(forKey: folder) }) {
                    MetadataFolder65()
                }
        ]
    }
}

private struct LanguageChoice65: View {
    @AppStorage private var language: String
    let title: String

    init(key: String, title: String) {
        _language = AppStorage(wrappedValue: "", key)
        self.title = title
    }

    private static let languages: [(code: String, name: String)] = {
        let english = Locale(identifier: "en")
        return Locale.LanguageCode.isoLanguageCodes.compactMap { language -> (String, String)? in
            let code = language.identifier
            guard code.count == 2, let name = english.localizedString(forLanguageCode: code) else { return nil }
            return (code, name)
        }.sorted { $0.1 < $1.1 }
    }()

    var body: some View {
        Picker(title, selection: $language) {
            Text("Automatic").tag("")
            Divider()
            ForEach(Self.languages, id: \.code) { language in
                Text(language.name).tag(language.code)
            }
        }.labelsHidden().frame(maxWidth: 180)
    }
}

private struct AudioDelay65: View {
    @AppStorage("audioDelayMS") private var delay = 0
    var body: some View {
        Stepper(value: $delay, in: -2000...2000, step: 50) {
            Text((delay > 0 ? "+" : "") + String(delay) + " ms").monospacedDigit()
        }.fixedSize().help("Adjust by 50 milliseconds, up to 2 seconds each way")
    }
}

private struct MatchingText65: View {
    @AppStorage(PlayerPreferences.loadMatchingSubtitles) private var match = true
    var body: some View { Toggle("Load matching subtitle files", isOn: $match).labelsHidden().toggleStyle(.switch).controlSize(.small).amberControl() }
}

struct PlayerSubtitleLabel: View {
    static let sizeKey = "playerSubtitleSize"
    static let contrastKey = "playerSubtitleSolid"
    static let sizes = ["Small", "Standard", "Large", "Extra large"]
    @AppStorage(Self.sizeKey) private var size = "Standard"
    @AppStorage(Self.contrastKey) private var solid = false
    let text: String

    private var font: Font {
        switch size {
        case "Small": .body
        case "Large": .title
        case "Extra large": .largeTitle
        default: .title3
        }
    }

    var body: some View {
        Text(text)
            .font(font.weight(.medium)).multilineTextAlignment(.center)
            .foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 6)
            .background(.black.opacity(solid ? 1 : 0.78), in: .rect(cornerRadius: 6))
    }
}

private struct SubtitleSize65: View {
    @AppStorage(PlayerSubtitleLabel.sizeKey) private var size = "Standard"
    var body: some View {
        Picker("Subtitle text size", selection: $size) {
            ForEach(PlayerSubtitleLabel.sizes, id: \.self) { Text($0).tag($0) }
        }.labelsHidden().frame(maxWidth: 156)
    }
}

private struct SubtitleContrast65: View {
    @AppStorage(PlayerSubtitleLabel.contrastKey) private var solid = false
    var body: some View { Toggle("Solid black background", isOn: $solid).labelsHidden().toggleStyle(.switch).controlSize(.small).amberControl() }
}

private struct BadgeDuration65: View {
    @AppStorage(VideoDisplays.badgeDurationKey) private var seconds = 2
    var body: some View {
        Picker("Display number duration", selection: $seconds) {
            ForEach([2,5,10], id: \.self) { Text("\($0) seconds").tag($0) }
        }.labelsHidden().frame(maxWidth: 132)
    }
}

private struct MetadataFolder65: View {
    @AppStorage("displayMetadataFolder") private var includeFolder = false
    var body: some View { Toggle("Show folder path", isOn: $includeFolder).labelsHidden().toggleStyle(.switch).controlSize(.small).amberControl() }
}

private struct SystemSettingsLink65: View {
    let pane: String
    @State private var failed = false

    var body: some View {
        Button {
            guard let url = URL(string: "x-apple.systempreferences:com.apple.\(pane)-Settings.extension"),
                  NSWorkspace.shared.open(url) else { failed = true; return }
        } label: {
            Label("macOS \(pane)", systemImage: "arrow.up.forward")
        }.alert("Open System Settings → \(pane) on your Mac.", isPresented: $failed) {}
    }
}

private struct SystemOutput65: View {
    @State private var output = ""
    @State private var observer: AudioObjectPropertyListenerBlock?
    private var address: AudioObjectPropertyAddress {
        .init(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
              mElement: kAudioObjectPropertyElementMain)
    }
    private let system = AudioObjectID(kAudioObjectSystemObject)

    var body: some View {
        HStack {
            Label(output, systemImage: "speaker.wave.2")
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer()
            SystemSettingsLink65(pane: "Sound")
        }
        .onAppear {
            guard observer == nil else { return }
            var key = address
            let callback: AudioObjectPropertyListenerBlock = { _,_ in
                Task { @MainActor in output = VideoDisplays.shared.systemOutputDescription }
            }
            if AudioObjectAddPropertyListenerBlock(system, &key, .main, callback) == noErr {
                observer = callback
            }
            output = VideoDisplays.shared.systemOutputDescription
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            output = VideoDisplays.shared.systemOutputDescription
        }
        .onDisappear {
            if let observer {
                var key = address
                AudioObjectRemovePropertyListenerBlock(system, &key, .main, observer)
                self.observer = nil
            }
        }
    }
}

private struct ScreenStatus65: View {
    @ObservedObject private var displays = VideoDisplays.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(displays.screens.enumerated()), id: \.element.vnID) { index, screen in
                HStack {
                    Image(systemName: "\(index + 1).square").foregroundStyle(EditSurfaceStyle.icon)
                    Text(screen.localizedName).lineLimit(1).help(screen.localizedName)
                    Spacer()
                    Text(screen.vnID == displays.controlID ? "Controls" :
                        (displays.assignments[screen.vnID]?.rawValue ?? "Available"))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Identify") { displays.identify() }.disabled(displays.screens.isEmpty)
                SystemSettingsLink65(pane: "Displays")
            }
        }
    }
}

private struct DisplayActions65: View {
    @ObservedObject private var displays = VideoDisplays.shared
    @ObservedObject var playback: Playback
    private var needsMedia: Bool { playback.isHome && !playback.showsDuplicates && !playback.editingVideo }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Configure Displays…") {
                    let menu = NSMenu(title: "Displays")
                    menu.delegate = displays
                    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
                }.disabled(displays.screens.count < 2)
                if displays.assignments.values.contains(where: { !$0.interactive }) {
                    Button("Stop Video Output") { displays.stopVideoOutput() }
                }
            }
            if displays.screens.count < 2 {
                Text("Connect another screen and extend your desktop in macOS Displays.")
                    .foregroundStyle(.secondary).font(.callout)
            } else if needsMedia {
                Text("Open a video or project to assign a display.").foregroundStyle(.secondary).font(.callout)
            }
        }
    }
}
