// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@MainActor enum SettingsBasics65 {
    static func flag(_ key: String, _ fallback: Bool, _ page: SettingsPage65, _ section: String,
                     _ title: String, _ detail: String, _ scope: String, keywords: String = "",
                     recommend: Bool = false) -> Setting65 {
        let defaults = UserDefaults.standard
        let read = { @MainActor in defaults.object(forKey: key) as? Bool ?? fallback }
        return Setting65(key, page, section, title, detail, keywords: keywords, scope: scope,
                         recommended: recommend ? (fallback ? "On" : "Off") : "",
                         reset: { defaults.removeObject(forKey: key) }, isDefault: { read() == fallback }) {
            Toggle(title, isOn: Binding(get: read, set: { defaults.set($0,forKey:key) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small).amberControl()
        }
    }

    static func number(_ key: String, _ fallback: Int, _ page: SettingsPage65, _ section: String,
                       _ title: String, _ detail: String, _ limits: ClosedRange<Int>, step: Int = 1,
                       unit: String = "s") -> Setting65 {
        let d = UserDefaults.standard
        let read = { @MainActor in min(limits.upperBound, max(limits.lowerBound,d.object(forKey:key) as? Int ?? fallback)) }
        return Setting65(key, page, section, title, detail, keywords:"seconds duration", scope: page == .review ? "Next sample" : "Player",
                         recommended: "\(fallback) \(unit)", reset: { d.removeObject(forKey:key) }, isDefault: { read() == fallback }) {
            let value = Binding<Int>(get: read, set: { d.set(min(limits.upperBound,max(limits.lowerBound,$0)),forKey:key) })
            HStack(spacing:6) {
                TextField(title, value:value, format:.number.grouping(.never))
                    .labelsHidden().multilineTextAlignment(.trailing).frame(width:66).monospacedDigit()
                Text(unit).font(.callout).foregroundStyle(EditSurfaceStyle.secondary)
                Stepper(title,value:value,in:limits,step:step).labelsHidden()
            }
        }
    }
    static func rows(_ playback: Playback) -> [Setting65] {
        let d = UserDefaults.standard
        let archive = PlayerPreferences.archiveFolder
        let home = "home.startSection", delay = "player.edgeDelayMS"
        let interval = PlayerPreferences.skipInterval
        let projectFolder = ProjectSetupModel.folderKey
        return [
            Setting65(home, .general, "Startup", "Start on", "Choose the Home section shown when you launch without a file.",
                      keywords:"startup open watch review studio quick edit clean up", scope:"Next launch", recommended:"Watch",
                      reset:{ d.removeObject(forKey:home) }, isDefault:{ (d.string(forKey:home) ?? "watch") == "watch" }) {
                StartPage65()
            },
            flag("settings.tips",true,.general,"Startup","Show tips in Settings",
                 "Suggest related settings based on your choices. Suggestions stay on this Mac.", "Settings",keywords:"guidance intelligent"),
            flag("sidebarRemember",true,.general,"Continue browsing","Remember folder position",
                 "Return to the same selection and scroll position when you revisit a folder before quitting.", "This session", keywords:"sidebar resume"),
            flag("resumeFolder",false,.general,"Continue browsing","Resume folders paused",
                 "Save the last video and position for each folder. Reopening it starts paused, even after quitting.", "Across sessions", keywords:"history review remember"),
            flag("sidebarPinned",false,.appearance,"Player controls","Keep the sidebar visible",
                 "Leave the folder and video list open while watching. Turn off to reveal it at the left edge.", "Player",keywords:"pin"),
            flag(PlayerPreferences.keepBottomBarVisible,false,.appearance,"Player controls","Keep the bottom bar visible",
                 "Leave file navigation on screen. Turn off to reveal it at the bottom edge.", "Player",keywords:"footer toolbar pin"),
            Setting65(delay,.appearance,"Player controls","Hide controls after","Wait this long after the pointer leaves an unpinned sidebar or bottom bar.",
                      keywords:"auto hide timeout",scope:"Player",recommended:"1 s",
                      reset:{ d.removeObject(forKey:delay) },isDefault:{ (d.object(forKey:delay) as? Int ?? 1000) == 1000 }) {
                EdgeDelay65()
            },
            Setting65("finder.player",.playback,"Finder","Default video player",
                      "Choose a format to see which app opens it. Changing the default applies to all files of that type in your Mac account.",
                      keywords:"open with file associations " + FinderPlayer65.groups.joined(separator:" "),scope:"macOS",stacked:true) {
                FinderPlayer65()
            },
            flag(PlayerPreferences.startPaused,false,.playback,"Opening videos","Start new files paused",
                 "Inspect the first frame before pressing Space to play.", "Next file",keywords:"autoplay pause"),
            flag("allowLosslessRemux",true,.playback,"Opening videos","Play additional video formats",
                 "Try supported AVI, MKV, WebM and WMV files and some damaged recordings. A temporary copy may be needed. Originals stay unchanged.",
                 "Next file",keywords:"compatibility remux recovery HEVC ASF H.265 repair decoder",recommend:true),
            number(interval,5,.playback,"Navigation","Skip interval","Choose how far the player jumps with the left and right arrows.",1...86400),
            flag("sidebarShowFolders",true,.files,"Sidebar","Show folders in the sidebar",
                 "Show subfolders as separate rows you can open.", "Sidebar",keywords:"browse nested"),
            flag("sidebarRecursive",false,.files,"Sidebar","List videos from subfolders together",
                 "Include videos at every level in one list. Large folders may take longer to load.", "Sidebar",keywords:"recursive include videos nested"),
            flag("sidebarShowArchive",false,.files,"Sidebar","Show the archive folder",
                 "Include archived videos when browsing. A hidden archive is also skipped in combined lists.", "Sidebar",keywords:"hidden"),
            flag("sidebarAutoplay",false,.files,"Sidebar","Play when entering a folder",
                 "Open the first video automatically. Leave off to browse without changing the current video.", "Next folder", keywords:"autoplay"),
            Setting65(archive,.files,"Archiving","Archive folder name","Archive moves the original into a subfolder beside the video. Changing this name affects future moves only.",
                      keywords:"directory location move",scope:"Next archive",stacked:true,
                      reset:{ d.removeObject(forKey:archive) },isDefault:{ (d.string(forKey:archive) ?? "archive") == "archive" }) {
                ArchiveFolder65()
            },
            flag("archiveSubtitles",false,.files,"Archiving","Move matching SRT subtitles",
                 "Archive matching captions with the video when they can be linked unambiguously.", "Next archive",keywords:"sidecar"),
            Setting65("review.now",.review,"Current session","Review mode","Start or stop rating the videos in the open folder. Stopping keeps your ratings.",
                      keywords:"cull keep sort",scope:"Current folder",stacked:true) { ReviewSession65(player:playback,samples:false) },
            Setting65("review.samples",.review,"Current session","Play samples during review",
                      "Preview short sections, then pause for a decision. Adjust the sample length below.",
                      scope:"Current review",stacked:true) { ReviewSession65(player:playback,samples:true) },
            flag("reviewAdvance",true,.review,"Rating","Advance after rating","Move to the next video when you rate the current one.", "Review",recommend:true),
            number("quickCount",5,.review,"Quick Review","Samples per video","Spread previews across the video. Shorter files may use fewer samples.",1...20,unit:"clips"),
            number("quickSeconds",5,.review,"Quick Review","Sample length","Set the length of each preview.",1...60),
            number("quickMinimum",30,.review,"Quick Review","Minimum video length","In Review, shorter videos play in full. Standalone Quick Review skips them.",0...3600,step:5),
            flag("quickSound",true,.review,"Quick Review","Play sound","Include the video’s audio while sampling.", "Next sample"),
            flag("quickAdvance",false,.review,"Quick Review","Continue without rating",
                 "Outside Review mode only, start sampling the next video automatically.", "Quick Review"),
            flag("studio9.guided",true,.studio,"Workspace","Intelligent Guidance",
                 "Show the next suggested action from Media to Export. Use Guided or Free in an open editor.", "Next editor", keywords:"steps assistant",recommend:true),
            flag(ProjectSetupModel.skipKey,false,.studio,"New projects","Skip setup once",
                 "Open an unsaved timeline with your last settings for the next blank project. Media and the name are not copied.", "Next blank project"),
            Setting65(projectFolder,.studio,"New projects","Default project folder","Choose where the setup dialog starts. Saving a project remembers the chosen folder.",
                      keywords:"save location directory",scope:"Next project",stacked:true,
                      reset:{ d.removeObject(forKey:projectFolder) },isDefault:{ d.url(forKey:projectFolder) == nil }) {
                ProjectFolder65()
            },
            Setting65("studio.defaults",.studio,"New projects","Saved project defaults","Return to the built-in setup. Presets and existing projects stay unchanged.",
                      keywords:"reset format resolution fps",scope:"Next project",
                      reset:{ d.removeObject(forKey:ProjectSetupModel.defaultKey);d.removeObject(forKey:ProjectSetupModel.skipKey) },
                      isDefault:{ d.data(forKey:ProjectSetupModel.defaultKey) == nil && !d.bool(forKey:ProjectSetupModel.skipKey) }) {
                Text(d.data(forKey:ProjectSetupModel.defaultKey) == nil ? "Built-in" : "Custom").foregroundStyle(EditSurfaceStyle.secondary)
            },
            Setting65("autoEditProxies",.studio,"Preview","Create preview proxies",
                      "Generate lighter copies for smoother editing. This uses disk space. Project-specific choices take priority.",
                      keywords:"performance cache original",scope:"Project default",reset:{ SequenceProxyController.shared.automatic = false },
                      isDefault:{ !d.bool(forKey:"autoEditProxies") }) {
                ProxySetting65()
            }
        ]
    }
}

private struct StartPage65: View {
    @AppStorage("home.startSection") private var value = "watch"
    var body: some View {
        Picker("Start on",selection:$value) {
            ForEach(HomeSection.allCases,id:\.rawValue) { section in Text(section.title).tag(section.rawValue) }
        }.labelsHidden().frame(width:148)
    }
}
private struct EdgeDelay65: View {
    @AppStorage("player.edgeDelayMS") private var value = 1000
    var body: some View {
        Picker("Hide controls after",selection:$value) {
            Text("0.5 s").tag(500)
            Text("1 s").tag(1000)
            Text("2 s").tag(2000)
            Text("3 s").tag(3000)
        }.labelsHidden().frame(width:112)
    }
}
private struct ProxySetting65: View {
    @ObservedObject var model = SequenceProxyController.shared
    var body: some View {
        Toggle("Create preview proxies",isOn:$model.automatic).toggleStyle(.switch).controlSize(.small).labelsHidden().amberControl()
    }
}
private struct ReviewSession65: View {
    @ObservedObject var player: Playback
    let samples: Bool
    var body: some View {
        let available = player.workspace == .player && !player.homePresented && !player.fileOperation && !player.preparingReviews
        let enabled = available && (samples ? player.reviewing : player.reviewing || player.totalVideoCount > 0)
        HStack {
            if !enabled {
                Text(!available || player.totalVideoCount == 0 ? "Open a video folder in Player first." : "Start Review mode first.")
                    .foregroundStyle(EditSurfaceStyle.secondary).font(.callout)
            }
            Spacer()
            if samples {
                Toggle("Play samples",isOn:Binding(get:{player.reviewSamples},set:player.setReviewSamples))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small).amberControl().disabled(!enabled)
            } else {
                Button(player.reviewing ? "End Review" : "Start Review") { player.setReviewMode(!player.reviewing) }.disabled(!enabled)
            }
        }
    }
}

