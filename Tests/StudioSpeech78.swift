// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import Foundation

@main @MainActor enum StudioSpeech78 {
    static func main() async {
        let root = URL.currentDirectory().standardizedFileURL, profile = root.appending(path:"profile")
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path else { exit(2) }
        let languages = await SequenceAutoCaptions.languages()
        print("Installed",languages.map(\.name))
        guard let language = languages.first(where: {
            $0.model == .speech && $0.locale.region?.identifier == "US" && $0.locale.language.languageCode?.identifier == "en"
        }) else { print("OPEN no local English model"); exit(2) }
        do {
            for file in CommandLine.arguments.dropFirst() {
                let source = try await NLEImport.scan(root.appending(path:file+".wav"))
                var a = NLEClip(sourceID:source.id,start:0,sourceIn:0,sourceOut:source.duration)
                var settings = NLESettings(width:320,height:180)
                if file == "long" {
                    settings.channels = 6
                    settings.surround = true
                    var audio = NLEAudioSettings()
                    audio.studio = StudioSound(mapping:.manual,routes:[.init(name:"Dialogue",destination:2)])
                    a.audio = audio
                    print("5.1 center channel only")
                }
                let seq = NLESequence(name:"Speech",settings:settings,tracks:[
                    .init(name:"V1",kind:.video),.init(name:"A1",kind:.audio,clips:[a])])
                let project = NLEProject(sources:[source],sequences:[seq],activeSequenceID:seq.id)
                let scan = StudioVoiceScan()
                let result = try await SequenceAutoCaptions.transcribe(project:project,sequence:seq,language:language,
                    limit:200,wordTimes:true,voice:scan,vocabulary:file == "long" ? ["Stockholm","Robin"] : []) { _ in }
                var draft = try await scan.draft(result)
                print(file, draft.analysis)
                for unit in draft.units {
                    print(SequenceText.timestamp(unit.cue.start), SequenceText.timestamp(unit.cue.end),
                          "Speaker",unit.speaker+1,unit.weakVoice ? "?" : "-",unit.cue.text,unit.weakText ? "?" : "-")
                }
                guard result.count >= 2, result.allSatisfy({ $0.start >= 0 && $0.end > $0.start && $0.end <= seq.duration }),
                      zip(result, result.dropFirst()).allSatisfy({ $0.end <= $1.start }) else { print("FAIL model boundaries"); exit(1) }
                let marks = try draft.captions(seq.settings,saved:nil)
                print("Captions",marks.map(\.text))
                print("Possible missed speech", draft.uncovered.map { SequenceText.timestamp($0.lowerBound) + "…" + SequenceText.timestamp($0.upperBound) })
                if file == "master" {
                    guard draft.units.map(\.speaker) == [0,1,1,1,1,1],
                          draft.units.suffix(2).allSatisfy(\.weakText),
                          let gap = draft.uncovered.first, gap.upperBound > 64 * NLETime.scale / 10
                    else { print("FAIL uncovered final word or uncertainty"); exit(1) }
                    do { _ = try draft.addMissing(" "); exit(1) } catch {}
                    var collision = draft
                    collision.units[collision.units.count-1].cue.end = gap.upperBound
                    do { _ = try collision.addMissing("Overlap"); exit(1) } catch {}
                    let correction = try draft.addMissing("Go.")
                    guard draft.units.last?.id == correction, draft.units.last?.weakVoice == true else { exit(1) }
                    draft.units[4].cue.text = "Um."
                    draft.units[5].cue.text = "Let's"
                    let revised = try draft.captions(seq.settings,saved:nil)
                    _ = try SequenceText.encode(revised,format:.srt)
                    print("PASS missed tail flagged, rejected blank and overlap, manually corrected SRT",revised.map(\.text))
                }
                if file == "long" {
                    let voices = draft.units.enumerated().map { (($0.offset / 7) % 2) == $0.element.speaker }
                    guard voices.count == 28, !voices.contains(false), draft.uncovered.isEmpty else { exit(1) }
                    print("PASS 28 units, all four speaker turns correctly grouped")
                }
                let turn = draft.units[0].speaker
                draft.changeTurn(at:0)
                guard draft.units[0].speaker != turn, !draft.units[0].weakVoice else { exit(1) }
                _ = try SequenceText.encode(marks,format:.srt)
                print("PASS",language.name,result.count,"ordered time ranges, manual correction and SRT")
            }
            let scan = StudioVoiceScan()
            await scan.read(Array(repeating:0,count:88200),rate:44100)
            let marks = [NLEMark(anchor:.sequence,start:0,end:NLETime.scale,text:"Caption",subtitle:true)]
            let fallback = try await scan.draft(marks)
            guard fallback.units[0].weakVoice else { exit(1) }
            print("PASS silent input uncertain")
        } catch { print("FAIL",error,error.localizedDescription);exit(1) }
    }
}
