// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

enum ProjectFormat {
    static let rates = NLESettings.rates
    static let rateChoices = rates.map { n, d in
        (key: "\(n)/\(d)", label: NLESettings(fpsNumerator: n, fpsDenominator: d).frameRateLabel)
    }

    @concurrent static func detect(_ url: URL) async throws -> NLESettings {
        guard url.isFileURL, let track = try await NLEImport.restrictedAsset(url).loadTracks(withMediaType: .video).first,
              try await track.load(.isDecodable) else {
            throw SequenceImport.Issue("Choose a video Studio can read.")
        }
        let (size, transform, fps) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        try Task.checkCancellation()
        let canvas = CGRect(origin: .zero, size: size).applying(transform)
        guard canvas.width.isFinite, canvas.height.isFinite,
              (16...8192).contains(canvas.width), (16...8192).contains(canvas.height),
              let pair = NLESettings.matchedRate(Double(fps)) else {
            throw SequenceImport.Issue("This video needs a different timeline format. Choose From Preset or Custom.")
        }
        return NLESettings(width: 2 * Int((canvas.width / 2).rounded()),
                           height: 2 * Int((canvas.height / 2).rounded()),
                           fpsNumerator: pair.0, fpsDenominator: pair.1)
    }

    static func matches(_ a: NLESettings, _ b: NLESettings) -> Bool {
        a.width == b.width && a.height == b.height &&
        a.frameDuration != nil && a.frameDuration == b.frameDuration
    }

    static func label(_ settings: NLESettings) -> String {
        "\(settings.width) × \(settings.height) · \(settings.frameRateLabel)"
    }

    static func apply(_ video: NLESettings, to settings: inout NLESettings) {
        settings.width = video.width
        settings.height = video.height
        settings.fpsNumerator = video.fpsNumerator
        settings.fpsDenominator = video.fpsDenominator
    }
}
