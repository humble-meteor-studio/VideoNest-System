// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

extension SequenceEditor {
    func handle(_ event: NSEvent) -> Bool {
        guard busy == nil, !renaming, message == nil else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if key == "e", flags == .command || flags == [.shift, .command] {
            if !event.isARepeat { reviewExport() }
            return true
        }
        if showLibrary { return false }
        if draggingTimeline {
            if event.keyCode == 53 { cancelTimelineDrag = true }
            return true
        }
        if composing && event.keyCode == 53 { composing = false; return true }
        if dual && viewer.shot != nil && event.keyCode == 53 {
            returnToSequence()
            return true
        }
        if flags == .command || flags == [.shift,.command] {
            guard !event.isARepeat else { return true }
            switch key {
            case "s": save(asNew: flags.contains(.shift))
            case "z": undo(redo: flags.contains(.shift))
            case "c": command("copy")
            case "v": command("paste")
            case "d": command("duplicate")
            default: return false
            }
            return true
        }
        if event.keyCode == 48, mode == .trim, flags.isEmpty || flags == .shift {
            focusStart.toggle()
            return true
        }
        if flags == .option, mode == .precision, !composing, event.keyCode == 123 || event.keyCode == 124 {
            if !event.isARepeat { goToCut(forward: event.keyCode == 124) }
            return true
        }
        guard flags.isEmpty else { return false }
        if event.keyCode == 123 || event.keyCode == 124 {
            step(event.keyCode == 123 ? -1 : 1)
            return true
        }
        if event.isARepeat { return true }
        switch event.keyCode {
        case 53: if mode == .trim { mode = .precision } else { closeRequested = true }
        case 49: toggle()
        case 51,117: command("delete")
        default:
            switch key {
            case "j": player.play(rate: -1, loop: looping)
            case "k": player.pause()
            case "l": player.play(loop: looping)
            case "i": inPoint = player.position; outPoint = nil
            case "o": outPoint = min(sequence.duration, player.position + tick)
            case "m": mark()
            case "s": command("split")
            case "f" where mode == .precision && !composing && selection.count == 1: matchFrame()
            default: return false
            }
        }
        return true
    }

    func toggle() {
        if player.playing { player.pause() }
        else { player.play(loop: looping) }
    }

    func step(_ delta: Int64) {
        let amount = tick * delta
        if mode == .trim, let clip = selected {
            let time = focusStart ? clip.start + amount : clip.end + amount
            if focusStart { inPoint = min(max(inPoint + amount, clip.start), (outPoint ?? clip.end) - tick) }
            else { outPoint = min(max((outPoint ?? clip.end) + amount, inPoint + tick), clip.end) }
            player.seek(focusStart ? inPoint : max(inPoint, (outPoint ?? time) - tick))
        } else {
            player.seek(max(0, min(sequence.duration-1, player.position + amount)))
        }
    }

    func mark() {
        let lower = inPoint, upper = min(sequence.duration, outPoint ?? player.position + tick)
        guard upper > lower else { message = "Set In before Out."; return }
        let oldTime = player.position
        let resume = player.playing
        update { doc, i in
            doc.sequences[i].marks.append(.init(anchor: .sequence, start: lower, end: upper,
                                                text: "Range \(doc.sequences[i].marks.count + 1)"))
        }
        inPoint = upper
        outPoint = nil
        if resume { player.seek(oldTime); player.play(loop: looping) }
    }

    func moveMark(_ id: UUID, _ start: Int64) {
        update { doc,i in
            guard let m = doc.sequences[i].marks.firstIndex(where: { $0.id == id }) else { return }
            var mark = doc.sequences[i].marks[m]
            let length = mark.end - mark.start
            guard start >= 0, start <= Int64.max-length else { throw NLEProject.Failure.invalidEdit }
            mark.start = start
            mark.end = start + length
            doc.sequences[i].marks[m] = mark
        }
    }

