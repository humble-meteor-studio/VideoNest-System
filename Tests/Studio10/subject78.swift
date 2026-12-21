import Foundation
@testable import PlayerCore
@main enum Dog {
 static func main() async throws {
  let here = URL.currentDirectory()
  let src = try await NLEImport.scan(here.appending(path:"dog.mov"))
  let scale = NLETime.scale
  let start = 14*scale
  var clip = NLEClip(sourceID:src.id,start:0,sourceIn:start,sourceOut:start+2*scale,linkID:UUID())
  var sound = clip
  sound.id = UUID()
  var seq = NLESequence(name:"Dog",tracks:[.init(name:"V1",kind:.video,clips:[clip]),.init(name:"A1",kind:.audio,clips:[sound])])
  seq.settings.width = 640;seq.settings.height = 360
  var p = NLEProject(sources:[src],sequences:[seq],activeSequenceID:seq.id)
  let engine = try NLEPicture(p,sequenceID:seq.id)
  var m = StudioMotion77()
  let at = src.presentationTime(at:start)!
  let locks = [(0.40,0.35)]
  for (i,p) in locks.enumerated() {
    m.pin(CGPoint(x:p.0,y:p.1), at:src.presentationTime(at:start+Int64(i)*scale/4)!)
  }
  m = try await engine.analyze77(clip,draft:m,camera:false,anchor:at,range:0...clip.sourceOut)
  print("one pin, no interpolation",m.warnings(clip).count,"warnings",m.subject.filter(\.lost).count,"uncertain frames")
  for (i,s) in m.subject.enumerated() where i % 15 == 0 { print(i,s.x,s.y,s.lost) }
  guard m.subject.filter(\.locked).count == 1, m.subject.count >= 119 else { throw CocoaError(.fileReadCorruptFile) }
  m = try await engine.analyze77(clip,draft:m,camera:true,anchor:at,range:0...clip.sourceOut)
  clip.motion77 = m
  var ramp = Ramp77()
  ramp.method = .blend
  clip.ramp = .multi(ramp)
  seq.tracks[0].clips[0] = clip
  seq.tracks[1].clips[0].ramp = clip.ramp
  var title = NLETitle()
  title.size = 21
  title.backgroundOpacity = 0.6
  title.y = -62; title.follows77 = true
  seq.marks.append(.init(anchor:.clip(clip.id),start:0,end:2*scale,text:"Hundarna · Gräsplan",isTitle:true,title:title))
  let phone = StudioMotion77.version(seq,ratio:9.0/16)
  p.sequences = [seq,phone]
  let store = NLEDocumentStore(directory:here.appending(path:"profile"))
  let url = here.appending(path:"single-point.vnedit")
  _ = try store.save(p,to:url)
  let read = try store.open(url)
  for (i,s) in read.project.sequences.enumerated() {
   try await NLEWriter.write(read.project,sequenceID:s.id,to:here.appending(path:"dog-\(i).mov"))
  }
  print("PASS dog",m.subject.count,"tracked samples",m.warnings(clip).count,"uncertain intervals")
 }
}
