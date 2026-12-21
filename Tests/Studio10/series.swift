// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import PlayerCore
@main enum Series77 {
 static func main() async throws {
    let dir = URL.currentDirectory()
    let store = NLEDocumentStore(directory:dir.appending(path:"profile"))
    let original = try store.inspect(URL(fileURLWithPath:CommandLine.arguments[1])).project
    var p = original
    let seq = p.sequences[2]
    var master = seq.duplicate()
    master.name = "Graphics"
    var cue = SequenceText.Template.lower.cue(at:0,duration:seq.duration,settings:seq.settings)!
    cue.text = "Östergötland"
    master.marks = [cue]
    p.sequences.append(master)
    var cut = seq.duplicate()
    cut.name = "Series"
    let style = PictureRecipe77(id:UUID(), name:"Interview",effects:[PictureEffect(kind:.grain,intensity:0.14,enabled:true)],clipBlend:nil)
    let recipe = try PictureRecipe77.decode(JSONEncoder().encode([style]))!.first!
    let match = ColorMatch77(slopes:[1.054,1.057,1.09],offsets:[0.042,0.018,0.018])
    for i in cut.tracks[0].clips.indices {
        cut.tracks[0].clips[i].pictureEffects = recipe.effects
        cut.tracks[0].clips[i].match77 = match
    }
    let i = p.sequences.count
    p.sequences.append(cut)
    p.activeSequenceID = cut.id
    _ = try GraphicLinks77.link(&p,index:i,master:master.id,at:0)
    p.sequences[i-1].marks[0].text = "Åsa • Avsnitt 2"
    try GraphicLinks77.refresh(&p,master:master.id,limit:NLEDocument.markLimit)
    let phone = StudioMotion77.version(p.sequences[i],ratio:9.0/16)
    precondition(phone.tracks[0].clips.map(\.start) == seq.tracks[0].clips.map(\.start))
    precondition(phone.tracks[0].clips.map(\.end) == seq.tracks[0].clips.map(\.end))
    p.sequences.append(phone)
    let path = dir.appending(path:"Series.vnedit")
    _ = try store.save(p,to:path)
    let restored = try store.open(path).project
    precondition(restored == p && restored.sequences[2] == seq)
    for format in [SequenceExchange.otio,.fcpxml] {
        let out = try format.prepare(restored,sequenceID:cut.id)
        print(out.report)
        let dest = dir.appending(path:"Series."+format.rawValue)
        try await format.export(out,snapshot:restored,sequenceID:cut.id,to:dest,movie:false)
        let back = try await SequenceExchange.load(dest)
        precondition(back.sequence.duration == seq.duration)
    }
    for (id,file) in [(cut.id,"Interview.mov"),(phone.id,"Phone.mov")] {
        try await NLEWriter.write(restored,sequenceID:id,to:dir.appending(path:file))
    }
    print("PASS S01 combined series, linked title, two edits, vertical boundaries and exchange")
 }
}
