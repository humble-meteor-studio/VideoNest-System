// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
@preconcurrency import AVFoundation
import MediaToolbox
import Synchronization
@testable import PlayerCore

// Measure each track before zeroing its buffers. AVPlayer.isMuted can skip decoding.
// Count positive zero crossings on the first channel of the two test tones.
private final class Tone: Sendable {
    let count = Atomic<Int>(0)
    let cycles = Atomic<Int>(0)
    let stride = Atomic<Int>(0)
    let rate = Atomic<Int>(0)

    func tap() throws -> MTAudioProcessingTap {
        var callbacks = MTAudioProcessingTapCallbacks(version:0,
            clientInfo:Unmanaged.passUnretained(self).toOpaque(),
            init:{ _, info, storage in
                storage.pointee = Unmanaged<Tone>.fromOpaque(info!).retain().toOpaque()
            }, finalize:{ tap in
                Unmanaged<Tone>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            }, prepare:{ tap, _, format in
                let t = Unmanaged<Tone>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let spec = format.pointee
                guard spec.mFormatFlags & kAudioFormatFlagIsFloat != 0, spec.mBitsPerChannel == 32 else { return }
                t.stride.store(Int(spec.mBytesPerFrame)/4,ordering:.relaxed)
                t.rate.store(Int(spec.mSampleRate),ordering:.relaxed)
            }, unprepare:nil, process:{ tap, n, _, buffers, frames, flags in
                let t = Unmanaged<Tone>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let status = MTAudioProcessingTapGetSourceAudio(tap,n,buffers,flags,nil,frames)
                guard status == noErr else { frames.pointee = 0; return }
                defer {
                    for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
                        if let ptr = buffer.mData { memset(ptr,0,Int(buffer.mDataByteSize)) }
                    }
                }
                let stride = t.stride.load(ordering:.relaxed)
                let b = buffers.pointee.mBuffers
                guard stride > 0, let data = b.mData, frames.pointee > 1, frames.pointee*stride*4 <= b.mDataByteSize else { return }
                let v = data.assumingMemoryBound(to:Float.self)
                var crossings = 0
                for i in 1..<frames.pointee where v[(i-1)*stride] <= 0 && v[i*stride] > 0 { crossings += 1 }
                t.cycles.wrappingAdd(crossings,ordering:.relaxed)
                t.count.wrappingAdd(frames.pointee,ordering:.relaxed)
            })
        var tap:MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(nil,&callbacks,kMTAudioProcessingTapCreationFlag_PreEffects,&tap) == noErr,
              let tap else { throw Failure(note:"PCM tap") }
        return tap
    }
    var sample:(Int,Int) { (count.load(ordering:.relaxed),cycles.load(ordering:.relaxed)) }
}

