// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

/// Optional local smoke check. The shell harness generates speech fixtures
/// and passes the installed model and file explicitly.
@main enum SequenceSpeechChecks {
    static func main() async throws {
        let options = await SequenceAutoCaptions.languages()
        guard CommandLine.arguments.count == 4 else {
            for option in options { print(option.locale.identifier, option.model.rawValue) }
            return
        }
        let args = CommandLine.arguments
        guard let language = options.first(where: { $0.locale.identifier == args[1] && $0.model.rawValue == args[2] }) else {
            print("SKIP", args[1], args[2], "is not installed.")
            return
        }
        let url = URL(fileURLWithPath: args[3])
        let seconds = try await AVURLAsset(url: url).load(.duration).seconds
        let span = Int64(seconds * Double(NLETime.scale))
        let source = NLESource(url: url, duration: span, audioOnly: true)
        let clip = NLEClip(sourceID: source.id, start: NLETime.scale, sourceIn: 0, sourceOut: span, duration: span)
        let seq = NLESequence(name: "Speech", tracks: [.init(name: "Voice", kind: .audio, clips: [clip])])
        let project = NLEProject(sources: [source], sequences: [seq])
        try project.validate()
        do {
            try SequenceAutoCaptions.checkMix(seq, offline: [])
            let result = try await SequenceAutoCaptions.transcribe(project: project, sequence: seq, language: language,
                                                                   limit: 32) { _ in }
            print(language.name, "· one second of silence before the clip")
            for cue in result {
                print(SequenceText.timestamp(cue.start), SequenceText.timestamp(cue.end), cue.text.replacingOccurrences(of: "\n", with: " "))
            }
            let issues = SequenceText.diagnose(result, duration: seq.duration)
            let text = result.map(\.text).joined(separator: " ").lowercased()
            let keywords = args[1] == "sv_SE" ? ["himlen", "gräset", "blå"] : ["sky", "grass", "blue"]
            guard !result.isEmpty, result.allSatisfy({ !$0.isTitle && $0.subtitle == true }),
                  issues.invalidTime.isEmpty, issues.empty.isEmpty, issues.overlaps.isEmpty, issues.outside.isEmpty,
                  keywords.filter({ text.contains($0) }).count >= 2 else {
                throw SequenceText.Failure("Check caption timing and recognized words.")
            }
            for format in SequenceText.Format.allCases {
                let data = try SequenceText.encode(result, format: format)
                let decoded = try SequenceText.parse(String(decoding: data, as: UTF8.self), format: format)
                guard decoded.map(\.text) == result.map(\.text) && decoded.map(\.start) == result.map(\.start) &&
                      decoded.map(\.end) == result.map(\.end) else { throw SequenceText.Failure("Sidecar mismatch.") }
            }
            print("PASS", url.lastPathComponent, result.count, "cues, keywords, sequence bounds, SRT and WebVTT round trip")
        } catch {
            print("FAIL", args[1], error)
            exit(1)
        }
    }
}
