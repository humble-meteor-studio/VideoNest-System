import Foundation
@testable import PlayerCore
@main enum E0 {
 static func main() async throws {
  let here = URL.currentDirectory()
  let src = try await NLEImport.scan(here.appending(path:"follow.mov"))
  let clip = NLEClip(sourceID:src.id,start:0,sourceIn:0,sourceOut:src.duration)
  var seq = NLESequence(name:"E0",tracks:[.init(name:"V1",kind:.video,clips:[clip]),.init(name:"A1",kind:.audio,clips:[clip])])
  seq.tracks[1].clips[0].id = UUID()
  seq.settings.width = 320;seq.settings.height = 192
  let p = NLEProject(sources:[src],sequences:[seq],activeSequenceID:seq.id)
  _ = try NLEDocumentStore(directory:here.appending(path:"profile")).save(p,to:here.appending(path:"old.vnedit"))
  try await NLEWriter.write(p,sequenceID:seq.id,to:here.appending(path:"old.mov"))
  print("E0 saved",src.presentationTimes.count)
 }
}
