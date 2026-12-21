// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AVFoundation

struct StudioSoundSettings: View {
    @Binding var settings: NLESettings
    var body: some View {
        Menu {
            Section("Audio Layout") {
                ForEach([1,2,6,8], id: \.self) { n in
                    Button(n == 1 ? "Mono" : n == 2 ? "Stereo" : n == 6 ? "5.1 Surround" : "7.1 Surround") {
                        settings.channels = n
                        settings.surround = n > 2 ? true : nil
                        settings.channelNames = nil
                    }
                }
                Menu("Discrete Multichannel") {
                    ForEach(3...8, id: \.self) { n in
                        Button("\(n) channels") {
                            settings.channels = n
                            settings.surround = nil
                            settings.channelNames = nil
                        }
                    }
                }
            }
            Picker("Sample Rate", selection: $settings.sampleRate) {
                Text("44.1 kHz").tag(44100)
                Text("48 kHz").tag(48000)
                Text("96 kHz").tag(96000)
            }
            Text("32-bit Float processing")
            Text("Manual mapping in Inspector → Audio")
        } label: {
            Text(settings.audioName + " · " + (settings.sampleRate == 44100 ? "44.1" : "\(settings.sampleRate/1000)") + " kHz")
        }
    }
}

struct SoundMappingView: View {
    @ObservedObject var model: SequenceEditor
    let clip: NLEClip
    @Binding var settings: NLEAudioSettings
    @State private var count = 0
    @State private var mappingOpen = false
    @Environment(\.isEnabled) private var enabled

    private var sound: StudioSound { settings.studio ?? .init() }
    private func change(_ update: (inout StudioSound)->Void) {
        var next = sound
        update(&next)
        settings.studio = next
    }

    var body: some View {
        DisclosureGroup("Channel Configuration", isExpanded: $mappingOpen) {
            Text("Source · \(count) ch → \(model.sequence.settings.audioName) Master").font(.caption)
            if (1...8).contains(count), let source = model.project.sources.first(where:{ $0.id == clip.sourceID }),
               !model.offline.contains(source.id) {
                SourceMicLevels(clip:clip,source:source,count:count).id(clip.id)
            }
            Picker("Mapping", selection: Binding(get: { sound.mapping }, set: { choice in
                change { value in
                    if choice != .automatic && (value.mapping != choice || value.routes.count != count) {
                        value.routes = (0..<count).map { index in
                            var route = MicRoute(name: choice == .split ? "Mic \(index+1)" : "Channel \(index+1)")
                            if choice == .manual && index < model.sequence.settings.channels { route.destination = index }
                            return route
                        }
                    }
                    value.mapping = choice
                }
            })) {
                ForEach(StudioSound.Mapping.allCases, id: \.self) { choice in
                    Text(choice.rawValue).tag(choice).disabled(choice == .split && count != 2)
                }
            }.disabled(!(1...8).contains(count))
            if sound.mapping != .automatic {
                ForEach(sound.routes.indices, id: \.self) { i in routeRow(i, fallback: sound.routes[i]) }
            }
        }
        .guideSection(enabled && mappingOpen ? (sound.mapping == .manual ? "channels-route-individual-inputs" : "channels") : "")
        .task(id: clip) {
            count = 0
            guard let source = model.project.sources.first(where: { $0.id == clip.sourceID }),
                  !model.offline.contains(source.id),
                  let tracks = try? await NLEImport.restrictedAsset(source.url).loadTracks(withMediaType: .audio),
                  tracks.indices.contains(clip.audioIndex ?? 0),
                  let f = try? await tracks[clip.audioIndex ?? 0].load(.formatDescriptions).first,
                  !Task.isCancelled else { return }
            count = Int(f.audioStreamBasicDescription?.mChannelsPerFrame ?? 0)
        }
    }
    private func routeRow(_ i: Int, fallback: MicRoute) -> some View {
        let binding = Binding<MicRoute>(get: { sound.routes.indices.contains(i) ? sound.routes[i] : fallback },
            set: { route in change { if $0.routes.indices.contains(i) { $0.routes[i] = route } } })
        return VStack(alignment: .leading) {
            Divider()
            HStack {
                Text("\(i+1)")
                TextField("Name",text:binding.name)
                Toggle("M",isOn:binding.mute).toggleStyle(.button).help("Mute")
                Toggle("S",isOn:binding.solo).toggleStyle(.button).help("Solo")
            }
            let field = binding.wrappedValue.azimuth != nil
            let layout = model.sequence.settings
            Picker("To", selection: Binding<Int>(get: {
                binding.wrappedValue.azimuth == nil ? binding.wrappedValue.destination ?? -1 : -2
            }, set: { choice in
                var next = binding.wrappedValue
                next.destination = choice >= 0 ? choice : nil
                next.azimuth = choice == -2 ? next.azimuth ?? 0 : nil
                binding.wrappedValue = next
            })) {
                Text(layout.channels == 1 ? "Mono" : "Pan L/R").tag(-1)
                if layout.surround == true || field {
                    Text("Surround pan").tag(-2).disabled(layout.surround != true)
                }
                ForEach(Array(layout.outputNames.enumerated()), id:\.offset) { n, name in
                    Text(name).tag(n)
                }
            }
            if field {
                if layout.surround == true {
                    SoundValue(title: "Angle °", value: Binding(get: { binding.wrappedValue.azimuth ?? 0 },
                        set: { binding.azimuth.wrappedValue = $0 }), range: -180...180)
                    Text("0° front · −90° left · +90° right · ±180° rear. Route LFE separately.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Select a new output or restore the surround master.").foregroundStyle(.orange)
                }
            }
            SoundValue(title:"Gain dB",value:binding.gainDB,range: -60...12)
            if !field && binding.wrappedValue.destination == nil && layout.channels > 1 {
                SoundValue(title:"Pan",value:binding.pan,range: -1...1)
            }
            SoundValue(title:"Denoise",value:binding.denoise)
        }
    }
}

