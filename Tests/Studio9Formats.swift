// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

@main enum Studio9Formats {
    static func main() async throws {
        for name in CommandLine.arguments.dropFirst() {
            let url = URL(fileURLWithPath:name)
            do {
                guard let db = try await AudioPeakMeter.readFile(url) else { throw StudioWave.Failure.length }
                let media = NLESource(url:url,duration:NLETime.scale*2)
                let clip = NLEClip(sourceID:media.id,start:0,sourceIn:0,sourceOut:media.duration)
                let seq = NLESequence(name:"test",tracks:[.init(name:"audio",kind:.audio,clips:[clip])])
                let doc = NLEProject(sources:[media],sequences:[seq])
                let mixer = try NLEAudioMixer(project:doc,sequence:seq,range:NLETime.scale..<media.duration)
                let levels = try await mixer.measure()
                guard levels.frames == 48000, let peak = levels.samplePeakDB else { throw StudioWave.Failure.length }
                print("PASS",url.lastPathComponent,"decoded dBTP",db,"second-half NLE sample peak",peak)
            } catch { print("FAIL",url.lastPathComponent,error) }
        }
    }
}
