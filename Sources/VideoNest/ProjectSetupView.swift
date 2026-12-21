// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The name, destination, media and creation command belong to the whole
/// project. Only the middle of the sheet changes when choosing a format.
struct ProjectSetupView: View {
    @ObservedObject var model: ProjectSetupModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var advanced = false
    @State private var targeted = false
    @State private var presetTitle = ""
    @State private var saving = false
    @State private var removing: ProjectPreset?
    @FocusState private var nameFocused: Bool

    private var message: String? { model.validation ?? model.error }
    private var locked: Bool { model.busy || model.loading }

    private var contentHeight: CGFloat {
        if model.compatibility != nil { return 314 }
        return switch model.mode {
        case .automatic: advanced ? 308 : 176
        case .preset: 338
        case .custom: 338
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 15) {
                heading
                fields
                HStack(spacing: 0) {
                    tab("Automatic", .automatic)
                    tab("From Preset", .preset)
                    tab("Custom", .custom)
                }
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.2)).allowsHitTesting(false)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Project setup")
                Divider()
            }
            .padding(.bottom, 12)
            .disabled(locked)

            Group {
                if let report = model.compatibility { StudioMediaIssues(model: model, report: report) }
                else { switch model.mode {
                case .automatic: automatic
                case .preset:
                    SetupPresetBrowser(model: model, removing: $removing, ratePicker: ratePicker)
                case .custom: custom
                } }
            }
            .frame(height: contentHeight, alignment: .top)
            .clipped()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: contentHeight)
            .disabled(locked)

            if model.busy || model.loading {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(model.importing ? "Importing preset…" : model.busy ? "Creating project…" : "Reading media…")
                    Spacer()
                }.padding(.top, 8)
            } else if let message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).lineLimit(3).help(message)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
            Divider().padding(.vertical, 12)
            footer
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(width: 710)
        .fixedSize()
        .background(ProjectSheetSize(height: contentHeight, message: message, busy: locked))
        .background(EditSurfaceStyle.panel)
        .modifier(EditSystemAppearance())
        .overlay {
            if targeted && !model.fromReview && !locked {
                RoundedRectangle(cornerRadius: 16).strokeBorder(EditSurfaceStyle.accent, lineWidth: 3)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !locked, !model.fromReview, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
            model.addMedia(urls)
            return true
        } isTargeted: { targeted = $0 }
        .onAppear { nameFocused = true }
        .presentationSizing(.fitted)
        .guideOverlay(saving || removing != nil ? "media-save-or-share-a-preset" : "")
        .alert("Save as Preset", isPresented: $saving) {
            TextField("Preset name", text: $presetTitle)
            Button("Cancel", role: .cancel) {}
            Button("Save") { model.savePreset(presetTitle) }
                .disabled(presetTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("Delete Preset?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { preset in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { model.deletePreset(preset) }
        } message: { preset in
            Text("Remove “\(preset.name)” from your saved presets? Existing projects stay unchanged.")
        }
    }

    private func tab(_ title: String, _ option: ProjectSetupMode) -> some View {
        let selected = option == model.mode
        return Button {
            model.setMode(option)
        } label: {
            Text(title)
                .foregroundStyle(selected ? EditSurfaceStyle.accent : EditSurfaceStyle.inactiveTab)
                .fontWeight(selected ? .semibold : .regular)
                .overlay(alignment: .bottom) {
                    if selected { Capsule().fill(EditSurfaceStyle.accent).frame(height: 3).offset(y: 6) }
                }
                .frame(maxWidth: .infinity, minHeight: 29)
                .background(EditSurfaceStyle.accent.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var heading: some View {
        HStack(spacing: 10) {
            Image(systemName: "film.stack").font(.title2).accessibilityHidden(true)
            Text("New Project").font(.system(size: 21, weight: .bold)).accessibilityAddTraits(.isHeader)
            Spacer()
            if model.fromReview {
                Menu {
                    if let intervals = model.intervals {
                        ForEach(intervals.scenes.enumerated(), id: \.element.id) { index, item in
                            Text("\(index + 1) · \(item.name) · \(item.url.path) · \(item.start)–\(item.end) s")
                        }
                    } else {
                        ForEach(model.media.enumerated(), id: \.offset) { index, url in
                            Text("\(index + 1) · \(url.path)")
                        }
                    }
                } label: { Label(model.reviewTitle, systemImage: "checkmark.circle") }
                .help("Review the selected sources in timeline order.")
            } else if model.mode != .automatic || !model.media.isEmpty {
                mediaButton
            }
            Menu {
                Button("Use Last Settings") { model.useLast() }.disabled(!model.hasLast)
                Toggle("Set as Default", isOn: $model.makeDefault)
                Toggle("Skip This Dialog Next Time", isOn: $model.skipNext)
                    .help("Next time, open an empty, unsaved timeline with these settings. No media will be imported or copied.")
            } label: { Label("Options", systemImage: "ellipsis.circle") }
            .fixedSize()
            .accessibilityLabel("Project setup preferences")
            .help("Last settings, defaults and startup options")
        }.frame(height: 27)
    }

    @ViewBuilder private var mediaButton: some View {
        if let source = model.media.first {
            Menu {
                ForEach(Array(model.media.prefix(6)), id: \.self) { url in
                    Text(url.lastPathComponent)
                }
                if model.media.count > 6 { Text("and \(model.media.count - 6) more") }
                Divider()
                Button("Add Media…") { model.chooseMedia() }
                Button("Remove Media") { model.clearMedia() }
            } label: {
                Label(model.mode == .automatic ? "Media (\(model.media.count))" : model.media.count > 1 ? "\(model.media.count) clips" : source.lastPathComponent,
                      systemImage: "film")
                    .lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: 190)
            .help(source.path)
        } else {
            Button("Import Media…", systemImage: "plus") { model.chooseMedia() }
        }
    }

    private var fields: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Project Name")
                TextField("Project Name", text: $model.name)
                    .focused($nameFocused)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Location")
                Button {
                    model.chooseFolder()
                } label: {
                    HStack {
                        Image(systemName: "folder")
                        Text((model.location.path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 3)
                        Image(systemName: "ellipsis").foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10).frame(height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.14)).allowsHitTesting(false) }
                .accessibilityLabel("Choose project location")
                .accessibilityValue(model.location.path)
                .help(model.location.path)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Picker("Media storage", selection: $model.copyMedia) {
                Text("Link to Originals").tag(false)
                Text("Copy Media").tag(true)
            }
            .labelsHidden().frame(width: 158)
            .help("Link saves a project here. Copy creates a project folder with a Media subfolder.")
            .disabled(locked || model.media.isEmpty)
            if model.copyMedia && !model.media.isEmpty {
                Text("New folder with media copies").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if model.skipNext {
                Text("Skip setup next time").font(.caption).foregroundStyle(.secondary)
                    .help("Open an empty, unsaved timeline next time. No media will be imported or copied.")
            }
            Spacer(minLength: 0)
            Button("Cancel") { model.cancel() }.keyboardShortcut(.cancelAction)
                .buttonStyle(SetupActionStyle(primary: false))
            Button("Create Project") { model.create() }
                .buttonStyle(SetupActionStyle(primary: true))
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canCreate || locked)
        }
        .controlSize(.large)
    }

    private var automatic: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let source = model.media.first {
                HStack(spacing: 15) {
                    SetupPreview(settings: model.settings, image: model.preview)
                        .frame(width: 145, height: 80)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(source.lastPathComponent).font(.headline).lineLimit(1)
                            .truncationMode(.middle).help(source.path)
                        Text(model.summary).foregroundStyle(.secondary).lineLimit(2)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if !model.fromReview {
                        if model.media.count > 1 { Text("\(model.media.count) clips").font(.callout) }
                        Button("Remove Media", systemImage: "xmark.circle") { model.clearMedia() }
                            .labelStyle(.iconOnly).buttonStyle(.plain).help("Remove media from this project")
                    }
                }
                .padding(.horizontal, 12).frame(height: 96)
                .background(Color.primary.opacity(0.046), in: RoundedRectangle(cornerRadius: 8))
                if model.autoMatched {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark").foregroundStyle(EditSurfaceStyle.accent)
                        Text("Timeline matches your first clip.")
                    }
                }
            } else {
                Button {
                    model.chooseMedia()
                } label: {
                    VStack(spacing: 8) {
                        Image(systemName: "film.stack").font(.title)
                        Text("Drop videos here or choose media…").font(.headline)
                    }
                    .frame(maxWidth: .infinity, minHeight: 96)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.primary.opacity(0.28), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
                        .allowsHitTesting(false)
                }
                .disabled(model.fromReview)
                Text("Start empty or import now. The first video sets the timeline format.").foregroundStyle(.secondary)
            }
            Button {
                advanced.toggle()
            } label: {
                HStack {
                    Text("Advanced Settings").fontWeight(.medium)
                    Spacer()
                    Image(systemName: advanced ? "chevron.down" : "chevron.right").foregroundStyle(.secondary)
                }.padding(.horizontal, 12).frame(height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 7))
            .accessibilityValue(advanced ? "Expanded" : "Collapsed")
            if advanced {
                HStack(spacing: 22) {
                    trackOptions.frame(width: 318)
                    Divider()
                    processing.frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.horizontal, 6)
            }
        }
    }

    private var custom: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Timeline").font(.headline)
                setting("Resolution") {
                    HStack(spacing: 5) {
                        dimension("Width", $model.settings.width)
                        Text("×").foregroundStyle(.secondary)
                        dimension("Height", $model.settings.height)
                        Button("Swap Dimensions", systemImage: "arrow.left.arrow.right") {
                            var s = model.settings
                            (s.width, s.height) = (s.height, s.width)
                            model.settings = s
                        }.labelStyle(.iconOnly).help("Swap width and height")
                    }.frame(width: 184)
                }
                setting("Frame Rate") { ratePicker.frame(width: 184, alignment: .leading) }
                setting("Color") {
                    Picker("Color signal", selection: Binding(get: { model.settings.signal }, set: { newValue in
                        model.settings.signal = newValue
                        if newValue == .hlg { model.preferredDelivery = "hevc" }
                    })) {
                        ForEach(NLESettings.Signal.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().frame(width: 184)
                        .help("HLG sequences use originals, SDR monitoring and 10-bit HEVC export.")
                }
                trackOptions
                setting("Background") {
                    ColorPicker("Background color", selection: background, supportsOpacity: false)
                        .labelsHidden()
                    Toggle("Blur video", isOn: blur).tint(EditSurfaceStyle.accent)
                }
                Button("Save as Preset…") {
                    presetTitle = model.suggestedName
                    saving = true
                }
            }.frame(width: 318)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("Preview").font(.headline)
                SetupPreview(settings: model.settings, image: model.preview)
                    .frame(height: 102)
                Text(ProjectFormat.label(model.settings))
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                if model.autoMatched { SourceFormatActions(model: model, compact: true) }
                Divider()
                setting("Start in") {
                    Picker("Workspace", selection: $model.startWorkspace) {
                        ForEach(StudioDesk.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                    }.labelsHidden().frame(width: 184)
                }
                setting("Export") {
                    Picker("Preferred output", selection: $model.preferredDelivery) {
                        ForEach(model.settings.isHLG ? ["hevc"] : ["render", "mp4", "hevc", "proRes", "proResHQ"], id: \.self) { mode in
                            Text(outputTitle(mode, depth: model.settings.bitDepth)).tag(mode)
                        }
                    }.labelsHidden().frame(width: 184)
                        .help("Initial output selection in Deliver. You can change it before exporting.")
                }
                processing
            }
        }
    }

    private func dimension(_ label: String, _ value: Binding<Int>) -> some View {
        TextField(label, text: Binding(get: {
            value.wrappedValue == 0 ? "" : String(value.wrappedValue)
        }, set: { input in
            if input.isEmpty { value.wrappedValue = 0 }
            else if input.count <= 5, input.allSatisfy(\.isNumber), let number = Int(input) {
                value.wrappedValue = number
            }
        }))
        .multilineTextAlignment(.center)
        .help("Even dimensions from 16 to 8192 pixels")
    }

    private var ratePicker: some View {
        Picker("Frame Rate", selection: Binding(get: {
            ProjectFormat.rates.firstIndex {
                $0.0 == model.settings.fpsNumerator && $0.1 == model.settings.fpsDenominator
            } ?? 0
        }, set: { index in
            var s = model.settings
            (s.fpsNumerator, s.fpsDenominator) = ProjectFormat.rates[index]
            model.settings = s
        })) {
            ForEach(ProjectFormat.rateChoices.indices, id: \.self) { i in
                Text(ProjectFormat.rateChoices[i].label).tag(i)
            }
        }.labelsHidden()
    }

    private var trackOptions: some View {
        VStack(spacing: 9) {
            tracks("Video Tracks", $model.videoTracks)
            tracks("Audio Tracks", $model.audioTracks)
            setting("Audio Settings") {
                StudioSoundSettings(settings: $model.settings).frame(width: 184)
            }
        }
    }

    private func setting<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 8) {
            Text(label).frame(width: 108, alignment: .leading)
            control()
            Spacer(minLength: 0)
        }
    }

    private func tracks(_ title: String, _ value: Binding<Int>) -> some View {
        setting(title) {
            Text("\(value.wrappedValue)").monospacedDigit().frame(minWidth: 42, minHeight: 23)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4)).accessibilityHidden(true)
            Stepper(title, value: value, in: 1...8)
                .labelsHidden().accessibilityValue(String(value.wrappedValue))
        }
    }

    private var processing: some View {
        VStack(alignment: .leading, spacing: 7) {
            Toggle("Create preview proxies", isOn: $model.proxies).tint(EditSurfaceStyle.accent)
                .help("Generate lower-resolution media for editing.")
            Toggle("Auto-save and back up", isOn: $model.autoSave).tint(EditSurfaceStyle.accent)
                .help("Write recovery drafts while editing and a separate local project backup on each save. Media stays separate.")
        }
    }

    private var blur: Binding<Bool> {
        Binding(get: { model.settings.background?.blur ?? false }, set: { enabled in
            var value = model.settings.background ?? NLEBackground()
            value.blur = enabled
            model.settings.background = value
        })
    }

    private var background: Binding<Color> {
        Binding(get: { model.settings.setupColor }, set: { color in
            guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
            model.settings.background = NLEBackground(red: min(1, max(0, c.redComponent)),
                green: min(1, max(0, c.greenComponent)), blue: min(1, max(0, c.blueComponent)),
                blur: model.settings.background?.blur ?? false)
        })
    }
}

