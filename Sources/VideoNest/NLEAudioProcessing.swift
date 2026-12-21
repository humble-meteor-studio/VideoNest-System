// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Accelerate

typealias SoundFrame = SIMD8<Float>

struct SoundFilter {
    let b0, b1, b2, a1, a2: Float
    var z1 = SoundFrame.zero, z2 = SoundFrame.zero

    init(_ band: SoundBand, rate: Int) {
        let w = 2 * Double.pi * band.hz / Double(rate)
        let alpha = sin(w) / (2 * band.q), c = cos(w), a = pow(10, band.db / 40)
        let norm = 1 + (band.shape == .bell ? alpha / a : alpha)
        a1 = Float(-2*c / norm)
        a2 = Float(2 / norm - 1)
        switch band.shape {
        case .bell: b0 = Float((1+alpha*a)/norm); b1 = a1; b2 = Float((1-alpha*a)/norm)
        case .notch: b0 = Float(1/norm); b1 = a1; b2 = b0
        case .high: b0 = Float((1+c)/(2*norm)); b1 = -2*b0; b2 = b0
        case .low: b0 = Float((1-c)/(2*norm)); b1 = 2*b0; b2 = b0
        }
    }

    mutating func process(_ frame: SoundFrame) -> SoundFrame {
        let y = frame * b0 + z1
        z1 = frame * b1 - y * a1 + z2
        z2 = frame * b2 - y * a2
        return y
    }

    func db(at hz: Double, rate: Int) -> Double {
        let w = 2 * Double.pi * hz / Double(rate)
        func power(_ a: Float,_ b: Float,_ c: Float) -> Double {
            let re = Double(a) + Double(b)*cos(w) + Double(c)*cos(2*w)
            let im = Double(b)*sin(w) + Double(c)*sin(2*w)
            return re*re + im*im
        }
        return 10 * log10(max(1e-30, power(b0,b1,b2)) / max(1e-30, power(1,a1,a2)))
    }
}

final class SoundRack {
    private var filters: [SoundFilter]
    private var effects: [Effect]
    private var floor = SoundFrame(repeating: 0.0001)
    private var power = SoundFrame.zero, slow = SoundFrame.zero, high = SoundFrame.zero
    private var amount = SoundFrame.zero
    private let fastK, slowK, highK, deEss, room: Float
    private let clean: Bool

    init(_ value: StudioSound, rate: Int) {
        var bands = value.bands.filter { !$0.bypass && ($0.shape != .bell || $0.db != 0) }
        if value.wind { bands.append(SoundBand(hz: 115, shape: .high)) }
        if value.hum > 0 {
            for i in 1...3 { bands.append(SoundBand(hz: Double(i*value.hum), q: 12, shape: .notch)) }
        }
        if value.voice > 0 {
            bands.append(SoundBand(hz: 95, shape: .high))
            bands.append(SoundBand(hz: 2700, db: value.voice*4))
            bands.append(SoundBand(hz: 320, db: value.voice * -3))
        }
        filters = bands.map { SoundFilter($0, rate: rate) }
        effects = value.fx.filter { !$0.bypass && $0.wet > 0 }.map { Effect($0,rate: rate) }
        fastK = Float(1-exp(-1/(0.008*Double(rate))))
        slowK = Float(1-exp(-1/(0.18*Double(rate))))
        highK = Float(1-exp(-2 * Double.pi * 4800 / Double(rate)))
        amount = .init(repeating: Float(max(value.denoise, value.voice*0.55)))
        if value.mapping != .automatic {
            for (i,r) in value.routes.prefix(8).enumerated() { amount[i] = max(amount[i],Float(r.denoise)) }
        }
        deEss = Float(value.deEss)
        room = Float(value.room)
        clean = amount.max() > 0 || room > 0 || deEss > 0
    }

    /// Seeking into a long clip or a group must not restart the modulation
    /// oscillator when only part of its history is rendered.
    func alignModulation(at elapsed: Int64) {
        guard elapsed > 0 else { return }
        for effect in effects {
            let cycles = Double(elapsed) * effect.speed
            effect.angle = cycles - cycles.rounded(.down)
        }
    }

    func process(_ signal: SoundFrame) -> SoundFrame {
        var y = signal
        for i in filters.indices { y = filters[i].process(y) }
        if clean {
            power += (y*y-power)*fastK
            slow += (power-slow)*slowK
            // Slowly track steady background. Follow falling energy more quickly.
            let k = SoundFrame(repeating: slowK * 0.18).replacing(with: slowK, where: power .< floor)
            floor += (power-floor)*k
            let ratio = floor / (floor+power+0.000000001)
            y *= 1 - amount * ratio * 0.95
            y *= 1 - room * (slow/(slow+power+0.000000001)) * 0.65
            high += (y-high)*highK
            let edge = y-high
            y -= edge * deEss * (edge*edge / (edge*edge + power + 0.000000001))
        }
        for fx in effects { y = fx.run(y) }
        return y
    }

