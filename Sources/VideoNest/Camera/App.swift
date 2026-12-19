// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import AppKit
import SwiftUI

struct VideoSurface: NSViewRepresentable {
  @ObservedObject var player: Player
  func makeNSView(context: Context) -> Canvas { Canvas(player) }
  func updateNSView(_ view: Canvas, context: Context) { view.needsDisplay = true }
}

extension ViewMode {
  var symbol: String {
    switch self {
    case .single: "view.3d"
    case .dual: "rectangle.split.2x1"
    case .panorama: "pano"
    case .planet: "globe"
    }
  }
}
/// Menu items can be embedded in the footer compass or the main View menu.
struct CameraViewMenu: View {
  @ObservedObject var player: Player
  var body: some View {
    Picker("View", selection: Binding(get: { player.mode }, set: player.setMode)) {
      ForEach(ViewMode.allCases, id: \.self) { mode in
        Label(mode.title, systemImage: mode.symbol).tag(mode)
      }
    }.pickerStyle(.inline)
    Button("Reset View", systemImage: "location.north.circle", action: player.reset)
    Divider()
    ViewChoices(player: player)
    Toggle(
      player.loadingMotion ? "Reading Motion…" : "Motion Smoothing (Experimental)",
      isOn: Binding(get: { player.smoothing != nil }, set: { _ in player.toggleMotion() })
    ).disabled(!player.canSmooth)
    Divider()
    if player.tour != nil {
      Button("Stop Samples", systemImage: "stop.fill", action: player.stopSamples)
    } else {
      Menu("Play Samples") {
        Button("Guided Tour") { player.playConfiguredSamples(.guided) }
        Button("Slow Pan") { player.playConfiguredSamples(.pan) }
      }
    }
    Button("Save Frame as PNG…", systemImage: "photo") { player.exportPNG(.capture) }
      .disabled(!player.canExport)
    Button("Copy Frame", systemImage: "doc.on.doc", action: player.copyFrame)
      .disabled(!player.canExport)
    Button("360° Contact Sheet…", systemImage: "square.grid.3x3") { player.exportPNG(.sheet) }
      .disabled(!player.canExport)
  }
}

struct IntegratedCameraView: View {
  @ObservedObject var player: Player
  let controlsVisible: Bool

  @ViewBuilder var viewOverlay: some View {
    if let tour = player.tour {
      Button {
        player.stopSamples()
      } label: {
        Label(
          "\(tour == .guided ? "Guided Tour" : "Slow Pan")  ·  \(player.sampleNumber) / \(player.sampleTotal)",
          systemImage: "stop.fill"
        )
        .font(.callout.weight(.medium)).monospacedDigit().padding(.horizontal, 16).padding(
          .vertical, 8)
      }.buttonStyle(.plain).foregroundStyle(EditSurfaceStyle.overlayAccent).glassEffect().help("Stop samples and inspect this frame")
        .accessibilityLabel("Stop samples")
    } else if controlsVisible && player.mode != .single {
      if player.mode == .dual {
        HStack(spacing: 0) {
          ForEach([0, 180], id: \.self) { offset in
            let heading = (Int(player.direction.yaw.rounded()) + offset + 720) % 360
            Text(heading == 0 ? "Front" : heading == 180 ? "Rear" : "\(heading)°")
              .font(.callout.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 6)
              .glassEffect().frame(maxWidth: .infinity)
          }
        }.allowsHitTesting(false)
      } else {
        Text(player.mode.title + "  ·  Click to inspect").font(.callout.weight(.medium))
          .foregroundStyle(EditSurfaceStyle.overlayAccent)
          .padding(.horizontal, 14).padding(.vertical, 6).glassEffect().allowsHitTesting(false)
      }
    }
  }

  var body: some View {
    ZStack {
      Color.black
      if player.image != nil {
        VideoSurface(player: player)
          .overlay(alignment: .top) {
            VStack(spacing: 8) {
              viewOverlay
              if let feedback = player.bookmarkFeedback {
                Label(feedback, systemImage: "bookmark.fill").foregroundStyle(EditSurfaceStyle.overlayAccent)
                  .font(.callout.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 7)
                  .glassEffect().allowsHitTesting(false)
              }
              if let warning = player.current?.issue {
                Label(warning, systemImage: "exclamationmark.triangle")
                  .font(.callout).multilineTextAlignment(.leading).padding(10)
                  .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
              }
            }.padding(.top, 16)
          }
      } else if player.loading {
        ProgressView().controlSize(.large).accessibilityLabel("Opening recording")
      } else if let message = player.message {
        Label(message, systemImage: "exclamationmark.triangle")
          .multilineTextAlignment(.center).padding(18)
      }
    }
    .alert(item: $player.notice) { notice in
      Alert(title: Text("VideoNest"), message: Text(notice.text), dismissButton: .default(Text("OK")))
    }
  }
}
