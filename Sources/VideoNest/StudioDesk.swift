// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

enum StudioDesk: String, CaseIterable {
    case media = "Media", cut = "Cut", edit = "Edit", effects = "Effects"
    case color = "Color", audio = "Audio", deliver = "Deliver"
    var icon: String {
        switch self {
        case .media: "rectangle.stack"
        case .cut: "scissors"
        case .edit: "timeline.selection"
        case .effects: "wand.and.stars"
        case .color: "circle.lefthalf.filled"
        case .audio: "waveform"
        case .deliver: "square.and.arrow.up"
        }
    }
}

extension SequenceEditor {
    var initialWorkspace: StudioDesk? {
        (workspaceChoice ?? project.openingWorkspace).flatMap(StudioDesk.init(rawValue:))
    }

    var initialDelivery: NLEExportOptions.Mode? {
        guard let raw = deliveryChoice ?? project.preferredDelivery,
              let value = NLEExportOptions.Mode(rawValue: raw),
              value.rendered || (deliveryChoice != nil && value == .audio) else { return nil }
        return value
    }
}

struct StudioStrip: View {
    @State private var hovered: StudioDesk?
    let desk: StudioDesk
    let choose: (StudioDesk) -> Void
    let assemble: () -> Void
    var body: some View {
        GeometryReader { area in
            let wide = area.size.width >= 960
            HStack(spacing: 1) {
                ForEach(StudioDesk.allCases, id: \.self) { item in
                    Button { choose(item) } label: {
                        HStack(spacing: 7) {
                            Image(systemName: item.icon).font(.system(size: 15, weight: .medium))
                            if wide || area.size.width >= 750 { Text(item.rawValue) }
                        }
                        .frame(width: wide ? 108 : 91, height: 39).contentShape(Rectangle())
                        .foregroundStyle(item == desk ? EditSurfaceStyle.accent : EditSurfaceStyle.inactiveTab)
                        .background(item == desk ? EditSurfaceStyle.accent.opacity(EditSurfaceStyle.activeTabFill) : Color.primary.opacity(hovered == item ? 0.07 : 0))
                        .overlay(alignment: .bottom) {
                            if item == desk { Rectangle().fill(EditSurfaceStyle.accent).frame(height: 3) }
                        }
                    }
                    .buttonStyle(.plain).help(item.rawValue)
                    .onHover { inside in
                        if inside { hovered = item } else if hovered == item { hovered = nil }
                    }
                    .accessibilityLabel(item.rawValue)
                    .accessibilityAddTraits(item == desk ? .isSelected : [])
                }
            }.frame(maxWidth: .infinity)
                .overlay(alignment: .trailing) {
                    Button(action: assemble) {
                        Image(systemName: "square.on.square").frame(width: 30, height: 30)
                    }.buttonStyle(.plain).padding(.trailing, 10)
                    .help("Compound clips, nested sequences and multicam")
                    .accessibilityLabel("Compound clips and multicam")
                }
        }
        .frame(height: 39).font(EditSurfaceStyle.command).background(EditSurfaceStyle.nav)
    }
}

struct StudioDeliveryPanel: View {
    @ObservedObject var model: SequenceEditor
    @Binding var mode: NLEExportOptions.Mode
    let queue: () -> Void

    private let profiles: [NLEExportOptions.Mode] = [.mp4, .render, .hevc, .proRes, .proResHQ, .audio]

    var body: some View {
        let format = model.sequence.settings
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Deliver").font(EditSurfaceStyle.title)
                Spacer()
                Button("Export Queue…", action: queue)
            }
            Text(model.sequence.name).font(EditSurfaceStyle.command).lineLimit(1).help(model.sequence.name)
            Text("\(ProjectFormat.label(format)) · \(EditSurfaceStyle.time(model.indexed.duration))")
                .font(EditSurfaceStyle.clock).foregroundStyle(EditSurfaceStyle.secondary)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(profiles, id: \.self) { item in card(item, format: format) }
                    if format.bitDepth == 10 && (mode == .render || mode == .mp4) {
                        Text("H.264 reduces the output to 8-bit. Choose HEVC or ProRes for 10-bit SDR.").foregroundStyle(.orange)
                    }
                    Text("Review range, size, rate, quality and file names before queueing.").foregroundStyle(EditSurfaceStyle.secondary)
                }
            }
            if !model.ready {
                Text(model.indexed.duration == 0 ? "Add clips to the timeline." :
                     model.checkingMedia ? "Checking originals…" : "Relink missing media or export a verified range.")
                    .foregroundStyle(.orange)
            }
            Button { model.reviewExport() } label: {
                Label("Review Export…", systemImage: "square.and.arrow.up")
                    .font(EditSurfaceStyle.command)
                    .frame(maxWidth: .infinity, minHeight: 32)
            }.amberPrimary(inset: false)
                .disabled(!model.canReviewExport)
        }.padding(14).font(EditSurfaceStyle.metadata).background(EditSurfaceStyle.panel)
    }

    private func card(_ item: NLEExportOptions.Mode, format: NLESettings) -> some View {
        let selected = item == mode
        let icon = item == .audio ? "waveform" : item.professional ? "film.stack" : item == .mp4 ? "play.rectangle" : "film"
        let depth = item.outputDepth(format)
        let sound = model.sequence.tracks.contains { $0.kind == .audio && !$0.clips.isEmpty }
        let audio = sound ? (item == .mp4 ? "AAC" : "PCM") : "No audio"
        let detail = item == .audio ? (sound ? "\(format.channels) ch · \(format.sampleRate) Hz" : "Add audio first")
                                   : "\(depth)-bit SDR · \(audio)"
        return Button {
            mode = item
            model.deliveryChoice = item.rawValue
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 16)).frame(width: 23)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(EditSurfaceStyle.command)
                    Text(detail).foregroundStyle(EditSurfaceStyle.secondary)
                }
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark.circle.fill") }
            }
            .foregroundStyle(selected ? EditSurfaceStyle.accent : Color.primary)
            .padding(9).background(selected ? EditSurfaceStyle.accent.opacity(0.09) : .white.opacity(0.045),
                                    in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? EditSurfaceStyle.accent.opacity(0.65) : .clear))
        }.buttonStyle(.plain)
            .disabled(item == .audio && !sound)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