    private final class Effect {
        let spec: SoundFX
        let wet, amount, feedback: Float
        let delay: Int
        let speed: Double
        var position = 0
        var angle = 0.0
        var line = [SoundFrame]()
        var filter: SoundFilter
        var state = SoundFrame.zero
        init(_ value: SoundFX, rate: Int) {
            spec = value
            wet = Float(value.wet); amount = Float(value.amount)
            let seconds = SoundFX.delaySeconds(kind: value.kind, amount: value.amount)
            feedback = SoundFX.feedback(kind: value.kind, amount: value.amount)
            delay = Int(seconds * Double(rate))
            speed = value.kind == .pitch ? (1 - pow(2, (value.amount - 0.5) * 2)) / Double(delay)
                : (0.25 + value.amount * 1.4) / Double(rate)
            if delay > 0 { line = .init(repeating: .zero, count: delay+2) }
            let hz: Double = switch value.kind {
            case .telephone: 1750
            case .radio: 930
            case .vintage: 4200
            case .underwater: 240 + 520 * value.amount
            default: 70 * pow(200,value.amount)
            }
            let shape: SoundBand.Shape = switch value.kind {
            case .telephone,.radio: .bell
            case .high: .high
            default: .low
            }
            filter = SoundFilter(SoundBand(hz: hz, db: 14, q: 1.2, shape: shape), rate: rate)
        }
        func tap(_ d: Double) -> SoundFrame {
            let n = Int(d)
            let i = (position+line.count-n)%line.count
            let j = (i+line.count-1)%line.count
            return line[i]+(line[j]-line[i])*Float(d-Double(n))
        }
        func run(_ x: SoundFrame) -> SoundFrame {
            var y = x
            switch spec.kind {
            case .distortion: y *= 1+amount*18; y /= 1+y.replacing(with: -y, where: y .< 0)
            case .width:
                let mid = (x[0]+x[1])/2, side = (x[0]-x[1])*amount
                y[0] = mid+side; y[1] = mid-side
            case .radio, .telephone, .vintage:
                y = filter.process(x) * (1+amount*4)
                y /= 1+y.replacing(with: -y, where: y .< 0)
            case .low,.high,.underwater: y = filter.process(x)
            case .phaser:
                let k = Float(0.52 + 0.4*sin(angle*2 * .pi))
                y = state - x*k
                state = x + y*k
            case .delay,.echo,.reverb,.flanger,.chorus,.pitch:
                let d = Double(delay)
                switch spec.kind {
                case .pitch:
                    let offset = (angle+0.5).truncatingRemainder(dividingBy: 1)
                    let a = Float(0.5-0.5*cos(angle*2 * .pi))
                    y = tap(1+angle*d)*a + tap(1+offset*d)*(1-a)
                case .reverb:
                    y = tap(d)*0.4 + tap(d*0.73)*0.3 + tap(d*0.48)*0.3
                case .flanger,.chorus: y = tap(d*(0.6+0.36*sin(angle*2 * .pi)))
                default: y = tap(d)
                }
                line[position] = x + y*feedback
                position = (position+1)%line.count
            }
            angle += speed
            if angle >= 1 { angle -= 1 }
            if angle < 0 { angle += 1 }
            return x+(y-x)*wet
        }
    }
}

/// Four phases, 12-tap windowed sinc. This is an intersample estimate,
/// not a certification of a delivery standard.
struct AudioPeakMeter {
    private static let coefficients: [[Double]] = (1...3).map { phase in
        let taps = (0..<12).map { i in
            let x = Double(i)-5-Double(phase)/4
            let t = Double.pi * x
            return sin(t)/t * (0.5+0.5*cos(t/6))
        }
        let total = taps.reduce(0,+)
        return taps.map { $0/total }
    }
    static let kernelBound = coefficients.map { $0.map(abs).reduce(0,+) }.max() ?? 1
    private var line = [SIMD8<Double>](repeating: .zero, count: 12)
    private var cursor = 0
    private(set) var maximum = 0.0
    var db: Double? { maximum > 0 ? 20*log10(maximum) : nil }
    mutating func add(_ x: SIMD8<Double>) {
        line[cursor] = x
        cursor = (cursor+1)%12
        maximum = max(maximum,x.max(),-x.min())
        for kernel in Self.coefficients {
            var result = SIMD8<Double>.zero
            for i in 0..<12 { result += line[(cursor+i)%12]*kernel[i] }
            maximum = max(maximum,result.max(),-result.min())
        }
    }
}

/// Deliberately bounded, opt-in measurement at the source In point.
/// Directly maps each input to one output so neither pan nor downmix masks a mic.
enum MicPreview {
    static func analyze(_ clip: NLEClip, source: NLESource, count: Int) async throws -> [[Float]] {
        try await measure(clip,source:source,count:count,spectrum:false).peaks
    }

    struct Measurement: Sendable {
        let peaks: [[Float]]
        let spectrum: Spectrum?
    }

