// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import SwiftUI

/// A gesture owns the item and its original playback state until lift-off.
/// Accumulate unsnapped seconds, even if the source monitor rounds to frames.
@MainActor final class PreviewScrub {
    private let bounds: ClosedRange<Double>
    private let present: (Double, Bool) -> Void
    private let end: (Bool) -> Void
    private(set) var position: Double
    private var finished = false

    init?(_ current: Double, bounds: ClosedRange<Double>,
          present: @escaping (Double, Bool) -> Void, end: @escaping (Bool) -> Void = { _ in }) {
        guard current.isFinite, bounds.lowerBound.isFinite, bounds.upperBound.isFinite,
              bounds.upperBound > bounds.lowerBound else { return nil }
        self.bounds = bounds
        self.position = min(bounds.upperBound, max(bounds.lowerBound, current))
        self.present = present
        self.end = end
    }

    func move(_ points: CGFloat) {
        guard !finished, points.isFinite, points != 0 else { return }
        position = min(bounds.upperBound, max(bounds.lowerBound, position + points / 20))
        present(position, false)
    }

    func finish(resume: Bool) {
        guard !finished else { return }
        finished = true
        present(position, true)
        end(resume)
    }
}

@MainActor final class PreviewGesture {
    private var session: PreviewScrub?
    private var blocked = false
    private var momentumOwned = false
    private var timeout: Task<Void, Never>?

    func finish(resume: Bool = false) {
        timeout?.cancel()
        timeout = nil
        let old = session
        session = nil
        blocked = true
        old?.finish(resume: resume)
    }

    func update(dx: CGFloat, dy: CGFloat, phase: NSEvent.Phase, momentum: Bool,
                start: () -> PreviewScrub?) -> Bool {
        if momentum {
            finish(resume: true)
            return momentumOwned
        }
        if phase.contains(.began) || phase.contains(.mayBegin) {
            finish()
            blocked = false
            momentumOwned = false
        }
        if phase.contains(.cancelled) || phase.contains(.ended) {
            let handled = session != nil
            finish(resume: !phase.contains(.cancelled))
            return handled
        }
        guard dx.isFinite, dy.isFinite else { return false }
        if session == nil {
            if phase.isEmpty { blocked = false; momentumOwned = false }
            guard !blocked, dx != 0 || dy != 0 else { return false }
            guard abs(dx) > abs(dy), let target = start() else {
                blocked = true
                return false
            }
            session = target
            momentumOwned = true
        }
        session?.move(dx)
        if phase.isEmpty {
            timeout?.cancel()
            timeout = Task { [weak self] in
                do { try await Task.sleep(for:.milliseconds(150)) } catch { return }
                self?.finish(resume:true)
            }
        }
        return true
    }
}

extension View {
    /// A non-interactive marker leaves clicks, trim drags and context menus alone.
    func previewScrub(_ start: @escaping @MainActor () -> PreviewScrub?) -> some View {
        background(ScrubRegion(start:start))
    }
}

private struct ScrubRegion: NSViewRepresentable {
    let start: @MainActor () -> PreviewScrub?
    @Environment(\.isEnabled) private var enabled
    func makeNSView(context: Context) -> ScrubArea { ScrubArea() }
    func updateNSView(_ view: ScrubArea, context: Context) {
        view.start = enabled ? start : nil
    }
    static func dismantleNSView(_ view: ScrubArea, coordinator: ()) {
        view.start = nil
        view.detach()
    }
}

/// One local monitor for all visible preview regions. A scroll that starts in
/// a list cannot turn into a seek when the pointer crosses into a monitor.
@MainActor final class ScrubArea: NSView {
    var start: (@MainActor () -> PreviewScrub?)?
    private static let areas = NSHashTable<ScrubArea>.weakObjects()
    private static let gesture = PreviewGesture()
    private static weak var owner: ScrubArea?
    private static var monitor: Any?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        detach()
        super.viewWillMove(toWindow:newWindow)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        Self.areas.add(self)
        NotificationCenter.default.addObserver(self,selector:#selector(interrupt),
            name:NSWindow.didResignKeyNotification,object:window)
        if Self.monitor == nil {
            Self.monitor = NSEvent.addLocalMonitorForEvents(matching:[.scrollWheel,.keyDown,.leftMouseDown,.rightMouseDown,.magnify]) { event in
                Self.handle(event) ? nil : event
            }
        }
    }
    @objc private func interrupt() {
        if Self.owner === self { Self.gesture.finish(); Self.owner = nil }
    }
    func detach() {
        interrupt()
        NotificationCenter.default.removeObserver(self,name:NSWindow.didResignKeyNotification,object:nil)
        Self.areas.remove(self)
        if Self.areas.allObjects.isEmpty, let token = Self.monitor {
            NSEvent.removeMonitor(token)
            Self.monitor = nil
        }
    }
    static func handle(_ event: NSEvent) -> Bool {
        guard event.type == .scrollWheel, event.hasPreciseScrollingDeltas,
              NSEvent.pressedMouseButtons == 0,
              event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty,
              let window = event.window, window.attachedSheet == nil,
              NSApp.modalWindow == nil || NSApp.modalWindow === window else {
            gesture.finish()
            return false
        }
        if let owner, owner.window !== window || owner.start == nil || owner.isHiddenOrHasHiddenAncestor {
            gesture.finish()
            self.owner = nil
        }
        let dx = event.scrollingDeltaX * (event.isDirectionInvertedFromDevice ? 1 : -1)
        return gesture.update(dx:dx, dy:event.scrollingDeltaY, phase:event.phase,
                              momentum:!event.momentumPhase.isEmpty) {
            for area in areas.allObjects where area.window === window && !area.isHiddenOrHasHiddenAncestor {
                guard area.visibleRect.contains(area.convert(event.locationInWindow,from:nil)),
                      let target = area.start?() else { continue }
                owner = area
                return target
            }
            return nil
        }
    }
}