private struct SourceMicLevels: View {
    let clip: NLEClip
    let source: NLESource
    let count: Int
    @State private var bins = [[Float]]()
    @State private var requested = false
    @State private var failed = false

    var body: some View {
        VStack(alignment:.leading,spacing:4) {
            Button(requested ? "Reading…" : "Measure input peaks") { requested = true }.disabled(requested)
            if failed { Text("Could not read the selected audio source.").font(.caption) }
            if !bins.isEmpty {
                Text("First 5 s from In · before processing").font(.caption)
                ForEach(bins.indices,id:\.self) { i in
                    let values = bins[i]
                    let top = values.max() ?? 0
                    HStack {
                        Text("In \(i+1)")
                        SwiftUI.Canvas { context,size in
                            let width = size.width/CGFloat(max(1,values.count))
                            for (bin,value) in values.enumerated() {
                                let height = min(1,CGFloat(value))*size.height
                                let rect = CGRect(x:CGFloat(bin)*width,y:(size.height-height)/2,width:width,height:height)
                                context.fill(SwiftUI.Path(rect), with:.color(value >= 1 ? .red : .secondary))
                            }
                        }.frame(height:24)
                        Text(top > 0 ? String(format:"%.1f dBFS",20*log10(top)) : "Silent")
                            .monospacedDigit()
                    }.font(.caption)
                }
            }
        }.task(id:requested) {
            guard requested else { return }
            failed = false
            let result = try? await MicPreview.analyze(clip,source:source,count:count)
            if !Task.isCancelled {
                bins = result ?? []
                failed = result == nil
                requested = false
            }
        }.onChange(of: clip) { _,_ in bins = []; requested = false; failed = false }
    }
}

struct SoundValue: View {
    let title: String
    @Binding var value: Double
    var range = 0.0...1
    var body: some View {
        HStack {
            Text(title)
            Slider(value:$value,in:range).amberControl()
            TextField(title,value:Binding(get:{value},set:{value = min(range.upperBound,max(range.lowerBound,$0))}),
                      format:.number.precision(.fractionLength(0...2))).frame(width:58)
        }
    }
}

