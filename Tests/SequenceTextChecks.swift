// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AVFoundation
import Speech

@main enum SequenceTextChecks {
    struct Failure: Error { let why: String }
    static func check(_ ok: Bool, _ why: String) throws { guard ok else { throw Failure(why: why) } }
    static func reject(_ action: () throws -> Void) throws {
        do { try action() } catch { return }
        throw Failure(why: "accepted invalid input")
    }

    static func main() async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        guard root.lastPathComponent.hasPrefix("vn-text.") else { exit(2) }
        let store = NLEDocumentStore(directory: root)
        let url = root.appendingPathComponent("Text.vnedit")
        if CommandLine.arguments.last == "reopen" {
            let marks = try store.open(url).project.sequences[0].marks
            try check(marks.count == 3 && marks[0].title?.animation == "roll" &&
                      marks[1].text == "Ändrad text\nÅÄÖ" && marks[1].isTitle && !marks[2].isTitle,
                      "edited cues lost on cold start")
            print("PASS reopened in new process without sidecars or in-memory analysis")
            return
        }
        try templates()
        try captions()
        try await mixInput()
        let text = """
        WEBVTT

        NOTE example

        greeting
        00:01.250 --> 00:03.200 align:center
        Hej Åsa!
        <i>Älg &amp; Ö</i>

        00:02.500 --> 00:04.000
        <b>Träff</b>
        """
        let cues = try SequenceText.parse(text, format: .vtt)
        try check(cues.count == 2 && cues[0].text == "Hej Åsa!\nÄlg & Ö" && cues[0].subtitle == true &&
                  !cues[0].isTitle && cues[1].text == "Träff", "cue content")
        let issues = SequenceText.diagnose(cues, duration: 3 * NLETime.scale)
        try check(issues.overlaps.count == 2 && issues.outside.count == 2, "overlap/outside")
        let empty = try SequenceText.parse("1\r\n00:00:00,000 --> 00:00:01,000\r\n", format: .srt)
        try check(SequenceText.diagnose(empty, duration: NLETime.scale).empty.count == 1, "empty")
        try reject { _ = try SequenceText.encode(empty, format: .srt) }
        for bad in ["00:60:00,123", "00:00:03,1", "00:00:00,000", "00:00:nan", "00:00:01.000"] {
            try reject { _ = try SequenceText.parse("1\n00:00:01,000 --> " + bad + "\nText\n", format: .srt) }
        }
        print("PASS Swedish multiline, cue settings, overlap, empty cue, bad timecodes and interval")
        let title = NLEMark(anchor: .sequence, start: 0, end: 4 * NLETime.scale, text: "Tack!\nÅÄÖ", isTitle: true,
                            title: NLETitle(font: "Helvetica", size: 36, x: -55, y: 30, align: "right",
                                            color: "#FFFFFF", background: "#112233", backgroundOpacity: 0.6,
                                            shadow: true, stroke: 2, animation: "roll"))
        var marks = [title] + cues
        marks[1].isTitle = true
        for format in SequenceText.Format.allCases {
            let url = root.appendingPathComponent("Captions." + format.rawValue)
            try SequenceText.export(marks, format: format, to: url)
            let reloaded = try SequenceText.input(url)
            try check(reloaded.map(\.start) == cues.map(\.start) && reloaded.map(\.end) == cues.map(\.end) &&
                      reloaded.map(\.text) == cues.map(\.text), "lost subtitle content")
            let playback = try SubtitleCues(url)
            try check(playback.text(at: 1.249).isEmpty && playback.text(at: 1.25) == cues[0].text &&
                      playback.text(at: 2.5) == cues[0].text + "\n" + cues[1].text &&
                      playback.text(at: 3.2) == cues[1].text && playback.text(at: 4).isEmpty, "Player readback")
            try reject { try SequenceText.export(cues, format: format, to: url) }
            try FileManager.default.removeItem(at: url)
        }
        print("PASS SRT/WebVTT readback in Player with exclusive end, safe publication and no title leakage")
        marks[1].text = "Ändrad text\nÅÄÖ"
        let sequence = NLESequence(name: "Assembly", tracks: [], marks: marks)
        let project = NLEProject(sources: [], sequences: [sequence])
        try store.save(project, to: url)
        try check(try store.open(url).project == project, "title and cue persistence")
        print("PASS project round trip with title style, timing, burn flags and independent subtitle edits")
    }
}