extension PreviewScrub {
    /// Let decoding catch up between deltas. Only lift-off asks for an exact seek.
    static func movie(_ player: AVPlayer?, span: ClosedRange<Double>? = nil,
                      initial: Double? = nil, resume: Bool? = nil,
                      valid: @escaping () -> Bool = { true },
                      position: @escaping (Double) -> Void = { _ in },
                      ended: ((Bool) -> Void)? = nil) -> PreviewScrub? {
        guard let player, let item = player.currentItem, item.status == .readyToPlay,
              item.duration.seconds.isFinite, item.duration.seconds > 0 else { return nil }
        let range = span ?? 0...item.duration.seconds
        let rate = player.rate
        let running = resume ?? (rate != 0)
        let decoder = PreviewDecoder()
        let current = initial ?? player.currentTime().seconds
        guard let session = PreviewScrub(current, bounds:range, present:{ seconds, final in
            guard player.currentItem === item, valid() else { return }
            position(seconds)
            let shown = min(seconds, max(range.lowerBound, range.upperBound - 0.00001))
            decoder.seek(player, seconds:shown, final:final)
        }, end:{ allow in
            guard player.currentItem === item, valid() else { return }
            let restart = running && allow
            if let ended { ended(restart) }
            else if restart { player.rate = rate == 0 ? 1 : rate }
        }) else { return nil }
        player.pause()
        return session
    }

    static func frames(_ position: Int64, in span: Range<Int64>,
                       move: @escaping (Int64, Bool) -> Void,
                       end: @escaping (Bool) -> Void = { _ in }) -> PreviewScrub? {
        guard !span.isEmpty else { return nil }
        let scale = Double(NLETime.scale)
        let last = span.upperBound - 1
        return PreviewScrub(Double(position)/scale, bounds:Double(span.lowerBound)/scale...Double(last)/scale,
                            present:{ time, final in
            let tick = Int64(clamping:Int128((time * scale).rounded()))
            move(min(last,max(span.lowerBound,tick)),final)
        },end:end)
    }
}

/// Keep at most one decode in flight and one replaceable target. Frequent
/// exact seeks otherwise interrupt the same group of pictures repeatedly.
@MainActor final class PreviewDecoder {
    private var decoding = false
    private var latest: Double?
    private var closed = false
    private var lastRequest: Double?

    func seek(_ player: AVPlayer, seconds: Double, final: Bool) {
        guard !closed, let item = player.currentItem, seconds.isFinite else { return }
        let time = CMTime(seconds:seconds,preferredTimescale:600_000)
        if final {
            closed = true
            latest = nil
            player.seek(to:time,toleranceBefore:.zero,toleranceAfter:.zero)
            return
        }
        if decoding { latest = seconds; return }
        decoding = true
        let delta = seconds - (lastRequest ?? player.currentTime().seconds)
        lastRequest = seconds
        // Allow nearby sync frames on larger backward jumps. Keep precision
        // for small movements and never change the selected edit boundaries.
        let margin = min(delta < 0 ? 0.1 : 1.0/30, abs(delta) / 2)
        let before = CMTime(seconds:margin,preferredTimescale:600_000)
        let after = CMTime(seconds:min(margin, 1.0/30),preferredTimescale:600_000)
        player.seek(to:time,toleranceBefore:before,toleranceAfter:after) { [weak self,weak player,weak item] finished in
            Task { @MainActor in
                guard let self, !self.closed else { return }
                self.decoding = false
                let next = self.latest
                self.latest = nil
                guard finished, let player, let item, player.currentItem === item,
                      let next, next != seconds else { return }
                self.seek(player,seconds:next,final:false)
            }
        }
    }

    func finish(_ player: AVPlayer) {
        if let position = latest ?? lastRequest { seek(player,seconds:position,final:true) }
    }
}

extension ClipEditor {
    func beginScrub() -> PreviewScrub? {
        guard let t = timeline, busy == nil, !focus, sequenceEditor == nil, outputPreview == nil,
              error == nil, !discard, !confirming, t.duration > 0 else { return nil }
        let selection = previewRange && isPlaying
        let bounds = selection ? t.start...t.end : 0...t.duration
        let revision = self.revision
        let target = PreviewScrub.movie(player, span:bounds, initial:t.time, resume:isPlaying, valid:{ [weak self] in
            guard let self else { return false }
            return self.revision == revision && self.busy == nil && self.outputPreview == nil &&
                   self.sequenceEditor == nil && !self.focus && self.timeline != nil
        },position:{ [weak self] seconds in
            guard let self else { return }
            self.scrubFrames.update(self.player, timeline: t, target: seconds,
                                    transform: self.prepared?.previewTransform ?? .identity)
            self.timeline?.time = seconds
        },ended:{ [weak self] resume in
            self?.scrubFrames.finish()
            guard let self, let state = self.timeline, resume, state.time < bounds.upperBound - 0.001 else { return }
            if selection {
                self.previewRange = true
                self.player.currentItem?.forwardPlaybackEndTime = CMTime(seconds:state.end,preferredTimescale:600_000)
            }
            self.player.play()
            self.isPlaying = true
        })
        if target != nil { stop() }
        return target
    }
}
