// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
@testable import PlayerCore

@main enum Audio79 {
    static func main() async throws {
        let cwd = URL.currentDirectory().standardizedFileURL
        let src = try await NLEImport.scan(cwd.appending(path:"Stereo.wav"))
        let settings = NLESettings(width:320,height:180,fpsNumerator:30_000,fpsDenominator:1001)
        let step = settings.frameDuration!
        let a = NLEClip(sourceID:src.id,start:step,sourceIn:3*step,sourceOut:6*step,gain:0.5)
        let b = NLEClip(sourceID:src.id,start:a.end,sourceIn:0,sourceOut:2*step)
        let seq = NLESequence(name:"Edit",settings:settings,tracks:[.init(name:"Dialog",kind:.audio,clips:[b,a])])
        let doc = NLEProject(sources:[src],sequences:[seq])
        let plan = try StudioAAF(doc,sequenceID:seq.id,handles:1,reference:true)
        let folder = cwd.appending(path:"Edit")
        try await plan.export(to:folder)
        let mix = try AVAudioFile(forReading:folder.appending(path:"Reference.wav"))
        precondition(mix.length == 9610 && mix.fileFormat.channelCount == 2)
        let pcm = AVAudioPCMBuffer(pcmFormat:mix.processingFormat,frameCapacity:9610)!
        try mix.read(into:pcm)
        precondition(abs(abs(pcm.floatChannelData![0][1800])-0.125)<0.001)
        do { try await plan.export(to:folder); fatalError("destination overwritten") } catch {}
        try await NLEMedia.verify(src)
        print("PASS sample grid, real reference level, collision, original")
    }
}
