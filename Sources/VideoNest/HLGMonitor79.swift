// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import CoreImage

/// Inspect the actual half-float HLG Program frame before display mapping.
/// All pixels participate. Only the graph is binned. No estimate of display nits.
struct HLGSignal79: Sendable {
    let tick: Int64
    var low = Int.max, high = Int.min, clipped = 0, rgbOutside = 0, count = 0
    var peaks = [Int](repeating: 0, count: 3)
    var waveform = [UInt32](repeating: 0, count: 320 * 256)
    @concurrent static func read(_ frame: CGImage, at tick: Int64) async throws -> Self {
        guard frame.colorSpace?.name == CGColorSpace.itur_2100_HLG,
              frame.bitsPerComponent == 16, frame.bitsPerPixel == 64,
              frame.bitmapInfo.contains(.floatComponents),
              frame.alphaInfo == .premultipliedLast || frame.alphaInfo == .last,
              frame.bytesPerRow >= frame.width * 8, frame.width <= 8192, frame.height <= 8192,
              let data = frame.dataProvider?.data, CFDataGetLength(data) >= frame.bytesPerRow * frame.height,
              let ptr = CFDataGetBytePtr(data)
        else { throw NLEPicture.Failure.format }
        var result = Self(tick:tick)
        let big = frame.bitmapInfo.contains(.byteOrder16Big)
        for y in 0..<frame.height {
            try Task.checkCancellation()
            let row = UnsafeRawPointer(ptr.advanced(by: y * frame.bytesPerRow))
            for x in 0..<frame.width {
                func component(_ c: Int) -> Float {
                    let v = row.loadUnaligned(fromByteOffset: 8*x+c*2, as: UInt16.self)
                    return Float(Float16(bitPattern: big ? UInt16(bigEndian:v) : UInt16(littleEndian:v)))
                }
                let r = component(0), g = component(1), b = component(2)
                guard r.isFinite && g.isFinite && b.isFinite else { throw NLEPicture.Failure.output }
                let yCode = Int((64 + 876 * (0.2627*r + 0.678*g + 0.0593*b)).rounded())
                result.low = min(result.low,yCode)
                result.high = max(result.high,yCode)
                if yCode < 64 || yCode > 940 { result.clipped += 1 }
                if min(r,g,b) < -0.00057 || max(r,g,b) > 1.00057 { result.rgbOutside += 1 }
                result.peaks[0] = max(result.peaks[0], Int((64+876*r).rounded()))
                result.peaks[1] = max(result.peaks[1], Int((64+876*g).rounded()))
                result.peaks[2] = max(result.peaks[2], Int((64+876*b).rounded()))
                result.waveform[320*max(0,min(255,yCode/4))+320*x/frame.width] += 1
            }
        }
        result.count = frame.width*frame.height
        return result
    }
}

private struct ReferenceImage79: NSViewRepresentable {
    let image: CGImage?
    func makeNSView(context: Context) -> NSImageView {
        let v = NSImageView()
        v.imageScaling = .scaleProportionallyUpOrDown
        v.preferredImageDynamicRange = .high
        v.setContentCompressionResistancePriority(.defaultLow, for:.horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for:.vertical)
        return v
    }
    func updateNSView(_ v: NSImageView, context: Context) {
        v.image = image.map { NSImage(cgImage:$0,size:.zero) }
    }
}

@MainActor private final class SignalOutput79: ObservableObject {
    var window: NSPanel?
    func show(_ index: Int, transport: NLEPlayback) {
        close()
        guard NSScreen.screens.count > 1, NSScreen.screens.indices.contains(index),
              NSScreen.screens[index] != NSApp.keyWindow?.screen else { return }
        let screen = NSScreen.screens[index]
        let panel = NSPanel(contentRect:screen.visibleFrame, styleMask:[.nonactivatingPanel,.borderless],
                            backing:.buffered,defer:false)
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .black
        panel.contentView = NSHostingView(rootView: Live(player:transport))
        panel.setFrame(screen.visibleFrame,display:true)
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        window = panel
    }
    func close() { window?.orderOut(nil); window?.contentView = nil; window = nil }
    private struct Live: View {
        @ObservedObject var player: NLEPlayback
        var body: some View { ReferenceImage79(image:player.frame) }
    }
}