struct SoundRackView: View {
    @Binding var settings: NLEAudioSettings
    let rate: Int
    let model: SequenceEditor
    let clip: NLEClip
    var body: some View {
        let audio = Binding<StudioSound>(get:{ settings.studio ?? .init() },set:{ settings.studio = $0 })
        VStack(alignment:.leading,spacing:7) {
            Toggle("Bypass enhancement chain",isOn:audio.bypass)
            DisclosureGroup("Dialogue & cleanup") {
                HStack {
                    Button("Dialogue") {
                        settings.role = .voice
                        audio.wrappedValue.voice = 0.65
                        audio.wrappedValue.deEss = 0.35
                    }
                    Button("Music") { settings.role = .music; audio.wrappedValue.voice = 0; audio.wrappedValue.deEss = 0 }
                    Button("Wind") { audio.wrappedValue.wind = true }
                }
                SoundValue(title:"Speech focus",value:audio.voice)
                SoundValue(title:"Steady noise",value:audio.denoise)
                SoundValue(title:"De-ess",value:audio.deEss)
                SoundValue(title:"Room decay",value:audio.room)
                Toggle("Reduce wind",isOn:audio.wind)
                Picker("Hum",selection:audio.hum) {
                    Text("Off").tag(0)
                    Text("50 Hz").tag(50)
                    Text("60 Hz").tag(60)
                }
            }
            StudioEQView(sound:audio,rate:rate,clip:clip,source:model.offline.contains(clip.sourceID) ? nil : model.project.sources.first { $0.id == clip.sourceID })
            FXList(items:audio.fx)
            StudioInsertView(audio:audio,rate:rate).id(audio.wrappedValue.insert?.key)
        }
    }
}
private struct SourceSpectrum: View {
    struct Key: Hashable {
        let clipID: UUID
        let url: URL
        let start, end: Int64
        let track: Int
        init(clip: NLEClip, source: NLESource) {
            clipID = clip.id
            url = source.url
            start = clip.sourceIn
            end = clip.sourceOut
            track = clip.audioIndex ?? 0
        }
    }

    let clip: NLEClip
    let source: NLESource
    @State private var spectrum: MicPreview.Spectrum?
    @State private var running = false
    @State private var failed = false

    var body: some View {
        VStack(alignment:.leading,spacing:4) {
            HStack {
                Button(running ? "Cancel" : "Measure source spectrum") { running.toggle() }
                if running { ProgressView().controlSize(.small) }
                if spectrum != nil { Button("Hide") { running = false; spectrum = nil } }
            }
            if failed { Text("Could not measure the selected audio track.").font(.caption) }
            if let spectrum {
                Text("Input peak hold · up to 5 s from In · all channels").font(.caption)
                SwiftUI.Canvas { context,size in
                    var bars = SwiftUI.Path()
                    for bin in spectrum.audibleBins {
                        let x = size.width*log10(Double(bin)*spectrum.step/20)/3
                        let y = size.height*min(1,max(0,CGFloat(-spectrum.db[bin]/90)))
                        bars.move(to:CGPoint(x:x,y:size.height))
                        bars.addLine(to:CGPoint(x:x,y:y))
                    }
                    context.stroke(bars,with:.color(EditSurfaceStyle.icon),lineWidth:1.5)
                }.frame(height:58).background(.black.opacity(0.35))
                Text("20 Hz    ·    −90 to 0 dBFS    ·    20 kHz").font(.caption2)
                if let bin = spectrum.strongest {
                    Text(String(format:"Peak ≈ %.0f Hz · %.1f dBFS",Double(bin)*spectrum.step,spectrum.db[bin]))
                        .font(.caption).monospacedDigit()
                } else { Text("Below −100 dBFS").font(.caption) }
            }
        }.task(id:running) {
            guard running else { return }
            failed = false
            spectrum = nil
            let i = clip.audioIndex ?? 0
            if let tracks = try? await NLEImport.restrictedAsset(source.url).loadTracks(withMediaType:.audio),
               tracks.indices.contains(i), !Task.isCancelled,
               let f = try? await tracks[i].load(.formatDescriptions).first,
               let result = try? await MicPreview.measure(clip,source:source,
                    count:Int(f.audioStreamBasicDescription?.mChannelsPerFrame ?? 0),spectrum:true),
               !Task.isCancelled {
                spectrum = result.spectrum
            }
            if !Task.isCancelled { failed = spectrum == nil; running = false }
        }
    }
}