struct SetupActionStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        configuration.label
            .foregroundStyle(primary && enabled ? EditSurfaceStyle.ink : EditSurfaceStyle.text).fontWeight(primary ? .semibold : .regular)
            .padding(.horizontal, 16).frame(height: 29)
            .background(primary && enabled ? EditSurfaceStyle.primaryButton : Color.primary.opacity(0.10), in: shape)
            .overlay {
                if focused || contrast == .increased {
                    shape.inset(by: focused ? -3 : 0).stroke(Color.primary, lineWidth: focused ? 2 : 1)
                        .allowsHitTesting(false)
                } else {
                    shape.strokeBorder(Color.primary.opacity(hovered && enabled ? 0.45 : 0.14))
                        .allowsHitTesting(false)
                }
            }
            .onHover { hovered = $0 }
            .opacity(enabled ? (configuration.isPressed ? 0.82 : 1) : 0.44)
            .contentShape(shape)
    }
}

private extension NLESettings {
    var setupColor: Color {
        let bg = background ?? NLEBackground()
        return Color(red: bg.red, green: bg.green, blue: bg.blue)
    }
}

/// Use the same fit policy as the timeline, preserving the original image
/// and showing the actual letterboxing or pillarboxing of each format.
private struct SetupPreview: View {
    let settings: NLESettings
    let image: NSImage?
    var selected = false

