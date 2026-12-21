// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct TrackingWarnings77: View {
    let clip:NLEClip
    let motion:StudioMotion77
    let start,stop:Int64
    let width:CGFloat
    var body: some View {
        SwiftUI.Canvas { context,size in
            for interval in motion.warnings(clip) {
                guard let a = clip.sequenceTime(for:.init(property:.x,source:interval.lowerBound,value:0)),
                      let b = clip.sequenceTime(for:.init(property:.x,source:interval.upperBound-1,value:0)) else { continue }
                let x = width*Double(min(a,b)-start)/Double(max(1,stop-start))
                let w = width*Double(abs(a-b))/Double(max(1,stop-start))
                context.fill(Path(CGRect(x:x,y:0,width:max(3,w),height:5)),with:.color(.orange))
            }
        }.frame(width:width,height:5).clipped()
    }
}

extension StudioMotion77 {
    mutating func pin(_ point:CGPoint, at tick:Int64) {
        subject.removeAll { $0.time == tick }
        subject.append(Sample(time:tick,x:min(1,max(0,point.x)),y:min(1,max(0,point.y)),locked:true))
        subject.sort { $0.time < $1.time }
    }
    mutating func attach(_ mask: PictureMask, to clip:inout NLEClip) throws {
        guard analyzedEnd != nil, !subject.isEmpty, subject.count <= PictureMask.maximumKeys else {
            throw SequenceImport.Issue("Analyze first. For tracked masks, trim to at most 4,096 frames.")
        }
        var copy = mask
        if copy.shape == .object79 {
            guard copy.keys.count == subject.count,
                  copy.keys.contains(where: { $0.box.contour79 != nil }),
                  zip(copy.keys,subject).allSatisfy({ $0.matches79($1) }) else {
                throw SequenceImport.Issue("Lock a point inside the subject and choose Analyze to update contours.")
            }
        } else {
            copy.keys = subject.map { point in
                var box = copy.box
                box.x = point.x; box.y = point.y
                return .init(source:point.time,box:box)
            }
        }
        var masks = clip.masks ?? []
        if let i = masks.firstIndex(where:{ $0.id == copy.id }) { masks[i] = copy }
        else { masks.append(copy) }
        guard masks.count <= PictureMask.maximum else { throw SequenceImport.Issue("Remove a mask before adding another.") }
        clip.masks = masks
        maskID = copy.id
    }
    static func version(_ sequence:NLESequence, ratio:Double) -> NLESequence {
        var copy = sequence.duplicate()
        let w = Double(copy.settings.width), h = Double(copy.settings.height)
        let side = max(w,h)
        let newWidth = max(16,(side*min(1,ratio)/2).rounded()*2)
        let newHeight = max(16,(side*min(1,1/ratio)/2).rounded()*2)
        copy.settings.width = Int(newWidth)
        copy.settings.height = Int(newHeight)
        copy.name = sequence.name + (ratio < 1 ? " · 9×16" : ratio > 1 ? " · 16×9" : " · 1×1")
        for i in copy.tracks.indices where copy.tracks[i].kind == .video {
            for j in copy.tracks[i].clips.indices {
                var clip = copy.tracks[i].clips[j]
                var motion = clip.motion77 ?? StudioMotion77()
                motion.reframe = true
                clip.motion77 = motion
                copy.tracks[i].clips[j] = clip
            }
        }
        for i in copy.marks.indices where copy.marks[i].isTitle {
            let mark = copy.marks[i]
            var style = mark.title ?? NLETitle(size:max(12,h*0.05),y:h*0.32,backgroundOpacity:0.75)
            let longest = Double(mark.text.split(separator:"\n").map(\.count).max() ?? 1)
            style.size = max(6,min(style.size*min(newWidth/w,newHeight/h),newWidth*0.82/max(1,longest*0.68)))
            style.x *= newWidth/w; style.y *= newHeight/h
            style.x = max(-0.4*newWidth,min(0.4*newWidth,style.x))
            style.y = max(-0.4*newHeight,min(0.4*newHeight,style.y))
            if var keys = style.keys {
                for j in keys.indices where keys[j].channel == .position {
                    keys[j].value *= newWidth/w; keys[j].y *= newHeight/h
                }
                style.keys = keys
            }
            copy.marks[i].title = style
        }
        return copy
    }
}

