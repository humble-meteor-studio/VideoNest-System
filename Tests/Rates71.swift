// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
@testable import PlayerCore

@main enum Rates71 {
    struct Issue: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Issue(message: why) }
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL", error); exit(1) }
    }

    static func run() async throws {
        let root = URL.currentDirectory().standardizedFileURL
        let store = NLEDocumentStore(directory: root.appending(path: "profile"))
        let clock = ContinuousClock()
        let labels = ["23.976", "24", "25", "29.97", "30", "48", "50", "59.94", "60", "100", "119.88", "120"]
        try check(ProjectFormat.rateChoices.map(\.label) == labels.map { $0 + " fps" }, "readable frame rates")
        try check(ProjectFormat.rateChoices.map(\.key) == ProjectFormat.rates.map { "\($0.0)/\($0.1)" },
                  "exact project and delivery rate keys")
        try check(NLESettings.matchedRate(.nan) == nil && NLESettings.matchedRate(47.8) == nil, "invalid nominal rates")
        for (n,d) in ProjectFormat.rates {
            let settings = NLESettings(fpsNumerator: n, fpsDenominator: d)
            guard let step = settings.frameDuration, let match = NLESettings.matchedRate(Double(n)/Double(d)) else {
                throw Issue(message: "unsupported \(n)/\(d)")
            }
            try check(match == (n,d) && step * Int64(n) == NLETime.scale * Int64(d), "exact frame clock")
            try check(ProjectFormat.matches(settings, NLESettings(fpsNumerator: n * 2, fpsDenominator: d * 2)),
                      "equivalent rational rate")
            try check(ProjectCreation.validation(name: "Check", settings: settings, videoTracks: 1, audioTracks: 1) == nil,
                      "new project settings")
        }
        try check(NLESettings.matchedRate(119.88)?.1 == 1001 && NLESettings.matchedRate(120)?.1 == 1, "119.88 vs 120")
        print("PASS 12 rates, exact rational timebase, settings validation, delivery rate choices")
        let tests = [
            ("48",48,1,320,180,48), ("100",100,1,320,180,100), ("119",120000,1001,320,180,120),
            ("5K",25,1,5120,2880,50), ("8K",25,1,7680,4320,50)
        ]
        for (label, n, d, w, h, count) in tests {
            let large = w > 3840
            let source = root.appending(path: label + ".mov")
            let output = root.appending(path: label + "-render.mov")
            let start = clock.now
            let req = ProjectCreation(name: label, location: root, settings: NLESettings(),
                                      videoTracks: 2, audioTracks: 2, autoSave: true, proxies: false, automatic: true,
                                      copyMedia: false, media: [source], expectedIDs: nil)
            let doc = try await req.create(store: store)
            let project = try store.inspect(doc.revision.url).project
            let sequence = project.sequences[0]
            let format = sequence.settings
            try check(format.width == w && format.height == h && format.fpsNumerator == n && format.fpsDenominator == d,
                      "\(label) matched \(ProjectFormat.label(format))")
            let frame = NLETime.scale * Int64(d) / Int64(n)
            let pts = (0..<count).map { Int64($0) * frame }
            try check(project.sources[0].presentationTimes == pts && sequence.duration == frame * Int64(count),
                      "\(label) source timing \(sequence.duration)")
            if !large {
                let timeline = EditTimeline(try await EditTimeline.source(source), at: 0)
                let migrated = try await SequenceImport.migrate(timeline)
                try check(ProjectFormat.matches(format, migrated.sequences[0].settings), "\(label) Quick Edit migration")
            }
            let ready = clock.now
            let picture = try NLEPicture(project, sequenceID: sequence.id)
            for i in [0, count-1, count/2] {
                let frame = try await picture.frame(at: pts[i])
                try check(frame.width == w && frame.height == h, "\(label) decoded picture dimensions")
            }
            let viewed = clock.now
            let plan = SequenceDeliveryPlan(sequence: sequence, sources: project.sources, offline: [],
                scope: .whole, intervals: [(label, 0..<sequence.duration)], template: "{name}", settings: format,
                mbps: 8, mode: large ? .proRes : .render, smart: .init())
            try check(plan.issue == nil, plan.issue ?? "delivery")
            let job = try plan.job(project: project, sequenceIndex: 0, to: output)
            try await job.start()
            _ = try await job.wait()
            let written = clock.now
            let scan = try await NLEImport.scan(output)
            try check(scan.presentationTimes == pts && scan.duration == sequence.duration, "\(label) exported times")
            let asset = NLEImport.restrictedAsset(output)
            guard let audio = try await asset.loadTracks(withMediaType: .audio).first,
                  let video = try await asset.loadTracks(withMediaType: .video).first else {
                throw Issue(message: "\(label) missing track")
            }
            let range = try await audio.load(.timeRange)
            let size = try await video.load(.naturalSize)
            try check(size.width == CGFloat(w) && size.height == CGFloat(h), "\(label) export dimensions")
            try check(range.start == .zero && range.duration == CMTime(value: sequence.duration, timescale: CMTimeScale(NLETime.scale)),
                      "\(label) sound timing")
            print("PASS \(label) \(w)x\(h) \(n)/\(d) \(count) exact frame times and audio, import \(start.duration(to: ready)), three frame seeks \(ready.duration(to: viewed)), render and verify \(viewed.duration(to: written))")
        }
    }
}