    var body: some View {
        let ratio = CGFloat(max(1, settings.width)) / CGFloat(max(1, settings.height))
        let shape = RoundedRectangle(cornerRadius: 5)
        ZStack {
            settings.setupColor.aspectRatio(ratio, contentMode: .fit)
                .overlay {
                    if let image {
                        if settings.background?.blur == true {
                            Image(nsImage: image).resizable().scaledToFill().blur(radius: 7)
                        }
                        Image(nsImage: image).resizable().scaledToFit()
                    } else {
                        Image(systemName: "film").font(.title2).foregroundStyle(.white)
                            .padding(6).background(.black.opacity(0.68), in: .rect(cornerRadius: 5))
                    }
                }
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(selected ? EditSurfaceStyle.overlayAccent : Color.white.opacity(0.25), lineWidth: selected ? 2 : 1)
                }
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette).foregroundStyle(EditSurfaceStyle.ink, EditSurfaceStyle.overlayAccent)
                            .font(.system(size: 17)).padding(5)
                    }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true)
    }
}


// AppKit can keep a sheet at the initial Automatic height even when the
// hosting view reports a new fitting size. Only resize our own attached sheet.
private struct ProjectSheetSize: NSViewRepresentable {
    // Invalidate the sizing view whenever a row appears or the selected tab changes.
    let height: CGFloat
    let message: String?
    let busy: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window, window.isSheet, let content = window.contentView else { return }
            let size = content.fittingSize
            guard size.width > 0, size.height > 0, content.bounds.size != size else { return }
            window.setContentSize(size)
        }
    }
}