private struct Failure: Error { let note:String }
@main @MainActor enum Check {
    static func require(_ ok:Bool,_ reason:String) throws { if !ok { throw Failure(note:reason) } }
    static func wait(_ reason:String, _ ready:()->Bool) async throws {
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(for:.milliseconds(15))
        }
        throw Failure(note:reason)
    }
    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = URL.currentDirectory().standardizedFileURL
        guard ReviewStore.storageDirectory.path.hasPrefix(root.path+"/"),
              ProcessInfo.processInfo.processName.hasPrefix("VN-Watch-Audio-") else { exit(2) }
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain([PlayerPreferences.preferredAudioLanguage:"sv",
            PlayerPreferences.preferredSubtitleLanguage:"sv",PlayerPreferences.loadMatchingSubtitles:true,
            PlayerPreferences.startPaused:true],forName:UserDefaults.argumentDomain)
        let c = PlaybackCoordinator()
        c.player.isMuted = true
        c.shouldAutoplay = {false}
        do { try await exercise(c,root); await c.shutdown() }
        catch {print("FAIL",error);await c.shutdown();exit(1)}
    }
    static func exercise(_ c:PlaybackCoordinator,_ root:URL) async throws {
        let picker = c.audioTracks
        func open(_ name:String) async throws -> AVPlayerItem {
            let url = root.appending(path:name+".mp4")
            c.open(url)
            try await wait(name){c.phase == .ready}
            guard let item = c.player.currentItem else { throw Failure(note:name) }
            let group = try await item.asset.loadMediaSelectionGroup(for:.audible)
            print(name,"audio group",group?.options.count ?? 0,"menu",picker.options.map{$0.title},
                  "enabled",item.tracks.filter{$0.assetTrack?.mediaType == .audio}.map{$0.isEnabled})
            return item
        }
        let asset = AVURLAsset(url:root.appending(path:"Both.mp4"))
        let item = AVPlayerItem(asset:asset)
        let sources = try await asset.loadTracks(withMediaType:.audio)
        let meters = [Tone(),Tone()]
        let mix = AVMutableAudioMix()
        mix.inputParameters = try sources.enumerated().map { index,track in
            let input = AVMutableAudioMixInputParameters(track:track)
            input.audioTapProcessor = try meters[index].tap()
            return input
        }
        item.audioMix = mix
        c.player.replaceCurrentItem(with:item)
        try await wait("ready"){item.status == .readyToPlay}
        let audio = item.tracks.filter { $0.assetTrack?.mediaType == .audio }
        await picker.configure(for:item)
        print("options",picker.options.map{$0.title},audio.map{$0.isEnabled})
        try require(audio.count == 2 && picker.options.count == 2,"missing track for double default")
        func signal(_ index:Int) async throws {
            try await Task.sleep(for:.milliseconds(250))
            let initial = meters.map{$0.sample}
            try await Task.sleep(for:.milliseconds(430))
            var frequencies = [Int]()
            for i in meters.indices {
                let current = meters[i].sample
                frequencies.append((current.1-initial[i].1)*meters[i].rate.load(ordering:.relaxed)/max(1,current.0-initial[i].0))
            }
            print("PCM",frequencies,"enabled",audio.map{$0.isEnabled})
            try require(abs(frequencies[index] - [440,880][index]) < 22 && frequencies[1-index] == 0,
                        "wrong signal or double audio")
            try require(audio[index].isEnabled && !audio[1-index].isEnabled,"exclusive track")
        }
        c.player.volume = 0.01
        c.player.isMuted = false
        c.player.play()
        try await wait("play"){ c.player.currentTime().seconds > 0.3 }
        try await signal(1)
        picker.select(0)
        try await signal(0)
        picker.select(nil)
        try await signal(1)
        c.player.pause()
        c.player.isMuted = true
        c.player.replaceCurrentItem(with:nil)
        picker.clearItem()
        print("PASS preferred Swedish, manual English, automatic Swedish")
        // Related cases use the same flow as Watch: open, select and reset.
        for name in ["Normal","Single","Watch","Same","One","Silent"] {
            guard FileManager.default.fileExists(atPath:root.appending(path:name+".mp4").path) else { continue }
            let next = try await open(name)
            let tracks = next.tracks.filter { $0.assetTrack?.mediaType == .audio }
            let expected = name == "Silent" ? 0 : name == "One" ? 1 : 2
            try require(picker.options.count == expected && picker.selection == nil,"stale menu or selection: "+name)
            guard expected == 2 else { continue }
            try require(Set(picker.options.map{$0.title}).count == 2,"ambiguous labels")
            if name == "Single" || name == "Watch" {
                try await wait("sidecar") { c.subtitles.text == "Blå ö!" }
            }
            if name == "Normal" || name == "Single" {
                guard let group = try await next.asset.loadMediaSelectionGroup(for:.audible) else { throw Failure(note:"missing native group") }
                func language()->String? {
                    TrackLanguage.code(next.currentMediaSelection.selectedMediaOption(in:group)?.extendedLanguageTag)
                }
                try await wait("native preference"){language()=="sv"}
                picker.select(0)
                try await wait("native manual"){language()=="en"}
                picker.select(nil)
                try await wait("native automatic"){language()=="sv"}
            } else {
                let automatic = name == "Watch" ? 1 : 0
                func active(_ i:Int)->Bool {tracks[i].isEnabled && !tracks[1-i].isEnabled}
                try require(active(automatic),"automatic track for "+name)
                picker.select(1-automatic)
                try require(active(1-automatic),"manual switch for "+name)
                picker.select(nil)
                try require(active(automatic),"reset for "+name)
                c.seek(to:1.0)
                try await wait("seek and selection"){abs(c.player.currentTime().seconds-1)<0.12 && active(automatic)}
            }
            if name == "Single" || name == "Watch" {
                try require(c.subtitles.text == "Blå ö!","subtitle lost on language switch")
            }
            picker.select(1)
        }
        print("PASS menu, group, subtitles, seek, fallback and switching items")
    }
}