    func linked(_ ids: Set<UUID>, in seq: NLESequence) -> Set<UUID> {
        seq.related(ids)
    }

    func command(_ action: String) {
        guard busy == nil else { return }
        let chosen = linked(selection, in: sequence)
        switch action {
        case "copy":
            if !chosen.isEmpty { pasteboard = (sequence, chosen); notice = "Copied \(chosen.count) clips" }
        case "duplicate", "paste":
            let source = action == "duplicate" ? (sequence, chosen) : pasteboard
            guard let (seq, ids) = source else { return }
            let clips = seq.tracks.flatMap(\.clips).filter { ids.contains($0.id) }
            guard let first = clips.map(\.start).min(), let end = clips.map(\.end).max() else { return }
            let target = action == "duplicate" ? end : player.position
            do {
                var copy = project
                var current = sequence
                var newIDs = [UUID:UUID]()
                var links = [UUID:UUID]()
                var groups = [UUID:UUID]()
                var pairs = [UUID:UUID]()
                for track in seq.tracks {
                    let chosenParts = track.clips.filter { ids.contains($0.id) }
                    guard !chosenParts.isEmpty else { continue }
                    guard let row = current.tracks.firstIndex(where: { $0.kind == track.kind && $0.name == track.name }),
                          !current.tracks[row].locked else { throw NLEProject.Failure.invalidEdit }
                    for var clip in chosenParts {
                        let time = Int128(target) + Int128(clip.start) - Int128(first)
                        guard let start = Int64(exactly: time) else { throw NLEProject.Failure.invalidEdit }
                        clip.start = start
                        let new = UUID()
                        newIDs[clip.id] = new
                        clip.id = new
                        if let old = clip.linkID {
                            let link = links[old] ?? UUID()
                            links[old] = link
                            clip.linkID = link
                        }
                        if let old = clip.groupID {
                            let group = groups[old] ?? UUID()
                            groups[old] = group
                            clip.groupID = group
                        }
                        if let old = clip.syncID {
                            let pair = pairs[old] ?? UUID()
                            pairs[old] = pair
                            clip.syncID = pair
                        }
                        current.tracks[row].clips.append(clip)
                    }
                }
                for var mark in seq.marks {
                    guard case .clip(let key) = mark.anchor, let replacement = newIDs[key] else { continue }
                    mark.id = UUID()
                    mark.anchor = .clip(replacement)
                    current.marks.append(mark)
                }
                copy.sequences[sequenceIndex] = current
                try commit(copy)
                selection = Set(newIDs.values)
            } catch { report(error) }
        case "split", "delete":
            do {
                var transaction = history
                var remaining = chosen
                var lost = [String]()
                while let id = remaining.first {
                    let operation: NLEEdit = action == "split" ? .split(id, at: player.position) : .remove(id)
                    let result = try transaction.preview(operation)
                    lost += result.removedMarks.map(\.text)
                    remaining.subtract(result.affectedClips)
                    try transaction.replace(result.project)
                }
                if !lost.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = "Remove \(lost.count) linked marks?"
                    alert.informativeText = lost.prefix(10).joined(separator: "\n")
                    alert.addButton(withTitle: "Cancel")
                    alert.addButton(withTitle: "Remove from Sequence")
                    guard alert.runModal() == .alertSecondButtonReturn else { return }
                }
                try commit(transaction.project)
            } catch { report(error) }
        case "group": useTool(.group)
        case "ungroup": useTool(.ungroup)
        case "link": useTool(.link)
        case "unlink": useTool(.unlink)
        case "restore": useTool(.restoreSync)
        case "ripple": useTool(.rippleDelete)
        case "rename":
            guard !sequence.tracks.contains(where: { $0.locked && $0.clips.contains { chosen.contains($0.id) } })
            else { message = "Unlock all affected tracks before renaming."; return }
            renaming = true
        default: break
        }
    }
}