private struct StudioEQView: View {
    @Binding var sound: StudioSound
    let rate: Int
    let clip: NLEClip
    let source: NLESource?
    @State private var index = 0
    var body: some View {
        DisclosureGroup("Parametric EQ") {
            SwiftUI.Canvas { context,size in
                let filters = sound.bands.filter { !$0.bypass }.map { SoundFilter($0,rate:rate) }
                var path = Path()
                for i in 0...200 {
                    let x = Double(i)/200
                    let hz = 20*pow(1000,x)
                    let gain = filters.reduce(0.0) { $0+$1.db(at:hz,rate:rate) }
                    let pt = CGPoint(x:x*size.width,y:size.height*(0.5-min(24,max(-24,gain))/48))
                    if i == 0 { path.move(to:pt) } else { path.addLine(to:pt) }
                }
                context.stroke(path,with:.color(EditSurfaceStyle.icon),lineWidth:1.75)
            }.frame(height:70).background(.black.opacity(0.35))
            Text("20 Hz    ·    Response ±24 dB    ·    20 kHz").font(.caption2)
            if let source {
                SourceSpectrum(clip:clip,source:source)
                    .id(SourceSpectrum.Key(clip:clip,source:source))
            } else {
                Text("Relink media to measure its spectrum.").font(.caption)
            }
            Picker("Band",selection:$index) {
                ForEach(0..<6,id:\.self) { n in Text("\(n+1)").tag(n) }
            }.pickerStyle(.segmented).labelsHidden()
            if sound.bands.indices.contains(index) { band($sound.bands[index]) }
        }
    }
    private func band(_ item:Binding<SoundBand>) -> some View {
        VStack {
            Picker("Type", selection:item.shape) {
                ForEach(SoundBand.Shape.allCases,id:\.self) { s in Text(s.rawValue).tag(s) }
            }
            SoundValue(title:"Hz",value:item.hz,range:20...20000)
            SoundValue(title:"Q",value:item.q,range:0.2...12)
            if item.wrappedValue.shape == .bell { SoundValue(title:"dB",value:item.db,range: -18...18) }
            HStack {
                Toggle("Bypass",isOn:item.bypass)
                Button("Reset band") { item.wrappedValue = StudioSound().bands[index] }
            }
        }
    }
}

struct FXList: View {
    @Binding var items: [SoundFX]
    @State private var filter = ""
    var body: some View {
        DisclosureGroup("Effects · \(items.count)") {
            TextField("Search effects",text:$filter)
            Menu("Add effect") {
                ForEach(SoundFX.Kind.allCases.filter { filter.isEmpty || $0.rawValue.localizedCaseInsensitiveContains(filter) },id:\.self) { fx in
                    Button(fx.rawValue) { items.append(SoundFX(kind:fx)) }
                }
            }.disabled(items.count >= 8)
            ForEach($items) { $effect in
                VStack {
                    Toggle("Bypass " + effect.kind.rawValue,isOn:$effect.bypass).help("Bypass this effect")
                    if effect.bypass { Text("Bypassed").foregroundStyle(.secondary) }
                    SoundValue(title:"Wet",value:$effect.wet)
                    SoundValue(title:"Amount",value:$effect.amount)
                    HStack {
                        Button("Move up") {
                            if let i = items.firstIndex(where: { $0.id == effect.id }), i>0 { items.swapAt(i,i-1) }
                        }
                        Button("Remove") { items.removeAll { $0.id == effect.id } }
                    }
                }
            }
        }
    }
}

