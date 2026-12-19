// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import SwiftUI

@MainActor @Observable
final class VisualPreview {
    private(set) var source: VisualSource?
    private(set) var image: CGImage?
    private(set) var time: Double = 0
    private(set) var playing = false
    private(set) var unavailable = false
    @ObservationIgnored var visible = [URL: VisualSource]()
    @ObservationIgnored private var task: Task<Void, Never>?

    func stop(_ file: URL? = nil) {
        guard file == nil || source?.url == file else { return }
        task?.cancel()
        task = nil
        source = nil
        time = 0
        image = nil
        playing = false
        unavailable = false
    }

    func toggle(_ clip: VisualSource) {
        if source == clip && playing {
            task?.cancel()
            playing = false
        } else { start(clip, at: source == clip ? time : 0, play: true) }
    }

    func scrub(_ clip: VisualSource, direction: Double) {
        start(clip, at: source == clip ? time : 0, play: false, step: direction)
    }

    func hover(_ clip: VisualSource, fraction: Double) {
        start(clip, at: 0, play: true, fraction: fraction)
    }

    private func start(_ clip: VisualSource, at position: Double, play: Bool,
                       step: Double = 0, fraction: Double? = nil) {
        if clip != source { stop() }
        task?.cancel()
        source = clip
        playing = play
        unavailable = false
        task = Task { [weak self] in
            do {
                if fraction != nil { try await Task.sleep(for: .milliseconds(90)) }
                let reader = await VisualReader.open(clip)
                try Task.checkCancellation()
                guard let reader else { self?.unavailable = true; self?.playing = false; return }
                let start = fraction.map { $0 * reader.duration } ?? position + step * min(5, reader.duration / 24)
                var cursor = min(max(0, start), max(0, reader.duration - 0.04))
                repeat {
                    let frame = await reader.frame(at: cursor)
                    try Task.checkCancellation()
                    guard self?.source == clip else { return }
                    self?.time = cursor
                    self?.image = frame
                    self?.unavailable = frame == nil
                    guard frame != nil, play else { self?.playing = false; return }
                    try await Task.sleep(for: .milliseconds(180))
                    cursor += 0.2
                    if cursor >= reader.duration { cursor = 0 }
                } while !Task.isCancelled
            } catch {}
        }
    }
}

struct VisualCard: View {
    let url: URL
    let identity: String?
    let take: Take?
    let rating: ReviewStatus
    let finding: HealthScan.Finding?
    let selected: Bool
    let preview: VisualPreview
    let select: () -> Void
    let open: () -> Void
    let changed: () -> Void
    @State private var visible = false
    @State private var generation = 0
    @State private var image: NSImage?
    @State private var source: VisualSource?
    @State private var metadata: ArchiveMetadata?

    private var health: VideoHealthStatus {
        if let source, let finding, finding.stamp == source.stamp { return finding.result.status }
        return .unchecked
    }

    private var details: String {
        let dimensions: String
        if let w = metadata?.width, let h = metadata?.height { dimensions = "\(w)×\(h)" }
        else { dimensions = take == nil ? "–×–" : "360° · \(take?.members.count ?? 0) files" }
        guard let size = metadata?.size ?? source?.stamp.size else { return dimensions }
        return dimensions + "  ·  " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    private var picture: some View {
        let active = source != nil && preview.source == source
        let duration = metadata?.duration.map { VisualTimeline.time($0) } ?? "–:––"
        return Color.black.aspectRatio(16/9, contentMode: .fit)
            .overlay {
                if active, let frame = preview.image {
                    Image(decorative: frame, scale: 1).resizable().scaledToFit()
                } else if let image { Image(nsImage: image).resizable().scaledToFit() }
                else { Image(systemName: "film").font(.title2).foregroundStyle(.secondary) }
            }
            .overlay(alignment: .bottomTrailing) {
                Text(active ? (preview.unavailable ? "Open in player" : VisualTimeline.time(preview.time, precise: true)) : duration)
                    .font(.caption.monospacedDigit()).padding(4).background(.black.opacity(0.75), in: .rect(cornerRadius: 4))
                    .padding(5)
            }
            .clipShape(.rect(cornerRadius: 8))
            .overlay {
                GeometryReader { geo in
                    Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            guard let source, take == nil, visible, geo.size.width > 0 else { return }
                            preview.hover(source, fraction: point.x / geo.size.width)
                        case .ended: preview.stop(url)
                        }
                    }
                }
            }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 5) {
            picture
            Text(url.lastPathComponent).font(.callout.weight(.medium)).truncationMode(.middle)
            Text(details).foregroundStyle(.secondary).font(.caption.monospacedDigit())
            HStack(spacing: 8) {
                Label(rating.rawValue, systemImage: rating.symbol).foregroundStyle(rating.tint)
                Label(health.rawValue, systemImage: health.symbol).foregroundStyle(health.tint)
            }.font(.caption).minimumScaleFactor(0.76)
        }
        .lineLimit(1).padding(7)
        .background(selected ? EditSurfaceStyle.overlayAccent.opacity(0.18) : .white.opacity(0.055), in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).stroke(selected ? EditSurfaceStyle.overlayAccent : Color.clear, lineWidth: 2) }
    }

    var body: some View {
        content.contentShape(Rectangle()).help(url.path)
        .onTapGesture(count: 2, perform: open)
        .onTapGesture(perform: select)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { select() }
        .accessibilityAction(named: "Open in Player") { open() }
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        .task(id: visible ? identity.map { $0 + "#\(generation)" } : nil) {
            await load()
        }
        .onDisappear { discard() }
    }

    private func load() async {
        discard()
        guard visible, let identity else { return }
        do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
        guard let clip = VisualSource(url, identity: identity), current(clip) else { changed(); return }
        let info = await ArchiveIndex.shared.metadata(for: url, take: take)
        guard !Task.isCancelled else { return }
        let thumb: NSImage?
        if let take {
            thumb = await ReviewThumbnails.image(take).map { NSImage(cgImage: $0, size: .zero) }
        } else { thumb = await ThumbnailLoader.shared.image(for: url) }
        guard !Task.isCancelled else { return }
        guard current(clip) else { invalidate(); return }
        source = clip
        preview.visible[url] = clip
        metadata = info
        image = thumb
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard current(clip) else { invalidate(); return }
        }
    }

    private func current(_ clip: VisualSource) -> Bool {
        guard clip.current else { return false }
        if let take { return ReviewStore.recordingID(take, for: url) == clip.identity }
        return clip.ordinaryMovie
    }

    private func invalidate() {
        discard()
        changed()
        // An in-place edit can change the sample while retaining the review ID.
        if (try? MediaSelection(url)) != nil { generation += 1 }
    }

    private func discard() {
        if let source, preview.visible[url] == source { preview.visible[url] = nil }
        preview.stop(url)
        source = nil
        image = nil
        metadata = nil
    }
}