private struct ArchiveFolder65: View {
    @AppStorage(PlayerPreferences.archiveFolder) private var name = PlayerPreferences.defaultArchiveFolder
    @State private var draft = ""
    @State private var editing = false
    var body: some View {
        HStack {
            Label("Movies / " + name + " / Video.mp4",systemImage:"folder")
                .lineLimit(1).truncationMode(.middle).help("Example path using the current archive name")
            Spacer()
            Button("Rename…") { draft = name; editing = true }
        }
        .sheet(isPresented:$editing) {
            VStack(alignment:.leading,spacing:14) {
                Text("Archive folder name").font(.headline)
                TextField("Folder name",text:$draft)
                let valid = MediaArchive.folderName(draft)
                Text(valid.map { "Example   Movies / " + $0 + " / Video.mp4" } ?? "Enter one folder name without a slash or colon.")
                    .foregroundStyle(valid == nil ? Color.orange : EditSurfaceStyle.secondary)
                HStack { Spacer()
                    Button("Cancel") { editing = false }.keyboardShortcut(.cancelAction)
                    Button("Save") { if let valid { name = valid; editing = false } }
                        .keyboardShortcut(.defaultAction).disabled(valid == nil).amberPrimary()
                }
            }.padding(22).frame(width:410)
        }
    }
}
private struct ProjectFolder65: View {
    @AppStorage(ProjectSetupModel.folderKey) private var selected: URL?
    var body: some View {
        let url = selected ?? URL.moviesDirectory.appending(path:"VideoNest",directoryHint:.isDirectory)
        HStack {
            Text(url.path).lineLimit(1).truncationMode(.middle).help(url.path)
            Spacer()
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.directoryURL = url
                if panel.runModal() == .OK, let chosen = panel.url {
                    selected = chosen
                }
            }
        }
    }
}
