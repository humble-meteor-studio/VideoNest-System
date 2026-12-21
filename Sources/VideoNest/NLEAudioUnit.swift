// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import AudioToolbox

extension SoundInsert {
    static func choices() -> [SoundInsert] {
        let mask = AudioComponentDescription(componentType:kAudioUnitType_Effect,
                                             componentSubType:0,componentManufacturer:0,
                                             componentFlags:0,componentFlagsMask:0)
        return AVAudioUnitComponentManager.shared().components(matching: mask).compactMap { component in
            let d = component.audioComponentDescription
            return SoundInsert(name: component.name, manufacturer:d.componentManufacturer, subtype:d.componentSubType)
        }.sorted { $0.name < $1.name }
    }

    var trusted: Bool { UserDefaults.standard.bool(forKey:key) }
    func allowOnThisMac() { UserDefaults.standard.set(true, forKey:key) }
}

/// Explicit local opt-in. The project identifies a unit, never a library
/// path, executable or arbitrary state blob. Permit effect units only with
/// matching I/O, known parameter ranges and zero reported delay.
final class StudioInsert {
    struct Issue: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }
    let spec: SoundInsert
    private let unit: AVAudioUnitEffect
    private let buffer: AVAudioPCMBuffer
    private var frame = 0.0
    init(_ spec: SoundInsert, rate: Int, channels: Int) throws {
        self.spec = spec
        guard spec.valid, spec.trusted, SoundInsert.choices().contains(where: { $0.key == spec.key && $0.name == spec.name }) else {
            throw Issue(message: "\(spec.name) is unavailable. Check Audio → Enhance to enable it locally or choose Bypass.")
        }
        let d = AudioComponentDescription(componentType:kAudioUnitType_Effect,
                                          componentSubType:spec.subtype, componentManufacturer:spec.manufacturer,
                                          componentFlags:0, componentFlagsMask:0)
        unit = AVAudioUnitEffect(audioComponentDescription:d)
        guard let format = AVAudioFormat(standardFormatWithSampleRate:Double(rate),channels:UInt32(channels)),
              let buf = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:2048) else {
            throw Issue(message:"\(spec.name) requires a different bus layout.")
        }
        buffer = buf
        try unit.withAUAudioUnit { au in
            guard au.inputBusses.count == 1, au.outputBusses.count == 1 else {
                throw Issue(message: "This unit requires a different bus layout.")
            }
            try au.outputBusses[0].setFormat(format)
            try au.inputBusses[0].setFormat(format)
            for setting in spec.settings ?? [] {
                guard let param = au.parameterTree?.parameter(withAddress:setting.address),
                      param.identifier == setting.identifier, param.flags.contains(.flag_IsWritable),
                      setting.value >= param.minValue, setting.value <= param.maxValue else {
                    throw Issue(message:"A saved parameter for \(spec.name) is unavailable. Reset parameters or bypass this unit.")
                }
                param.value = setting.value
            }
            au.maximumFramesToRender = 2048
            try au.allocateRenderResources()
            guard au.latency == 0 else {
                au.deallocateRenderResources()
                throw Issue(message:"\(spec.name) reports latency and cannot be used in a zero-delay chain.")
            }
        }
    }
    struct Control: Sendable, Identifiable {
        let id: UInt64
        let identifier: String
        let name: String
        let initial: Float
        let range: ClosedRange<Double>
    }

    /// The inspector never instantiates a unit until explicitly requested.
    @concurrent static func controls(_ spec: SoundInsert, rate: Int, channels: Int) async throws -> [Control] {
        var factory = spec
        factory.settings = nil
        let instance = try StudioInsert(factory, rate:rate, channels:channels)
        return instance.unit.withAUAudioUnit { au in
            (au.parameterTree?.allParameters ?? []).compactMap { p -> Control? in
                guard p.flags.contains(.flag_IsWritable), p.flags.contains(.flag_IsReadable),
                      !p.identifier.isEmpty, p.maxValue.isFinite, p.minValue.isFinite,
                      p.minValue < p.maxValue, p.value.isFinite,
                      [.generic,.hertz,.decibels,.seconds,.milliseconds,.percent,.linearGain,
                       .cents,.rate,.octaves,.relativeSemiTones,.BPM,.ratio,.degrees].contains(p.unit)
                else { return nil }
                return Control(id:p.address,identifier:p.identifier,name:p.displayName,initial:p.value,
                               range:Double(p.minValue)...Double(p.maxValue))
            }
        }
    }

    deinit { unit.withAUAudioUnit { $0.deallocateRenderResources() } }

    func apply(_ audio: inout [SoundFrame], channels: Int) throws {
        guard !audio.isEmpty, let data = buffer.floatChannelData, audio.count <= 2048 else {
            throw Issue(message:"Unsupported audio block for \(spec.name).")
        }
        buffer.frameLength = UInt32(audio.count)
        for i in audio.indices { for c in 0..<channels { data[c][i] = audio[i][c] } }
        var flags = AudioUnitRenderActionFlags()
        var stamp = AudioTimeStamp()
        stamp.mFlags = .sampleTimeValid
        stamp.mSampleTime = frame
        let status = unit.withAudioUnit { AudioUnitProcess($0,&flags,&stamp,buffer.frameLength,buffer.mutableAudioBufferList) }
        guard status == noErr, unit.withAUAudioUnit({ $0.latency }) == 0 else {
            throw Issue(message:"\(spec.name) could not process this audio block (\(status)).")
        }
        frame += Double(audio.count)
        for i in audio.indices {
            for c in 0..<channels {
                let dry = audio[i][c]
                audio[i][c] = dry + (data[c][i]-dry)*Float(spec.blend)
            }
        }
    }
}
