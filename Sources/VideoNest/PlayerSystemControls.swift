// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVKit
import Combine
import SwiftUI

struct PlayerSystemControls: View {
    let playerView: AVPlayerView
    var onPresentationChanged: (Bool) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 8) {
            if let player = playerView.player, player.allowsExternalPlayback {
                RoutePicker(player: player, onPresentationChanged: onPresentationChanged)
                    .frame(width: 28, height: 28)
                    .help("AirPlay")
            }
            if let view = playerView as? ZoomablePlayerView {
                PictureButton(picture: view.pictureInPicture)
            }
        }
        .onAppear {
            if let view = playerView as? ZoomablePlayerView {
                view.pictureInPicture.observe(view)
            }
        }
    }
}

private struct RoutePicker: NSViewRepresentable {
    let player: AVPlayer
    let onPresentationChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = false
        picker.setRoutePickerButtonColor(.white.withAlphaComponent(0.82), for: .normal)
        picker.setRoutePickerButtonColor(.white, for: .normalHighlighted)
        picker.delegate = context.coordinator
        return picker
    }

    func updateNSView(_ picker: AVRoutePickerView, context: Context) {
        context.coordinator.onPresentationChanged = onPresentationChanged
        if picker.player !== player { picker.player = player }
    }

    static func dismantleNSView(_ picker: AVRoutePickerView, coordinator: Coordinator) {
        picker.delegate = nil
        picker.player = nil
        coordinator.routePickerViewDidEndPresentingRoutes(picker)
    }

    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        var onPresentationChanged: (Bool) -> Void = { _ in }
        private var presenting = false

        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            presenting = true
            onPresentationChanged(true)
        }

        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            guard presenting else { return }
            presenting = false
            onPresentationChanged(false)
        }
    }
}

private struct PictureButton: View {
    @ObservedObject var picture: PlayerPictureInPicture

    var body: some View {
        if picture.possible || picture.active {
            let title = picture.active ? "Exit Picture in Picture" : "Enter Picture in Picture"
            Button(action: picture.toggle) {
                Image(systemName: picture.active ? "pip.exit" : "pip.enter")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .help(title)
        }
    }
}

@MainActor
final class PlayerPictureInPicture: ObservableObject {
    @Published private(set) var possible = false
    @Published private(set) var active = false

    private var controller: AVPictureInPictureController?
    private var observations = Set<AnyCancellable>()
    private var readiness: NSKeyValueObservation?

    // Install once, independently of the timeline's redraw interval.
    func observe(_ view: ZoomablePlayerView) {
        guard readiness == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        readiness = view.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] view, _ in
            Task { @MainActor [weak self, weak view] in
                guard let view else { return }
                self?.connect(to: view)
            }
        }
    }

    private func connect(to view: ZoomablePlayerView) {
        guard view.isReadyForDisplay, let layer = view.currentVideoLayer, let player = view.player,
              controller?.playerLayer !== layer,
              let next = AVPictureInPictureController(playerLayer: layer) else { return }
        observations.removeAll()
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
        controller = next
        next.publisher(for: \.isPictureInPicturePossible)
            .combineLatest(next.publisher(for: \.isPictureInPictureActive))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] possible, active in
                self?.possible = possible
                self?.active = active
            }.store(in: &observations)
        player.publisher(for: \.currentItem, options: [.new])
            .receive(on: DispatchQueue.main)
            .sink { [weak next, weak player] _ in
                if player?.currentItem == nil, next?.isPictureInPictureActive == true {
                    next?.stopPictureInPicture()
                }
            }.store(in: &observations)
    }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        }
    }
}
