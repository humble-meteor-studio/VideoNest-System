// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import CoreImage

struct PictureRecipes77: View {
    let effects: [PictureEffect]
    let blend: PictureEffect.Blend?
    let limit: Int
    let label: String
    let apply: (PictureRecipe77) -> Void
    @AppStorage("Studio10.pictureRecipes") private var data = Data()
    @State private var name = ""
    @State private var issue: String?

    private func persist(_ list: [PictureRecipe77]) {
        guard let next = try? JSONEncoder().encode(list), PictureRecipe77.decode(next) != nil else {
            issue = "Use up to 128 combinations and 64 characters per name."
            return
        }
        data = next
        issue = nil
        name = ""
    }

    var body: some View {
        VStack(alignment: .leading) {
            if let list = PictureRecipe77.decode(data) {
                HStack {
                    TextField("Combination name", text: $name)
                    Button("Save") {
                        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        if list.contains(where: { $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame }) {
                            issue = "Choose a unique name."
                            return
                        }
                        persist(list + [.init(id: UUID(), name: title, effects: effects, clipBlend: blend)])
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || effects.isEmpty)
                    .help("Save processing order, intensity, blend and enabled states for other projects.")
                }
                if !list.isEmpty {
                    Menu(label) {
                        ForEach(list) { item in
                            Button("\(item.name) · \(item.effects.count)") { apply(item) }
                                .disabled(item.effects.count > limit)
                        }
                        Divider()
                        Menu("Remove Saved Combination") {
                            ForEach(list) { item in
                                Button(item.name, role: .destructive) { persist(list.filter { $0.id != item.id }) }
                            }
                        }
                    }
                }
            } else {
                Text("Saved combinations could not be read. They remain unchanged.").foregroundStyle(.orange)
            }
            if let issue { Text(issue).foregroundStyle(.orange).font(.caption) }
        }
    }
}

/// A cancellable short program sample. One low-rate pass while transport is
/// parked. Only the current thumbnail survives and the source never seeks.
struct PictureMotionSample77: View {
    @ObservedObject var model: SequenceEditor
    @ObservedObject var player: NLEPlayback
    let kind: PictureEffect.Kind
    @State private var current: CGImage?
    @State private var fallback: String?
    private struct Key: Equatable {
        let kind: PictureEffect.Kind
        let tick: Int64
        let sequence: UUID
        let generation: UInt64
        let playing: Bool
    }

    var body: some View {
        let request = Key(kind: kind, tick: player.position, sequence: model.sequence.id,
                          generation: model.generation, playing: player.playing)
        VStack(alignment: .leading) {
            if let current { Image(decorative: current, scale: 1).resizable().scaledToFit().frame(maxHeight: 140) }
            Text(fallback ?? "\(kind.rawValue) · Program sample").font(.caption).foregroundStyle(.secondary)
        }.task(id: request) {
            current = nil
            fallback = nil
            let seq = model.sequence
            guard !request.playing, model.busy == nil, model.ready, seq.duration > request.tick,
                  seq.settings.width * seq.settings.height <= 3840 * 2160,
                  ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else {
                fallback = "Still samples available when paused."
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(200))
                let picture = try NLEPicture(model.project, sequenceID: seq.id)
                let step = max(1, NLETime.scale / 10)
                var tick = request.tick
                for _ in 0..<18 {
                    let start = ContinuousClock.now
                    try Task.checkCancellation()
                    let frame = try await picture.frame(at: tick)
                    let image = await Self.sample(frame, kind: request.kind, tick: tick)
                    try Task.checkCancellation()
                    guard !player.playing, model.busy == nil, model.generation == request.generation,
                          player.position == request.tick, model.sequence.id == request.sequence else { return }
                    current = image
                    let cost = start.duration(to: .now)
                    if cost > .milliseconds(200) { fallback = "Using a still to protect playback."; break }
                    if seq.duration - tick <= step { break }
                    tick += step
                    if cost < .milliseconds(100) { try await Task.sleep(for: .milliseconds(100) - cost) }
                }
            } catch {
                if !Task.isCancelled { fallback = "Motion unavailable. Use the still samples." }
            }
        }
    }

    @concurrent private static func sample(_ frame: CGImage, kind: PictureEffect.Kind, tick: Int64) async -> CGImage? {
        let ratio = min(1, 320 / Double(max(frame.width, frame.height)))
        let small = CIImage(cgImage: frame).transformed(by: .init(scaleX: ratio, y: ratio))
        let image = PictureEffect(kind: kind).applied(to: small, at: tick)
        return context.createCGImage(image, from: small.extent)
    }
    nonisolated private static let context = CIContext(options: [.cacheIntermediates: false])
}
