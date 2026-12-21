// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import Foundation

@main enum InterchangeTest {
    static func main() throws {
        let tick = NLETime.scale / 25
        let src = NLESource(url: URL(fileURLWithPath: "/Media/Räven #1.mov"), duration: 100*tick)
        let a = NLEClip(sourceID: src.id, start: 0, sourceIn: 10*tick, sourceOut: 60*tick)
        let b = NLEClip(sourceID: src.id, start: 10*tick, sourceIn: 3*tick, sourceOut: 13*tick)
        let c = NLEClip(sourceID: src.id, start: 0, sourceIn: 10*tick, sourceOut: 58*tick)
        let d = NLEClip(sourceID: src.id, start: 12*tick, sourceIn: 4*tick, sourceOut: 11*tick)
        var seq = NLESequence(name: "Assembly", tracks: [
            .init(name: "V1", kind: .video, clips: [a]),
            .init(name: "V2", kind: .video, clips: [b]),
            .init(name: "A1", kind: .audio, clips: [c]),
            .init(name: "A2", kind: .audio, clips: [d], muted: true)])
        func encode() throws -> Data {
            try SequenceOTIO.data(.init(sources: [src], sequences: [seq]), sequenceID: seq.id)
        }
        let bytes = try encode()
        let root = try JSONSerialization.jsonObject(with: bytes) as! [String:Any]
        let stack = root["tracks"] as! [String:Any]
        let rows = stack["children"] as! [[String:Any]]
        precondition(rows.count == 4 && rows[3]["enabled"] as? Bool == false)
        let inserts = rows[1]["children"] as! [[String:Any]]
        precondition(inserts.map { $0["OTIO_SCHEMA"] as! String } == ["Gap.1","Clip.2","Gap.1"])
        try bytes.write(to: URL(fileURLWithPath: "test.otio"), options: .withoutOverwriting)
        seq.tracks[0].clips[0].reverse = true
        do { _ = try encode(); fatalError("Reverse must not be silently lost") }
        catch SequenceOTIO.Issue.timing {}
        print("PASS OTIO four tracks, gaps, audio state, unsupported retime rejected")
    }
}
