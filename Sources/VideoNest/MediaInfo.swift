// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

struct MediaInfo: Decodable, Sendable {
    struct Container: Decodable, Sendable {
        let format_long_name: String?
        let duration: String?
        let size: String?
    }

    struct Track: Decodable, Identifiable, Sendable {
        struct Disposition: Decodable, Sendable {
            let `default`: Int?
            let attached_pic: Int?
        }

        struct SideData: Decodable, Sendable { let rotation: Int? }
        let side_data_list: [SideData]?
        var swapsAxes: Bool {
            let rotation = side_data_list?.compactMap { $0.rotation }.first ?? 0
            return abs(rotation % 180) == 90
        }
        let index: Int
        let codec_type: String?
        let codec_name: String?
        let codec_long_name: String?
        let profile: String?
        let pix_fmt: String?
        let bits_per_raw_sample: String?
        let color_transfer: String?
        let color_primaries: String?
        let color_space: String?
        let width: Int?
        let height: Int?
        let avg_frame_rate: String?
        let r_frame_rate: String?
        let channels: Int?
        let channel_layout: String?
        let sample_rate: String?
        let tags: [String: String]?
        let disposition: Disposition?
        var id: Int { index }

        var language: String? {
            guard let code = tag("language"), code.lowercased() != "und" else { return nil }
            return code
        }

        var title: String? { tag("title") ?? tag("handler_name") }

        private func tag(_ key: String) -> String? {
            let value = tags?.first { $0.key.lowercased() == key }?.value.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }

        var frameRate: Double? {
            for value in [avg_frame_rate, r_frame_rate].compactMap({ $0 }) {
                let parts = value.split(separator: "/").compactMap { Double($0) }
                if parts.count == 2, parts[0] > 0, parts[1] > 0 {
                    let rate = parts[0] / parts[1]
                    if rate.isFinite { return rate }
                }
            }
            return nil
        }

        func label(number: Int) -> String {
            let languageName = language.map { Locale(identifier: "en").localizedString(forIdentifier: $0) ?? $0 }
            return [title, languageName].compactMap { $0 }.joined(separator: " · ").nonEmpty
                ?? "Track \(number)"
        }
    }

    let streams: [Track]
    let format: Container?
    var videoTracks: [Track] { streams.filter { $0.codec_type == "video" && $0.disposition?.attached_pic != 1 } }
    var audioTracks: [Track] { streams.filter { $0.codec_type == "audio" } }
    var subtitleTracks: [Track] { streams.filter { $0.codec_type == "subtitle" } }
    var duration: Double? {
        guard let value = format?.duration.flatMap(Double.init), value.isFinite, value > 0 else { return nil }
        return value
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
