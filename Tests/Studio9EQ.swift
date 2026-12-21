// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

@main enum Studio9EQ {
    static func main() async throws {
        for rate in [44100,48000,96000] {
            var studio = StudioSound()
            for i in studio.bands.indices {
                studio.bands[i].db = [4.0,-6,8,-3,6,-9][i]
                studio.bands[i].q = 1.2
            }
            var worst = 0.0
            let frequencies = [20,40,80,110,180,250,360,600,800,1250,1800,2500,3500,5000,7100,9000,11000,14000,16000,20000]
            let filters = studio.bands.map { SoundFilter($0,rate:rate) }
            for hz in frequencies {
                let predicted = filters.reduce(0.0) { $0 + $1.db(at:Double(hz),rate:rate) }
                let rack = SoundRack(studio,rate:rate)
                var input = 0.0, output = 0.0
                for n in 0..<(rate/5) {
                    let x = 0.05*sin(2*Double.pi*Double(hz*n)/Double(rate))
                    let y = Double(rack.process(SoundFrame(repeating:Float(x)))[0])
                    if n >= rate/10 { input += x*x; output += y*y }
                }
                let measured = 10*log10(output/input)
                guard measured.isFinite else { throw StudioWave.Failure.format }
                worst = max(worst,abs(predicted-measured))
            }
            print("Six-band sweep Hz",rate,frequencies.count,"tones, worst response error dB",worst)
            guard worst < 0.08 else { throw StudioWave.Failure.format }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vn9-eq-\(UUID())",isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        let url = root.appendingPathComponent("source.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate:48000,channels:2)!
        let tone = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:288000)!
        tone.frameLength = 288000
        for i in 0..<288000 {
            let hz: Double = i < 240000 ? 1500 : 3000
            let x = Float((i < 240000 ? 0.5 : 0.8)*sin(2*Double.pi*hz*Double(i)/48000))
            tone.floatChannelData![0][i] = x
            tone.floatChannelData![1][i] = -x
        }
        let sink = try AVAudioFile(forWriting:url,settings:[AVFormatIDKey:kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey:24,AVSampleRateKey:48000,AVNumberOfChannelsKey:2])
        try sink.write(from:tone)
        sink.close()
        let source = NLESource(url:url,duration:NLETime.scale*6)
        for t in [0,5] {
            let clip = NLEClip(sourceID:source.id,start:0,sourceIn:Int64(t)*NLETime.scale,sourceOut:NLETime.scale*6)
            let measure = try await MicPreview.measure(clip,source:source,count:2,spectrum:true)
            guard let s = measure.spectrum,let bin = s.strongest,
                  s.step*Double(bin) == (t == 0 ? 1500 : 3000),
                  abs(s.db[bin]-(t == 0 ? -6.0206 : -1.9382)) < 0.02 else { throw StudioWave.Failure.format }
            print("PASS opposite phase 48 kHz stereo · In",t,"s · peak",s.step*Double(bin),"Hz",s.db[bin],"dBFS")
        }
    }
}