struct MotionPanel77: View {
    enum Page:String,CaseIterable { case track = "Track", camera = "Stabilize", frame = "Reframe", match = "Color Match" }
    @ObservedObject var model: SequenceEditor
    let clip:NLEClip
    let items:[NLEClip]
    let color:Bool
    @Environment(\.dismiss) private var dismiss
    @State private var page = Page.track
    @State private var draft = StudioMotion77()
    @State private var mask = PictureMask()
    @State private var useMask = false
    @State private var name = ""
    @State private var ratio = 9.0/16
    @State private var time = 0.0
    @State private var referenceTime = 0.0
    @State private var interval = 0.0
    @State private var reference:UUID?
    @State private var before:CGImage?
    @State private var after:CGImage?
    @State private var target:CGImage?
    @State private var match:ColorMatch77?
    @State private var split = 0.5
    @State private var style = ""
    @AppStorage("Studio.Match77.styles") private var saved = Data()
    @State private var running:Task<Void,Never>?
    @State private var issue = ""
    @State private var revision = 0
    @State private var numbers = ""
    @State private var stale = false
    @State private var base:NLEProject?
    var source:NLESource? { model.project.sources.first { $0.id == clip.sourceID } }
    var tick:Int64 { clip.start+Int64(time*Double(clip.duration-1)) }
    var pts:Int64 {
        let t = clip.sourceTime(at:tick) ?? clip.sourceIn
        return source?.presentationTime(at:t) ?? t
    }
    var alternatives:[NLEClip] { model.sequence.tracks.filter { $0.kind == .video }.flatMap(\.clips).filter { $0.id != clip.id } }
    var ref:NLEClip? { alternatives.first { $0.id == reference } }
    var styles:[String:ColorMatch77] { (try? JSONDecoder().decode([String:ColorMatch77].self,from:saved))?.filter { $0.value.valid } ?? [:] }
    private func render(_ p:NLEProject,_ c:NLEClip,_ t:Int64,_ raw:Bool = false) async throws -> CGImage {
        var scene = p
        if raw || page == .match && p == base && c.id == clip.id {
            let i = model.sequenceIndex
            for t in scene.sequences[i].tracks.indices {
                if let j = scene.sequences[i].tracks[t].clips.firstIndex(where:{ $0.id == c.id }) {
                    if raw { scene.sequences[i].tracks[t].clips[j].masks = nil }
                    else { scene.sequences[i].tracks[t].clips[j].match77 = nil }
                }
            }
        }
        let renderer = try NLEPicture(scene,sequenceID:p.activeSequenceID ?? model.sequence.id)
        if page == .match { return try await renderer.layer(at:t,clipID:c.id).image }
        if raw { return try await renderer.maskPreview(at:t,clipID:c.id) }
        return try await renderer.frame(at:t)
    }
    func proposal() throws -> NLEProject {
        var p = model.project
        let i = model.sequenceIndex
        var seq = p.sequences[i]
        let current = page
        let ids = current == .match ? Set(items.map(\.id)) : Set([clip.id])
        try seq.changePicture(ids) { item in
            if current == .match { item.match77 = match; return }
            var m = draft
            if current == .track && useMask { try m.attach(mask,to:&item) }
            if current != .track && m.subject != (clip.motion77?.subject ?? []) {
                throw SequenceImport.Issue("Apply tracking changes before switching tools.")
            }
            if current == .camera && !m.camera.isEmpty { item.stabilization = nil }
            item.motion77 = m.subject.isEmpty && m.camera.isEmpty && !m.reframe ? nil : m
        }
        if current == .track && draft.analyzedEnd == nil && !draft.subject.isEmpty {
            throw SequenceImport.Issue("Choose Analyze to follow the locked point.")
        }
        if current == .track && !name.isEmpty {
            guard draft.analyzedEnd != nil else { throw SequenceImport.Issue("Analyze before attaching a title.") }
            var text = NLETitle()
            text.follows77 = true
            text.backgroundOpacity = 0.72
            text.y = -Double(seq.settings.height)*0.1
            text.size = max(10,Double(seq.settings.height)*0.042)
            seq.marks.append(.init(anchor:.clip(clip.id),start:0,end:clip.duration,text:name,isTitle:true,title:text))
        }
        if current == .frame {
            let copy = StudioMotion77.version(seq,ratio:ratio)
            p.sequences.append(copy)
            p.activeSequenceID = copy.id
        } else { p.sequences[i] = seq }
        return p
    }
    private func preview() async {
        guard let base, !stale else { return }
        do {
            try await Task.sleep(for:.milliseconds(90))
            let t = tick
            issue = ""
            let raw = page == .track
            let original = try await render(base,clip,t,raw)
            try Task.checkCancellation()
            before = original
            if page == .match, let ref {
                let other = try await render(base,ref,ref.start+Int64(referenceTime*Double(ref.duration-1)))
                try Task.checkCancellation()
                target = other
            }
            let candidate = try proposal()
            let output = try await render(candidate,clip,t)
            try Task.checkCancellation()
            after = output
            if page == .match {
                let rgb = try ColorMatch77.Stats(output).mean.map { String(format:"%.2f",$0) }
                numbers = "Mean RGB · "+rgb.joined(separator:"   ")
            }
        } catch { if !Task.isCancelled { after = nil; issue = error.localizedDescription } }
    }
    private func analyze() {
        guard let base, running == nil else { return }
        let camera = page == .camera
        let anchor = pts
        let state = draft
        let contourMask = !camera && useMask && mask.shape == .object79 ? mask : nil
        let half = Int64(interval*Double(NLETime.scale))
        let lo = half == 0 ? 0 : max(0,anchor-half)
        let hi = half == 0 ? clip.sourceOut : min(clip.sourceOut,anchor+half)
        issue = ""
        running = Task {
            defer { running = nil }
            do {
                let renderer = try NLEPicture(base,sequenceID:model.sequence.id)
                let motion = try await renderer.analyze77(clip,draft:state,camera:camera,anchor:anchor,range:lo...hi)
                let proposal: (StudioMotion77,PictureMask)?
                if let contourMask {
                    proposal = try await renderer.outline79(clip,motion:motion,mask:contourMask,range:lo...hi)
                } else { proposal = nil }
                try Task.checkCancellation()
                guard model.project == base else { throw NLEDocument.Failure.conflict }
                if let proposal { mask = proposal.1 }
                draft = proposal?.0 ?? motion
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
    private func photo(_ image:CGImage?) -> some View {
        ZStack {
            Color.black
            if let image { Image(decorative:image,scale:1).resizable().scaledToFit() }
            else { Text("No preview").foregroundStyle(.secondary) }
        }
    }
    private var reviewClip:NLEClip {
        var c = clip
        if useMask && page == .track {
            var m = draft
            try? m.attach(mask,to:&c)
        }
        return c
    }
    private var referenceView:some View {
        GeometryReader { geo in
            let aspect = Double(before?.width ?? 16)/Double(before?.height ?? 9)
            let w = min(geo.size.width,geo.size.height*aspect)
            let h = w/aspect
            let point = draft.target(pts)
            photo(before).frame(width:w,height:h)
                .overlay {
                    if page == .track && !draft.subject.isEmpty {
                        if useMask && mask.shape == .object79 {
                            let region = mask.sample(at:pts)
                            if region.contour79 != nil {
                                ContourOverlay79(box:region)
                                    .frame(width:w*region.width,height:h*region.height)
                                    .rotationEffect(.degrees(region.rotation79 ?? 0))
                                    .position(x:w*region.x,y:h*region.y)
                            }
                            Circle().stroke(EditSurfaceStyle.accent,lineWidth:2)
                                .frame(width:10,height:10).position(x:w*point.x,y:h*point.y)
                        } else {
                            Rectangle().stroke(EditSurfaceStyle.accent,lineWidth:2)
                                .frame(width:w*mask.box.width,height:h*mask.box.height).position(x:w*point.x,y:h*point.y)
                        }
                    }
                }
                .contentShape(Rectangle()).gesture(SpatialTapGesture().onEnded { v in
                    guard page == .track && running == nil else { return }
                    draft.pin(.init(x:v.location.x/w,y:v.location.y/h),at:pts)
                    issue = ""
                }).position(x:geo.size.width/2,y:geo.size.height/2)
        }
    }
    private var samples:some View {
        HStack(spacing:8) {
            if page == .match {
                photo(target)
                GeometryReader { geo in
                    photo(before).overlay {
                        photo(after).mask(alignment:.trailing) { Rectangle().frame(width:geo.size.width*(1-split)) }
                    }.overlay(alignment:.leading) { Rectangle().fill(.white).frame(width:1).offset(x:geo.size.width*split) }
                }
            } else {
                referenceView
                photo(after)
            }
        }.frame(height:190)
    }
    @ViewBuilder private var trackControls:some View {
        Text("Click a textured part of the subject. Analyze tracks both ways. Review the path and pin corrections in orange intervals.")
        HStack {
            Picker("Range",selection:$interval) {
                Text("Entire clip").tag(0.0)
                Text("± 0.5 s").tag(0.5)
                Text("± 2 s").tag(2.0)
                Text("± 5 s").tag(5.0)
            }
            Button("Clear path") {
                draft.subject = []; draft.analyzedEnd = nil; draft.maskID = nil
                name = ""; useMask = false
                issue = ""
            }.help("Keeps existing mask keys. Tracked titles return to their base position.")
            Button("Unlock") { if let j = draft.subject.firstIndex(where:{ $0.time == pts }) { draft.subject[j].locked = false } }
            Button("Analyze") { analyze() }.disabled(!draft.subject.contains(where: { $0.time == pts && $0.locked }))
        }
        HStack {
            Toggle("Follow with mask",isOn:$useMask)
            Picker("Effect",selection:$mask.effect) { ForEach(PictureMask.Effect.allCases,id:\.self) { Text($0.rawValue).tag($0) } }
            Picker("Shape",selection:Binding(get:{mask.shape},set:{ value in mask.shape = value; useMask = true })) { ForEach(PictureMask.Shape.allCases,id:\.self) { Text($0.rawValue).tag($0) } }
        }
        if useMask && mask.shape == .object79 {
            Text("Subject follows shape, size and rotation. Click inside, then Analyze. Missing contours use a box. Verify every frame before sharing.")
                .font(.caption).foregroundStyle(.secondary)
            if !mask.keys.isEmpty {
                Text("Contours · " + String(mask.keys.filter { $0.box.contour79 != nil }.count) + " / " + String(mask.keys.count) + "   ·   Touching subjects may be grouped.")
                    .font(.caption.monospacedDigit())
            }
        }
        HStack {
            if useMask && mask.shape == .object79 {
                Slider(value:$mask.feather) { Text("Feather") }
            } else {
                Slider(value:$mask.box.width,in:0.03...1) { Text("Width") }
                Slider(value:$mask.box.height,in:0.03...1) { Text("Height") }
            }
            TextField("Optional tracking title",text:$name)
        }
        if draft.subject.contains(where: { $0.lost }) && !(useMask && mask.shape == .object79) {
            Button("Interpolate uncertain spans between locked points") { draft.bridgeLoss() }
                .disabled(draft.subject.filter(\.locked).count < 2)
                .help("Replace each uncertain section between two locked points with a straight path. Review coverage before applying.")
        }
        if useMask && mask.effect == .saturation77 {
            Slider(value:$mask.strength) { Text("Local saturation") }
        }
        if let masks = clip.masks {
            Picker("Attach to",selection:Binding(get:{mask.id},set:{ id in mask = masks.first { $0.id == id } ?? PictureMask(); useMask = true })) {
                if !masks.contains(where: { $0.id == mask.id }) { Text("New mask").tag(mask.id) }
                ForEach(masks) { m in Text(m.effect.rawValue+" · "+m.id.uuidString.prefix(4)).tag(m.id) }
            }
        }
    }
    @ViewBuilder private var matchControls:some View {
        Picker("Reference clip",selection:$reference) {
            Text("Select a shot").tag(UUID?.none)
            ForEach(alternatives) { c in Text(c.name+" · "+SequenceText.timestamp(c.start)).tag(Optional(c.id)) }
        }
        Slider(value:$referenceTime) { Text("Reference frame") }
        HStack {
            Button("Match \(items.count) selected") {
                if let before,let target {
                    do { match = try ColorMatch77.fit(.init(before),.init(target)) }
                    catch { issue = error.localizedDescription }
                }
            }.disabled(ref == nil || target == nil)
            Slider(value:Binding(get:{match?.strength ?? 0},set:{match?.strength = $0})) { Text("Strength") }.disabled(match == nil)
            Slider(value:$split) { Text("Split") }
        }
        Text(numbers + (match?.uncertain == true ? " · Weak reference or source. Check shadows and highlights." : ""))
        HStack {
            TextField("Style name",text:$style)
            Button("Save Style") {
                var values = styles
                values[style] = match
                if let encoded = try? JSONEncoder().encode(values) { saved = encoded }
            }.disabled(style.isEmpty || match == nil)
            Menu("Use Style") { ForEach(styles.keys.sorted(),id:\.self) { key in Button(key) { match = styles[key] } } }.disabled(styles.isEmpty)
            Button("Clear Match") { match = nil }
        }
    }
    @ViewBuilder private var options:some View {
        switch page {
        case .track: trackControls
        case .match: matchControls
        case .camera:
            HStack {
                Button("Analyze camera") { analyze() }
                Button("Remove") { draft.camera = [] }
                Toggle("Preserve pans",isOn:$draft.pan)
                Stepper("Smooth \(draft.radius)",value:$draft.radius,in:1...60)
            }
            Slider(value:$draft.strength) { Text("Strength") }
            Slider(value:$draft.crop,in:0...0.5) { Text("Max crop \(Int(draft.crop*100))%") }
            Text("\(draft.camera.count) frames · \(draft.camera.filter(\.lost).count) low detail · inspect edges before applying.")
        case .frame:
            Picker("New sequence",selection:$ratio) {
                Text("Portrait 9:16").tag(9.0/16)
                Text("Square 1:1").tag(1.0)
                Text("Landscape 16:9").tag(16.0/9)
            }.pickerStyle(.segmented)
            Slider(value:$draft.margin,in:0...0.4) { Text("Subject margin \(Int(draft.margin*100))%") }
            Stepper("Smooth \(draft.ease) frames",value:$draft.ease,in:0...24)
            Text("Uses each shot’s tracked subject. Set or switch subjects with locked points in Track. Untracked shots use the center. Check text and edges.")
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            Picker("Motion & Color Match",selection:$page) { ForEach(Page.allCases,id:\.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).disabled(running != nil)
            HStack(spacing:8) {
                Text(page == .match ? "Reference" : page == .track ? "Source · masks off" : "Original").frame(maxWidth:.infinity,alignment:.leading)
                Text(page == .match ? "Before / after" : "Proposed sequence").frame(maxWidth:.infinity,alignment:.leading)
            }.font(.caption)
            samples
            Slider(value:$time) { Text(SequenceText.timestamp(tick)).monospacedDigit() }.disabled(running != nil)
            if draft.needsReview(reviewClip) {
                Text("Tracking uncertain · \(draft.warnings(reviewClip).count) intervals. Verify mask coverage.").foregroundStyle(.orange)
                TrackingWarnings77(clip:reviewClip,motion:draft,start:clip.start,stop:clip.end,width:670).frame(height:5)
            }
            ScrollView { VStack(alignment:.leading,spacing:9) { options }.disabled(running != nil) }
                .frame(height:page == .track && useMask && mask.shape == .object79 ? 230 : 160)
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange).lineLimit(2) }
            HStack {
                Button("Cancel") { running?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                if running != nil { ProgressView().controlSize(.small); Button("Stop Analysis") { running?.cancel() } }
                Spacer()
                Button(page == .frame ? "Create Version" : "Apply") {
                    do {
                        guard base == model.project else { throw NLEDocument.Failure.conflict }
                        try model.commit(proposal())
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }.amberPrimary().disabled(stale || running != nil || after == nil)
            }
        }.padding(18).frame(width:720).background(EditSurfaceStyle.base)
        .onAppear {
            base = model.project
            draft = clip.motion77 ?? StudioMotion77()
            if let m = clip.masks?.first(where: { $0.id == draft.maskID }) { mask = m; useMask = true }
            match = clip.match77
            page = color ? .match : .track
            time = min(1,max(0,Double(model.player.position-clip.start)/Double(max(1,clip.duration-1))))
            revision += 1
        }
        .onDisappear { running?.cancel() }
        .onChange(of:model.project) { stale = true; running?.cancel(); issue = "Project changed. Close and reopen this tool." }
        .onChange(of:page) { after = nil; issue = ""; revision += 1 }
        .onChange(of:time) { revision += 1 }
        .onChange(of:referenceTime) { target = nil; revision += 1 }
        .onChange(of:reference) { target = nil; revision += 1 }
        .onChange(of:match) { revision += 1 }
        .onChange(of:draft) { revision += 1 }
        .onChange(of:ratio) { revision += 1 }
        .onChange(of:mask) { revision += 1 }
        .onChange(of:useMask) { revision += 1 }
        .onChange(of:name) { revision += 1 }
        .task(id:revision) { await preview() }
    }
}