extension SequenceTextChecks {
    static func templates() throws {
        let scale = NLETime.scale
        for settings in [NLESettings(), NLESettings(width: 720, height: 1280), NLESettings(width: 7680, height: 4320)] {
            let templates = SequenceText.Template.allCases
            var layers = [NLEMark]()
            for template in templates {
                guard var layer = template.cue(at: scale, duration: scale * 2, settings: settings) else {
                    throw Failure(why: "missing template")
                }
                try check(layer.start == scale && layer.end == scale * 2 && layer.title?.valid == true &&
                          !layer.text.isEmpty && layer.isTitle == (template != .subtitle) &&
                          layer.subtitle == (template == .subtitle), "invalid template")
                layer.text = "Edited name\nEditor"
                layer.title?.keys = [.init(channel: .position, tick: 0, value: 40)]
                let restyled = SequenceText.Template.right.restyle(layer, settings: settings)
                try check(restyled.id == layer.id && restyled.text == layer.text && restyled.start == layer.start &&
                          restyled.end == layer.end && restyled.title?.align == "right" &&
                          restyled.title?.keys == layer.title?.keys && restyled.isTitle == layer.isTitle &&
                          restyled.subtitle == layer.subtitle, "restyling replaced layer content or animation keys")
                layers.append(layer)
            }
            let sequence = NLESequence(name: "Templates", settings: settings, tracks: [], marks: layers)
            let project = NLEProject(sources: [], sequences: [sequence])
            try project.validate()
            let data = try JSONEncoder().encode(project)
            try check(try JSONDecoder().decode(NLEProject.self, from: data) == project, "template round trip")
        }
        try check(SequenceText.Template.title.cue(at: 0, duration: 0, settings: .init()) == nil, "empty timeline")
        try check(SequenceText.Template.subtitle.cue(at: scale, duration: scale, settings: .init()) == nil, "empty subtitle")
        print("PASS editable template styles, IDs, keyframes, trim, portrait and landscape project round trips")
    }

    static func captions() throws {
        func span(_ start: Int64, _ end: Int64) -> CMTimeRange {
            CMTimeRange(start: CMTime(value: start, timescale: 1000), end: CMTime(value: end, timescale: 1000))
        }
        func word(_ text: String, _ start: Int64, _ end: Int64) -> AttributedString {
            var value = AttributedString(text)
            value.audioTimeRange = span(start, end)
            return value
        }
        var result = word(" Hej", 250, 600)
        result += word(" Åsa", 600, 1100)
        result += AttributedString("!")
        result += word(" Welcome", 2050, 2500)
        result += word(" back.", 2500, 2950)
        let duration = 5 * NLETime.scale
        var draft = SequenceAutoCaptions.Draft(duration: duration, limit: 3)
        try draft.append(result, range: span(250, 2950))
        try draft.append(AttributedString("  \n"), range: span(2950, 3000))
        try draft.append(AttributedString("This phrase should wrap to two lines when it becomes long."),
                         range: span(2900, 5040))
        let cues = draft.cues
        try check(cues.count == 3 && cues[0].text == "Hej Åsa!" && cues[1].text == "Welcome back." &&
                  cues[2].text.contains("\n") && cues[0].start == NLETime.scale / 4 &&
                  cues[1].end == cues[2].start && cues[2].end == duration &&
                  cues.allSatisfy { $0.anchor == .sequence && !$0.isTitle && $0.subtitle == true }, "draft timing or text")
        let issues = SequenceText.diagnose(cues, duration: duration)
        try check(issues.overlaps.isEmpty && issues.invalidTime.isEmpty && issues.outside.isEmpty, "draft overlaps")
        for format in SequenceText.Format.allCases {
            let data = try SequenceText.encode(cues, format: format)
            let reloaded = try SequenceText.parse(String(decoding: data, as: UTF8.self), format: format)
            try check(reloaded.map(\.text) == cues.map(\.text) && reloaded.map(\.start) == cues.map(\.start) &&
                      reloaded.map(\.end) == cues.map(\.end), "caption sidecar timing")
        }
        try reject { try draft.append(AttributedString("Overflow"), range: span(100, 200)) }
        var bad = SequenceAutoCaptions.Draft(duration: duration, limit: 1)
        try reject { try bad.append(AttributedString("Invalid"), range: .invalid) }
        try reject { try bad.append(AttributedString("Past end"), range: span(5100, 5700)) }
        print("PASS local speech draft timing, pause segmentation, punctuation, fallback ranges, capacity and sidecars")
    }

    /// Run the real mixer and converter against silence. No speech model,
    /// microphone, audio output, network request or permission dialog.
    static func mixInput() async throws {
        let clip = NLEClip(sourceID: UUID(), start: 0, sourceIn: 0, sourceOut: NLETime.scale, duration: NLETime.scale)
        for rate in [44_100, 48_000] {
            var sequence = NLESequence(name: "Silent", settings: .init(sampleRate: rate, channels: rate == 48_000 ? 2 : 1),
                                       tracks: [.init(name: "Voice", kind: .audio, clips: [clip])])
            try SequenceAutoCaptions.checkMix(sequence, offline: [])
            try reject { try SequenceAutoCaptions.checkMix(sequence, offline: [clip.sourceID]) }
            sequence.tracks[0].muted = true
            try reject { try SequenceAutoCaptions.checkMix(sequence, offline: []) }
            let project = NLEProject(sources: [], sequences: [sequence])
            let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                       channels: 1, interleaved: false)!
            let input = try SequenceAutoCaptions.MixInput(project: project, sequence: sequence, format: format) { _ in }
            var seconds = 0.0
            while let block = try await input.next() {
                try check(block.bufferFormat == format, "unexpected model format")
                seconds += block.bufferDuration.seconds
            }
            try check(abs(seconds - 1) < 0.01, "caption audio length")
            let cancelled = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await input.next()
            }
            do {
                _ = try await cancelled.value
                throw Failure(why: "caption cancellation ignored")
            } catch is CancellationError {}
        }
        print("PASS mono and stereo timeline conversion, muted and missing audio safeguards, cancellation")
    }
}