struct AudioGroupsPane: View {
    @ObservedObject var model: SequenceEditor
    var hidden = false
    @State private var routingOpen = false
    @State private var returnOpen = false
    @State private var bus = AudioGroup.dialogue
    var body: some View {
        let key = SequenceAudioDrafts.Target(model.sequence.id,bus:bus)
        let draft = Binding<GroupMix>(get:{model.audioDrafts.group(bus,in:model.sequence)},set:{
            model.audioDrafts.set($0,bus:bus,in:model.sequence)
        })
        DisclosureGroup("Routing & Groups", isExpanded: $routingOpen) {
            ForEach(model.sequence.tracks.filter { $0.kind == .audio }) { track in
                Picker(track.name,selection:Binding(get:{track.audioBus},set:{ value in
                    model.update { doc,i in
                        if let t = doc.sequences[i].tracks.firstIndex(where:{$0.id == track.id}) {
                            doc.sequences[i].tracks[t].audioBus = value
                        }
                    }
                })) {
                    Text("Direct → Master").tag(nil as AudioGroup?)
                    ForEach(AudioGroup.allCases,id:\.self) { g in Text(g.rawValue).tag(Optional(g)) }
                }.disabled(model.sequence.lockedMember(of: track) != nil)
            }
            SharedReturnControls(model: model, expanded: $returnOpen)
            Picker("Group",selection:$bus) {
                ForEach(AudioGroup.allCases,id:\.self) { g in Text(g.rawValue).tag(g) }
            }
            let peak = model.player.playing ? model.player.groupPeaks[bus] ?? 0 : 0
            ProgressView(value:min(1,Double(peak))) {
                Text(peak > 0 ? String(format:"Post-group peak %.1f dBFS",20*log10(peak)) : "No group signal")
            }
            SoundValue(title:"Group dB",value:draft.db,range: -60...12)
            HStack {
                Toggle("Mute",isOn:draft.mute)
                Toggle("Solo",isOn:draft.solo)
            }
            FXList(items:draft.fx)
            HStack {
                Button("Apply Group") { model.applyAudio([key]) }
                Button("Discard") { model.audioDrafts.discard([key]) }
            }.disabled(!model.audioDrafts.contains(key))
        }
        .guideSection(hidden || !routingOpen ? "" :
                      returnOpen ? "routing-share-an-effect-across-groups" : "routing-route-dialogue-and-music")
    }
}
private struct SharedReturnControls: View {
    @ObservedObject var model: SequenceEditor
    @Binding var expanded: Bool
    var body: some View {
        let key = SequenceAudioDrafts.Target(model.sequence.id,fxReturn:true)
        let draft = Binding<SharedAudioReturn>(get:{ model.audioDrafts.sharedReturn(in:model.sequence) },
            set:{ model.audioDrafts.set($0,in:model.sequence) })
        let groups = model.sequence.tracks.filter { $0.kind == .audio }.map(\.audioBus)
        let changed = model.audioDrafts.contains(key)
        DisclosureGroup("Shared FX Return", isExpanded: $expanded) {
            Toggle("Enable parallel effect",isOn:draft.enabled)
            if draft.wrappedValue.enabled {
                Picker("Effect",selection:draft.kind) {
                    ForEach(SharedAudioReturn.kinds,id:\.self) { kind in Text(kind.rawValue).tag(kind) }
                }
                SoundValue(title:"Amount",value:draft.amount)
                Text("Post-fader sends · 0 off, 1 full").font(.caption)
                if groups.contains(nil) { SoundValue(title:"Direct",value:draft.direct) }
                ForEach(AudioGroup.allCases.filter { groups.contains($0) },id:\.self) { bus in
                    SoundValue(title:bus.rawValue,value:Binding(
                        get:{ draft.wrappedValue.sends[bus] ?? 0 },
                        set:{ draft.wrappedValue.sends[bus] = $0 }))
                }
                if !groups.contains(where:{ ($0.map { draft.wrappedValue.sends[$0] ?? 0 } ?? draft.wrappedValue.direct) > 0 }) {
                    Text("Raise a send to hear the return.").font(.caption).foregroundStyle(.orange)
                }
                SoundValue(title:"Return dB",value:draft.db,range: -60...12)
                Text("Wet only. Add FX Return once to Direct and group WAVs, before mastering.").font(.caption)
            }
            if changed { Text("Not applied").font(.caption).foregroundStyle(.orange) }
            HStack {
                Button("Apply Return") { model.applyAudio([key]) }
                Button("Discard") { model.audioDrafts.discard([key]) }
            }.disabled(!changed)
        }
    }
}

private struct StudioInsertView: View {
    @Binding var audio: StudioSound
    let rate: Int
    @State private var choices = [SoundInsert]()
    @State private var parameters = [StudioInsert.Control]()
    @State private var loading = false
    @State private var message: String?

    private func binding(_ p:StudioInsert.Control) -> Binding<Double> {
        Binding(get:{ Double(audio.insert?.settings?.first(where:{ $0.address == p.id })?.value ?? p.initial) },
                set:{ v in
                    var next = audio.insert?.settings ?? []
                    next.removeAll { $0.address == p.id }
                    if next.count < 128 {
                        next.append(.init(address:p.id,identifier:p.identifier,value:Float(v)))
                        audio.insert?.settings = next
                    }
                })
    }