struct HLGMonitor79: View {
    @ObservedObject var model: SequenceEditor
    @StateObject private var player = NLEPlayback()
    @StateObject private var output = SignalOutput79()
    @State private var readout: HLGSignal79?
    @State private var issue: String?
    @State private var screens = NSScreen.screens
    @State private var display = -1
    @State private var local: NSScreen?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label("HLG Monitor",systemImage:"waveform.path.ecg").font(.title2.bold())
                Spacer()
                Picker("Clean feed",selection:$display) {
                    Text("Off").tag(-1)
                    ForEach(screens.indices.filter { screens[$0] != local },id:\.self) { i in
                        Text(screens[i].localizedName).tag(i)
                    }
                }.frame(width:270).disabled(screens.count < 2)
                    .help("Connect a second display for a clean feed.")
                Button("Done") { dismiss() }.amberPrimary()
            }
            HStack {
                ReferenceImage79(image:player.frame).frame(maxWidth:.infinity,maxHeight:.infinity).background(.black)
                VStack(alignment:.leading,spacing:9) {
                    Text("Rec.2100 HLG · BT.2020").font(.headline)
                    Text("Program before display mapping · 10-bit scale")
                    if let s = readout, s.tick == player.frameTick, !player.playing {
                        SwiftUI.Canvas { context,size in
                            let w = size.width/320, h = size.height/256
                            var trace = Path()
                            for (i,c) in s.waveform.enumerated() where c > 0 {
                                trace.addRect(.init(x:CGFloat(i%320)*w,y:CGFloat(255-i/320)*h,width:max(w,1),height:max(h,1)))
                            }
                            context.fill(trace,with:.color(.white.opacity(0.85)))
                            for code in [64,940] {
                                context.fill(Path(CGRect(x:0,y:size.height*(1-CGFloat(code)/1023),width:size.width,height:1)),with:.color(.orange))
                            }
                        }.frame(height:180).background(.black)
                        Text("Y′  \(s.low) – \(s.high)    ·    nominal 64 – 940")
                        Text("Peak R / G / B   \(s.peaks[0]) / \(s.peaks[1]) / \(s.peaks[2])")
                        Text("Outside nominal range\nY′  \(s.clipped)    RGB  \(s.rgbOutside)    of \(s.count) pixels")
                            .foregroundStyle(s.clipped+s.rgbOutside > 0 ? Color.orange : .secondary)
                    } else {
                        Text(player.playing ? "Pause to measure the displayed frame." : (issue ?? "Reading signal…"))
                    }
                    Divider()
                    Text("Available display headroom").font(.headline)
                    ForEach(screens.indices,id:\.self) { i in
                        let screen = screens[i]
                        Text(screen.localizedName + String(format:" · %.2f×",screen.maximumExtendedDynamicRangeColorComponentValue))
                    }
                    Text("macOS adapts highlights to each display. At 1× the picture is SDR. Check calibration separately.").foregroundStyle(.secondary)
                }.font(.caption).monospacedDigit().frame(width:300)
            }
            if let error = player.error { Text(error).foregroundStyle(.orange) }
            HStack {
                let step = model.sequence.settings.frameDuration ?? 1
                let end = max(0,(model.sequence.duration-1)/step)
                Button("Previous",systemImage:"backward.frame") { player.seek(max(0,player.position-step)) }.labelStyle(.iconOnly)
                Button(player.playing ? "Pause" : "Play") { if player.playing { player.pause() } else { player.play() } }
                Button("Next",systemImage:"forward.frame") { player.seek(min(end*step,player.position+step)) }.labelStyle(.iconOnly)
                Slider(value:Binding(get:{ Double(min(end,player.position/step)) },set:{player.seek(Int64($0)*step)}),in:0...Double(max(1,end)),step:1).disabled(end==0)
                Text(SequenceText.timestamp(player.frameTick ?? player.position)).monospacedDigit()
                Button("Go to Frame") { model.player.seek(player.frameTick ?? player.position); dismiss() }
            }
        }.padding(18).frame(width:900,height:550)
        .onAppear {
            let step = model.sequence.settings.frameDuration ?? 1
            local = NSApp.keyWindow?.screen ?? NSScreen.main
            player.referenceHLG = true
            player.load(model.project,sequenceID:model.sequence.id,at:model.player.position/step*step)
        }
        .onChange(of:display) { _, value in output.show(value,transport:player) }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didChangeScreenParametersNotification)) { _ in
            output.close(); display = -1; screens = NSScreen.screens; local = NSApp.keyWindow?.screen ?? NSScreen.main
        }
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.didChangeScreenNotification)) { event in
            guard let window = event.object as? NSWindow, window.isKeyWindow, local != window.screen else { return }
            output.close(); display = -1; local = window.screen
        }
        .onDisappear { output.close(); player.shutdown() }
        .task(id:player.playing ? nil : player.frameTick) {
            readout = nil; issue = nil
            guard !player.playing, let frame = player.frame, let tick = player.frameTick else { return }
            do {
                let sample = try await HLGSignal79.read(frame,at:tick)
                try Task.checkCancellation()
                readout = sample
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}