    @concurrent static func measure(_ clip: NLEClip, source: NLESource, count: Int, spectrum: Bool) async throws -> Measurement {
        guard (1...8).contains(count), source.id == clip.sourceID, clip.sourceIn >= 0,
              clip.sourceOut <= source.duration, clip.sourceOut > clip.sourceIn else { throw NLEAudioMixer.Failure.format }
        let length = min(5*NLETime.scale, clip.sourceOut-clip.sourceIn)
        var sample = NLEClip(sourceID:source.id,start:0,sourceIn:clip.sourceIn,sourceOut:clip.sourceIn+length)
        sample.audioIndex = clip.audioIndex
        let routes = (0..<count).map { MicRoute(name:"Input \($0+1)",destination:$0) }
        sample.audio = .init(studio:StudioSound(mapping:.manual, routes:routes))
        var s = NLESequence(name:"Input",tracks:[NLETrack(name:"Input",kind:.audio,clips:[sample])])
        s.settings.channels = count
        s.settings.sampleRate = 48_000
        let analyzer = spectrum ? try FrequencyAnalyzer(channels:count) : nil
        let mixer = try NLEAudioMixer(project:NLEProject(sources:[source],sequences:[s]),sequence:s)
        var peaks = [[Float]](repeating:[], count:count)
        while let block = try await mixer.nextSamples() {
            try Task.checkCancellation()
            analyzer?.add(block)
            for c in 0..<count {
                var value: Float = 0
                for n in stride(from:c,to:block.count,by:count) { value = max(value,abs(block[n])) }
                peaks[c].append(value)
            }
        }
        return Measurement(peaks:peaks,spectrum:analyzer?.finish())
    }
}

extension MicPreview {
    struct Spectrum: Sendable {
        /// Peak magnitude per FFT bin across channels and time. Do not mix
        /// channels before the transform, since opposite phases could cancel.
        let db: [Float]
        let step: Double
        var audibleBins: ClosedRange<Int> {
            Int(ceil(20/step))...Int(floor(20000/step))
        }
        var strongest: Int? {
            guard let i = audibleBins.max(by: { db[$0] < db[$1] }), db[i] > -100 else { return nil }
            return i
        }
    }

    /// One plan for all channels, a 4096-frame Hann window and 50% overlap.
    /// Memory is bounded independently of source length.
    private final class FrequencyAnalyzer {
        static let size = 4096
        let plan: FFTSetup
        let channels: Int
        let window: [Float]
        let normalization: Float
        var pending: [Float] = []
        var real = [Float](repeating:0,count:size)
        var imag = [Float](repeating:0,count:size)
        var powers = [Float](repeating:0,count:size/2)
        var temporary = [Float](repeating:0,count:size/2)
        var windows = 0
        init(channels: Int) throws {
            guard let setup = vDSP_create_fftsetup(12,FFTRadix(kFFTRadix2)) else { throw NLEAudioMixer.Failure.buffer }
            plan = setup
            self.channels = channels
            var hann = [Float](repeating:0,count:Self.size)
            vDSP_hann_window(&hann,vDSP_Length(Self.size),Int32(vDSP_HANN_DENORM))
            window = hann
            normalization = 2/hann.reduce(0,+)
        }
        deinit { vDSP_destroy_fftsetup(plan) }

        func add(_ pcm: [Float]) {
            pending.append(contentsOf:pcm)
            let frames = channels*Self.size
            while pending.count >= frames {
                transform()
                pending.removeFirst(frames/2)
            }
        }

        func finish() -> Spectrum? {
            let frameCount = channels*Self.size
            // Centre short sources in the analysis window and mark readings
            // as estimates. The last partial hop is zero padded.
            if windows == 0 && !pending.isEmpty {
                let lead = (Self.size-pending.count/channels)/2*channels
                pending.insert(contentsOf:repeatElement(0,count:lead),at:0)
            }
            if pending.count > frameCount/2 || (!pending.isEmpty && windows == 0) {
                pending.append(contentsOf:repeatElement(0,count:frameCount-pending.count))
                transform()
            }
            guard windows > 0 else { return nil }
            return Spectrum(db:powers.map { 10*log10(max(1e-12,$0*normalization*normalization)) },
                            step:48000/Double(Self.size))
        }

        private func transform() {
            let n = vDSP_Length(Self.size)
            for c in 0..<channels {
                pending.withUnsafeBufferPointer {
                    vDSP_vmul($0.baseAddress! + c,channels,window,1,&real,1,n)
                }
                vDSP_vclr(&imag,1,n)
                real.withUnsafeMutableBufferPointer { r in
                    imag.withUnsafeMutableBufferPointer { i in
                        var z = DSPSplitComplex(realp:r.baseAddress!,imagp:i.baseAddress!)
                        vDSP_fft_zip(plan,&z,1,12,FFTDirection(FFT_FORWARD))
                        vDSP_zvmags(&z,1,&temporary,1,n/2)
                    }
                }
                for k in powers.indices { powers[k] = max(powers[k],temporary[k]) }
            }
            windows += 1
        }
    }
}