private func outputTitle(_ mode: String, depth: Int) -> String {
    switch mode {
    case "mp4": "H.264 · MP4"
    case "hevc": depth == 10 ? "HEVC Main 10 · MOV" : "HEVC · MOV"
    case "proRes": "ProRes 422"
    case "proResHQ": "ProRes 422 HQ"
    default: "H.264 · MOV"
    }
}

/// Browsing or filtering the list never changes the project. Only picking
/// a row or accepting the recommendation changes the effective settings.
private struct SetupPresetBrowser<RatePicker: View>: View {
    @ObservedObject var model: ProjectSetupModel
    @Binding var removing: ProjectPreset?
    let ratePicker: RatePicker
    @State private var section = ""
    @State private var search = ""

    private var selected: ProjectPreset? { model.presets.first { $0.name == model.presetName } }
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var rows: [ProjectPreset] {
        if !query.isEmpty {
            return model.presets.filter {
                let key = "\($0.name) \($0.category) \($0.settings.width)x\($0.settings.height)"
                return key.localizedStandardContains(query)
            }
        }
        switch section {
        case "Favorites": return model.presets.filter { model.favoriteNames.contains($0.name) }
        case "Recent":
            return model.recentNames.compactMap { name in model.presets.first { $0.name == name } }
        default: return model.presets.filter { $0.category == section }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar.frame(width: 140)
                Divider()
                results.frame(width: 246)
                Divider()
                inspector
            }
            if !model.media.isEmpty {
                Divider()
                SourceFormatActions(model: model).frame(height: 42)
            }
        }
        .background(EditSurfaceStyle.base, in: RoundedRectangle(cornerRadius: 9))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.13)).allowsHitTesting(false)
        }
        .onAppear { section = selected?.category ?? "Standard" }
        .onChange(of: model.presetName) { _, _ in
            if !rows.contains(where: { $0.name == model.presetName }) { revealSelected() }
        }
    }

    private func revealSelected() {
        search = ""
        section = selected?.category ?? "Standard"
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            category("Favorites", icon: "star")
            category("Recent", icon: "clock")
            Divider().padding(.vertical, 4)
            category("Standard", icon: "rectangle")
            category("Cinema", icon: "film")
            category("Social Media", icon: "rectangle.portrait")
            category("Production", icon: "movieclapper")
            category("Gaming", icon: "gamecontroller")
            category("Legacy", icon: "tv")
            Divider().padding(.vertical, 4)
            category("My Presets", icon: "person.crop.square")
            Spacer(minLength: 4)
            Button("Import…", systemImage: "square.and.arrow.down") {
                model.importPreset()
            }.buttonStyle(.borderless).help("Import a VideoNest preset from a JSON file")
                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 7).frame(height: 24)
        }
        .font(.system(size: 12, weight: .medium))
        .padding(7).background(Color.primary.opacity(0.04))
    }

    private func category(_ name: String, icon: String) -> some View {
        let active = section == name && query.isEmpty
        return Button {
            search = ""
            section = name
        } label: {
            HStack(spacing: 7) {
                Image(systemName: active ? "checkmark" : icon).frame(width: 17)
                    .foregroundStyle(active ? EditSurfaceStyle.accent : EditSurfaceStyle.icon)
                Text(name).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).frame(height: 26).contentShape(Rectangle())
            .background(EditSurfaceStyle.accent.opacity(active ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var results: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search all presets", text: $search)
                    .textFieldStyle(.plain).onSubmit {
                        if let first = rows.first { model.selectPreset(first) }
                    }
                if !search.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") { search = "" }
                        .buttonStyle(.plain).labelStyle(.iconOnly)
                }
            }
            .font(.callout).padding(.horizontal, 8).frame(height: 26)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
            let matches = rows
            if matches.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.stack").font(.title2)
                    Text(emptyMessage).multilineTextAlignment(.center).font(.callout)
                }.foregroundStyle(.secondary).padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(matches) { item in
                                row(item).id(item.name)
                            }
                        }
                    }
                    .onChange(of: matches.map(\.name), initial: true) { _, ids in
                        if let first = ids.first { reader.scrollTo(ids.contains(model.presetName) ? model.presetName : first) }
                    }
                    .onChange(of: model.presetName) { _, name in reader.scrollTo(name) }
                }
            }
        }.padding(7)
    }

    private var emptyMessage: String {
        if !query.isEmpty { return "No presets found. Try a name or resolution." }
        if section == "Favorites" { return "Use the star beside a preset to add it here." }
        if section == "Recent" { return "Presets used to create projects will appear here." }
        return "Save a preset in Custom or import one from a file."
    }

    private func row(_ preset: ProjectPreset) -> some View {
        let active = preset.name == model.presetName
        let favorite = model.favoriteNames.contains(preset.name)
        let settings = preset.settings
        return HStack(spacing: 0) {
            Button {
                model.selectPreset(preset)
            } label: {
                HStack(spacing: 9) {
                    RoundedRectangle(cornerRadius: 2)
                        .strokeBorder(active ? EditSurfaceStyle.accent : EditSurfaceStyle.icon, lineWidth: active ? 2 : 1)
                        .overlay {
                            if active { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(EditSurfaceStyle.accent) }
                        }
                        .aspectRatio(CGFloat(settings.width) / CGFloat(settings.height), contentMode: .fit)
                        .frame(width: 25, height: 23)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(preset.name).font(.system(size: 13, weight: .semibold))
                        Text(preset.builtIn && preset.production == nil
                             ? "\(settings.width) × \(settings.height)"
                             : ProjectFormat.label(settings))
                            .font(.caption).monospacedDigit().foregroundStyle(EditSurfaceStyle.secondary)
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                }.padding(.leading, 8).frame(height: 42).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(active ? .isSelected : [])
            .help(preset.name)
            Button { model.toggleFavorite(preset) } label: {
                Image(systemName: favorite ? "star.fill" : "star")
                    .foregroundStyle(favorite ? EditSurfaceStyle.accent : EditSurfaceStyle.secondary)
                    .frame(width: 30, height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(favorite ? "Remove \(preset.name) from favorites" : "Add \(preset.name) to favorites")
            .help(favorite ? "Remove from Favorites" : "Add to Favorites")
        }
        .background(EditSurfaceStyle.accent.opacity(active ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
        .contextMenu { actions(preset) }
    }

    @ViewBuilder private func actions(_ preset: ProjectPreset) -> some View {
        Button("Duplicate & Customize…") { model.duplicatePreset(preset) }
        Button("Export Preset…") { model.exportPreset(preset) }
        if !preset.builtIn {
            Divider()
            Button("Delete Preset…", role: .destructive) { removing = preset }
        }
    }

    private var inspector: some View {
        let format = model.settings
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(model.presetName).font(.headline).lineLimit(1).help(model.presetName)
                Spacer(minLength: 0)
                if let selected {
                    Menu { actions(selected) } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("Preset actions").help("Duplicate, export or delete preset")
                }
            }.frame(height: 20)
            SetupPreview(settings: format, image: model.preview)
                .frame(maxWidth: .infinity, minHeight: 65, maxHeight: .infinity)
            HStack(spacing: 4) {
                Text("\(format.width, format: .number.grouping(.never)) × \(format.height, format: .number.grouping(.never))")
                    .monospacedDigit()
                Spacer(minLength: 0)
                ratePicker.frame(width: 112).controlSize(.small).accessibilityLabel("Frame rate")
            }
            Divider()
            Group {
                Text("\(model.videoTracks) video · \(model.audioTracks) audio · \(format.signal.rawValue)")
                Text("\(format.audioName) · \(format.sampleRate == 44100 ? "44.1" : String(format.sampleRate/1000)) kHz · Proxies \(model.proxies ? "on" : "off") · Auto-save \(model.autoSave ? "on" : "off")")
                Text("Start in  \(model.startWorkspace)    ·    Export  \(outputTitle(model.preferredDelivery, depth: format.bitDepth))")
                    .help("Opening workspace and preferred delivery format")
            }.font(.system(size: 12)).foregroundStyle(EditSurfaceStyle.text).lineLimit(1).minimumScaleFactor(0.9)
            if let selected {
                Button("Customize…", systemImage: "slider.horizontal.3") {
                    model.duplicatePreset(selected)
                }.help("Edit a copy without changing the saved preset")
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.035))
    }

}

private struct SourceFormatActions: View {
    @ObservedObject var model: ProjectSetupModel
    var compact = false
    @State private var confirming = false
    var body: some View {
        let source = model.media.first?.lastPathComponent ?? ""
        HStack(spacing: 7) {
            VStack(alignment: .leading, spacing: 1) {
                Text(source).lineLimit(1).truncationMode(.middle).help(model.media.first?.path ?? "")
                Text(model.summary).monospacedDigit().lineLimit(1)
                    .foregroundStyle(model.mismatch == nil ? Color.secondary : .orange)
            }.font(.caption).help(model.mismatch ?? model.summary)
            Spacer(minLength: 0)
            if let rate = model.suggestedRate {
                Button("Use \(rate)") { model.useSourceRate() }
                    .help("Change only the timeline frame rate. Keep this track layout and export format.")
            }
            if compact {
                Menu("Match") { actions }.fixedSize()
            } else {
                actions
            }
        }
        .controlSize(.small).padding(.horizontal, compact ? 0 : 10)
        .sheet(isPresented: $confirming) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Switch Preset").font(.title2.bold())
                Text("Based on \(source) · \(model.summary)").font(.callout)
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(model.recommendationChanges, id: \.self) { change in
                            Text(change).fixedSize(horizontal: false, vertical: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("Name, destination, media and personal panel layout stay unchanged.").foregroundStyle(.secondary)
                HStack {
                    Button("Cancel") { confirming = false }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Switch Preset") { model.selectRecommendation(); confirming = false }
                        .buttonStyle(SetupActionStyle(primary: true))
                }
            }.padding(20).frame(width: 520, height: 390).background(EditSurfaceStyle.panel)
                .guideSection("media-choose-a-preset-for-a-delivery-format")
        }
    }

    @ViewBuilder private var actions: some View {
        if model.autoMatched {
            Button("Match Frame Size and Rate") { model.matchFrameSizeAndRate() }
                .help("Keep track names, audio, color, start workspace and delivery format.")
            if let preset = model.recommendation, !model.recommendationChanges.isEmpty {
                Button("Switch Preset…") { confirming = true }
                    .help("Review changes before switching to \(preset.name).")
            }
        }
    }
}
