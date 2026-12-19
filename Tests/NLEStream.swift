// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

@main enum StreamCheck {
    struct Failure: Error { let message: String }
    static let step = NLETime.scale / 25
    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    static func url(_ file: String) -> URL { root.appendingPathComponent(file) }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }
    static func main() async {
        do { try await run() } catch { print("FAIL", error); exit(1) }
    }
    static func project(_ file: String) async throws -> NLEProject {
        let source = try await NLEImport.scan(url(file))
        let video = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: source.duration)
        var audio = video
        audio.id = UUID()
        let sequence = NLESequence(name:"Assembly", settings:.init(width:384,height:192), tracks:[
            .init(name:"V1",kind:.video,clips:[video]), .init(name:"A1",kind:.audio,clips:[audio])])
        return NLEProject(sources:[source],sequences:[sequence])
    }
    static func write(_ project: NLEProject, _ range: Range<Int64>, _ name: String,
                      _ mode: NLEExportOptions.Mode) async throws {
        let job = try NLEExportJob(project: project, sequenceID: project.sequences[0].id,
                                   to: url(name), range: range, options: .init(mode:mode))
        try await job.start()
        _ = try await job.wait()
    }
    static func run() async throws {
        var original = try await project("original.mov")
        let seqID = original.sequences[0].id
        let full = 0..<step*50
        let cut = step*10..<step*40
        let options = try await NLESmartRender.inspect(original, sequenceID:seqID,range:cut)
        print("Inspection",options)
        try check(options.passthrough && options.copyVideo,"eligible clip")
        try check(options.keyframes == [0,step*10,step*20,step*30,step*40] &&
                  options.nearest(step*13) == step*10 && options.nearest(step*16) == step*20,"Snap")
        let edge = try await NLESmartRender.inspect(original,sequenceID:seqID,range:step*11..<step*40)
        try check(!edge.copyVideo && !edge.passthrough,"unsafe GOP in")
        let tail = try await NLESmartRender.inspect(original,sequenceID:seqID,range:step*10..<step*39)
        try check(!tail.copyVideo && !tail.passthrough,"unsafe GOP out")
        let reordered = try await project("reordered.mov")
        let blocked = try await NLESmartRender.inspect(reordered,sequenceID:reordered.sequences[0].id,range:full)
        try check(!blocked.copyVideo && !blocked.passthrough && !blocked.keyframes.isEmpty,"B frames")
        print("PASS nearest full sync sample, both non-IDR boundaries refused, B-frame GOP refused")
        try await write(original,full,"all.mov",.copy)
        print("Wrote whole")
        try await write(original,cut,"cut.mov",.copy)
        print("Wrote cut")
        original.sequences[0].tracks[1].clips[0].gain = 0.25
        let sound = try await NLESmartRender.inspect(original,sequenceID:seqID,range:cut)
        try check(sound.copyVideo && !sound.passthrough,"audio change")
        try await write(original,cut,"mix.mov",.remix)
        print("Wrote remix")
        original.sequences[0].tracks[0].clips[0].scale = 0.9
        let changed = try await NLESmartRender.inspect(original,sequenceID:seqID,range:cut)
        try check(!changed.copyVideo && !changed.passthrough,"modified picture")
        do {
            try await write(original,cut,"refuse.mov",.remix)
            throw Failure(message:"modified picture written")
        } catch is NLESmartRender.Failure {}
        try check(!FileManager.default.fileExists(atPath:url("refuse.mov").path),"partial output")
        print("PASS render-only changes block direct stream export")
    }
}
