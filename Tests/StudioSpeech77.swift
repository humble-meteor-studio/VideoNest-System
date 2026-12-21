// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import Foundation

/// Optional isolated check of a real installed model after StudioAV77.sh.
@main @MainActor enum StudioSpeech77 {
    static func main() async {
        let root = URL.currentDirectory().standardizedFileURL, profile = root.appending(path:"profile")
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path else { exit(2) }
        guard let language = await SequenceAutoCaptions.languages().first(where: {
            $0.model == .speech && $0.locale.region?.identifier == "US" && $0.locale.language.languageCode?.identifier == "en"
        }) else { print("OPEN no local English model"); exit(2) }
        do {
            let store = NLEDocumentStore(directory: profile)
            let project = try store.inspect(root.appending(path:"Live.vnedit")).project
            let seq = project.sequences[1]
            let result = try await SequenceAutoCaptions.transcribe(project:project,sequence:seq,language:language,
                                                                    limit:200,wordTimes:true) { _ in }
            for unit in result { print(SequenceText.timestamp(unit.start), SequenceText.timestamp(unit.end), unit.text) }
            guard result.count >= 2, result.allSatisfy({ $0.start >= 0 && $0.end > $0.start && $0.end <= seq.duration }),
                  zip(result, result.dropFirst()).allSatisfy({ $0.end <= $1.start }) else { print("FAIL model boundaries"); exit(1) }
            print("PASS",language.name,result.count,"real recognition units with ordered time ranges")
        } catch { print("FAIL",error,error.localizedDescription);exit(1) }
    }
}
