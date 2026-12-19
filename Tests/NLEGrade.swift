// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import CryptoKit

@main enum Grade {
    static let step = NLETime.scale / 25
    static let settings = NLESettings(width: 384, height: 192)
    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    static func url(_ file: String) -> URL { root.appendingPathComponent(file) }
    struct Failure: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }
    static func main() async {
        do { try await run() } catch { print("FAIL", error); exit(1) }
    }
    static func pixels(_ image: CGImage) -> [Int] {
        NLEPicture.histogram(image).map { channel in channel.firstIndex(of: channel.max()!)! }
    }
    static func project(_ source: NLESource, _ changes: NLEAdjustments?) -> NLEProject {
        var clip = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: 20*step)
        clip.adjustments = changes
        let seq = NLESequence(name:"Grade",settings:settings,tracks:[.init(name:"V1",kind:.video,clips:[clip])])
        return NLEProject(sources:[source],sequences:[seq])
    }
    static func image(_ project: NLEProject) async throws -> CGImage {
        try await NLEPicture(project, sequenceID: project.sequences[0].id).frame(at: 0)
    }
    static func run() async throws {
        let gray = try await NLEImport.scan(url("gray.mov")), hdr = try await NLEImport.scan(url("hdr.mp4"))
        let before = try await image(project(gray,nil))
        let base = pixels(before)
        try check(NLEPicture.histogram(before).allSatisfy { $0.reduce(0,+) == 384*192 }, "histogram")
        let automatic = NLEPicture.automatic(before)
        let corrected = pixels(try await image(project(gray,automatic)))
        try check(corrected[0] > base[0], "automatic exposure")
        print("PASS Rec.709 RGB histogram",base,"auto",corrected)
        for source in [gray,hdr] {
            var a = NLEAdjustments()
            let prior = pixels(try await image(project(source,nil)))
            a.exposure = 1
            let lifted = pixels(try await image(project(source,a)))
            a.intensity = 0
            let reset = pixels(try await image(project(source,a)))
            try check(prior == reset && lifted[0] > prior[0]+10,"SDR/HDR intensity")
            print("PASS",source.url.lastPathComponent,prior,"+1 EV",lifted,"reset",reset)
        }
        var a = NLEAdjustments()
        a.red = [1,1,1,1,1]
        a.green = [0,0,0,0,0]
        let curves = pixels(try await image(project(gray,a)))
        try check(curves[0] > 245 && curves[1] < 10 && abs(curves[2]-base[2]) < 4,"RGB curves")
        print("PASS independently edited curves",curves)
        a = NLEAdjustments(exposure: 0.25, brightness: 0.03, contrast: 1.08, temperature: 4200,
                           tint: 22, saturation: 1.2, highlights: -0.5, shadows: 0.2, blacks: 0.1, sharpness: 0.5)
        let combined = pixels(try await image(project(gray,a)))
        print("Combined controls",combined)
        try check(combined[0] != combined[2], "temperature and tint")
        var data = [Float]()
        for _ in 0..<8 { data += [0,1,0,1] }
        let lut = data.withUnsafeBytes { Data($0) }
        let digest = SHA256.hash(data: lut).map { String(format:"%02x",$0) }.joined()
        let cube = NLEColorCube(dimension:2,rgba:lut,name:"Green.cube",digest:digest)
        a = NLEAdjustments(cube:cube)
        let green = pixels(try await image(project(gray,a)))
        try check(green[1] > 245 && green[0] < 8 && green[2] < 8,"LUT")
        var animated = project(gray,a)
        animated.sequences[0].tracks[0].clips[0].keyframes = [
            .init(property:.effect,source:0,value:0), .init(property:.effect,source:step*10,value:1)]
        let engine = try NLEPicture(animated,sequenceID:animated.sequences[0].id)
        try check(pixels(try await engine.frame(at:0)) == base, "keyframe before")
        try check(pixels(try await engine.frame(at:10*step)) == green, "keyframe after")
        a.cube?.digest = String(repeating:"0",count:64)
        do {
            _ = try await image(project(gray,a))
            throw Failure(message:"wrong digest")
        } catch NLEPicture.Failure.missingLUT {}
        for permitted in [false,true] {
            var grading = NLEAdjustments(cube:cube)
            grading.cube?.allowPortable = permitted
            let input = project(gray,grading)
            let plan = try await NLEPortable.prepare(input,selected:[gray.id])
            let path = try await NLEPortable.collect(plan,to:url(permitted ? "allowed":"private"))
            guard var reopened = try await NLEPortable.open(path) else { throw Failure(message:"transfer") }
            let saved = reopened.sequences[0].tracks[0].clips[0].adjustments?.cube
            try check((saved?.rgba != nil) == permitted && saved?.digest == digest,"LUT permissions")
            if !permitted {
                do {
                    _ = try await image(reopened)
                    throw Failure(message:"missing LUT was ignored")
                } catch NLEPicture.Failure.missingLUT {}
                reopened.sequences[0].tracks[0].clips[0].adjustments?.cube = cube
            }
            try check(pixels(try await image(reopened)) == green,"relink")
        }
        print("PASS LUT digest, intensity keys, omission and relink, explicit transfer")
        try await motion()
    }

    static func motion() async throws {
        let source = try await NLEImport.scan(url("vfr.mov"))
        for mode in ["normal","ramp","reverse"] {
            var clip = NLEClip(sourceID:source.id,start:0,sourceIn:0,sourceOut:step*40,linkID:UUID())
            clip.ramp = mode == "ramp" ? 0.5 : nil
            clip.reverse = mode == "reverse"
            var sound = clip
            sound.id = UUID()
            sound.audio = NLEAudioSettings(role:.music)
            let sequence = NLESequence(name:mode, settings:settings, tracks:[
                .init(name:"V1",kind:.video,clips:[clip]), .init(name:"A1",kind:.audio,clips:[sound])
            ], marks:[.init(anchor:.sequence,start:15*step,end:25*step,text:"Åland",isTitle:true)])
            let project = NLEProject(sources:[source],sequences:[sequence])
            let preview = try NLEPicture(project,sequenceID:sequence.id)
            let start = ProcessInfo.processInfo.systemUptime
            for i in 0..<40 {
                let frame = try await preview.frame(at:Int64(i)*step)
                try check(frame.width == 384,"frame")
            }
            let elapsed = ProcessInfo.processInfo.systemUptime-start
            print("40 frames", mode, String(format:"%.2f ms/frame",elapsed*25))
            try await NLEWriter.write(project, sequenceID:sequence.id,to:url(mode+".mov"))
        }
    }
}