    var body: some View {
        DisclosureGroup("Audio Unit") {
            Text("Enable only trusted installed effects. Zero delay · one input and output bus.")
                .font(.caption)
            Button("List installed effects") { choices = SoundInsert.choices() }
            if !choices.isEmpty {
                Menu("Enable on this Mac…") {
                    ForEach(choices,id:\.key) { choice in
                        Button(choice.name) {
                            choice.allowOnThisMac()
                            audio.insert = choice
                        }
                    }
                }
            }
            if let insert = audio.insert {
                Text(insert.name)
                if insert.trusted {
                    Button(loading ? "Reading…" : "Show effect parameters") { loading = true }
                        .disabled(loading).task(id:loading) {
                            guard loading else { return }
                            do {
                                let choices = try await StudioInsert.controls(insert,rate:rate,channels:2)
                                guard !Task.isCancelled else { return }
                                parameters = Array(choices.prefix(128))
                                message = choices.isEmpty ? "No editable continuous parameters." :
                                    choices.count > 128 ? "First 128 continuous controls shown." : nil
                            } catch {
                                guard !Task.isCancelled else { return }
                                message = error.localizedDescription
                            }
                            loading = false
                        }
                    if let message { Text(message).font(.caption) }
                    ForEach(parameters) { p in
                        SoundValue(title:p.name,value:binding(p),range:p.range)
                    }
                    if insert.settings?.isEmpty == false {
                        Button("Reset parameters") { audio.insert?.settings = nil }
                    }
                } else {
                    Text("Not enabled on this Mac. Choose the installed effect above or bypass.").font(.caption)
                }
                Toggle("Bypass insert",isOn:Binding(get:{ audio.insert?.bypass ?? false },set:{ audio.insert?.bypass = $0 }))
                SoundValue(title:"Blend",value:Binding(get:{ audio.insert?.blend ?? 1 },set:{ audio.insert?.blend = $0 }))
                Button("Remove insert") { audio.insert = nil }
            }
        }
    }
}

struct StudioRideView: View {
    let clip: NLEClip
    @ObservedObject var player: NLEPlayback
    @Binding var settings: NLEAudioSettings
    @State private var control = SoundRide.Control.level
    @State private var mode = SoundRide.Mode.read
    @State private var take = [SoundRide.Key]()
    private var curve: SoundRide {
        settings.studio?.rides?.first(where: { $0.control == control }) ?? SoundRide(control:control)
    }
    private var tick: Int64 { min(clip.duration, max(0,player.position-clip.start)) }
    private var active: Bool { player.playing && player.position >= clip.start && player.position < clip.end }
    var body: some View {
        DisclosureGroup("Clip Automation") {
            Picker("Curve",selection:$control) {
                ForEach(SoundRide.Control.allCases,id:\.self) { c in Text(c.rawValue).tag(c) }
            }
            Picker("Mode",selection:$mode) {
                ForEach(SoundRide.Mode.allCases,id:\.self) { m in Text(m.rawValue).tag(m) }
            }
            Text("Write replaces this curve. Touch returns in 50 ms. Latch holds to Out. Apply saves the take.")
                .font(.caption).foregroundStyle(.secondary)
            let current = take.last?.value ?? curve.read(tick)
            Text(String(format:"%.2f",current) + " · \(curve.keys.count) points").monospacedDigit()
            Slider(value:Binding(get:{current},set:{ value in
                guard active, mode != .read else { return }
                if let last = take.last, last.t > tick { return }
                if take.last?.t == tick { take.removeLast() }
                take.append(.init(t:tick,value:value))
            }),in:curve.bounds,onEditingChanged:{ editing in if !editing { finish() } })
                .disabled(mode == .read || !active).amberControl()
            if !active { Text("Play the clip to record the control.").font(.caption) }
            Button("Clear curve") { save(nil) }.disabled(curve.keys.isEmpty || !take.isEmpty)
        }
        .onChange(of:active) { if !active { finish() } }
        .onChange(of:control) { take.removeAll(); mode = .read }
        .onDisappear { finish() }
    }
    private func finish() {
        guard !take.isEmpty else { return }
        var new = curve
        new.record(take,mode:mode,through:clip.duration)
        save(new)
        take.removeAll()
        mode = .read
    }
    private func save(_ value: SoundRide?) {
        var config = settings.studio ?? .init()
        var rides = config.rides ?? []
        rides.removeAll { $0.control == control }
        if let value { rides.append(value) }
        config.rides = rides
        settings.studio = config
    }
}
