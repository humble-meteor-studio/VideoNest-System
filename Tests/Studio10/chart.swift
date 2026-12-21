import CoreImage
// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
@testable import PlayerCore
@main @MainActor enum Check77 {
    static let root = URL.currentDirectory()
    static let unit = NLETime.scale/25
    static let store = NLEDocumentStore(directory:root.appending(path:"profile"))
    static func url(_ s:String) -> URL { root.appending(path:s) }
    static func ensure(_ ok:Bool,_ why:String) throws { if !ok { throw SequenceImport.Issue(why) } }
    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        do { try await run();print("PASS") } catch { print("FAIL",error);exit(1) }
    }
    static func sample(_ file:String) async throws -> NLEProject {
        let s = try await NLEImport.scan(url(file+".mov"))
        let c = NLEClip(sourceID:s.id,start:0,sourceIn:0,sourceOut:s.duration)
        let seq = NLESequence(name:file,settings:.init(width:320,height:192),tracks:[.init(name:"V1",kind:.video,clips:[c])])
        return NLEProject(sources:[s],sequences:[seq],activeSequenceID:seq.id)
    }
    static func render(_ p:NLEProject) throws -> NLEPicture { try NLEPicture(p,sequenceID:p.activeSequenceID!) }
    static func run() async throws {
        let task = CommandLine.arguments[1]
        if task == "color" {
            let a = try await sample("color"), b = try await sample("ref")
            let from = try await ColorMatch77.Stats(render(a).frame(at:0))
            let to = try await ColorMatch77.Stats(render(b).frame(at:0))
            let fit = ColorMatch77.fit(from,to)
            var graded = a
            graded.sequences[0].tracks[0].clips[0].match77 = fit
            let after = try await ColorMatch77.Stats(render(graded).frame(at:0))
            func delta(_ x:ColorMatch77.Stats) -> Double { zip(x.mean,to.mean).map { abs($0-$1) }.reduce(0,+) }
            print("P02",delta(from),delta(after),fit)
            try ensure(delta(after) < delta(from),"color difference")
            var readings = [[Double]]()
            for project in [a,b,graded] {
                let frame = try await render(project).frame(at:0)
                let bytes = try Analysis77.raster(CIImage(cgImage:frame),context:CIContext(),width:320,height:192,gray:false)
                let row = [32,96,160,224,288].flatMap { x -> [Double] in
                    let i = (96*320+x)*4
                    return [Double(bytes[i]),Double(bytes[i+1]),Double(bytes[i+2])]
                }
                readings.append(row)
                print("patches",row)
            }
            for i in [0,3,6] {
                func error(_ j:Int) -> Double { (i..<(i+3)).reduce(0.0){ $0 + abs(readings[j][$1]-readings[1][$1]) } }
                try ensure(error(2) < error(0),"patch "+String(i))
            }
            for i in 9...11 {try ensure(readings[2][i]+2 < readings[2][i+3] && readings[2][i+3] < 255, "highlights")}
            var two = a
            var second = a.sequences[0].tracks[0].clips[0]
            second.start = second.sourceOut
            second.id = UUID()
            two.sequences[0].tracks[0].clips.append(second)
            var both = two
            for i in 0...1 {both.sequences[0].tracks[0].clips[i].match77 = fit}
            let editor = try SequenceEditor(two,store:store)
            defer { editor.shutdown(discard:true) }
            try editor.commit(both);editor.undo(redo:false)
            try ensure(editor.project.sequences == two.sequences,"undo both")
            return
        }
    }
}
