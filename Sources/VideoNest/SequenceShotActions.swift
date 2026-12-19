// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import SwiftUI

extension SequenceEditor {
    private func showSource() {
        if player.playing { player.pause() }
        mode = .precision
        composing = false
        showLibrary = false
        dual = true
    }

    private func current(_ shot: NLEShot) -> Bool {
        !closed && dual && generation == shot.generation &&
            sequence.id == shot.sequenceID && selection == [shot.clip.id]
    }

    func matchFrame() {
        guard busy == nil, !closed else { return }
        do {
            let shot = try NLEShot(project: project, selection: selection, at: player.position,
                                   generation: generation, replacing: false)
            let pts = try shot.matchedTime()
            showSource()
            viewer.open(shot.original, target: shot, match: pts, marks: shot.clip.sourceIn..<shot.clip.sourceOut) {
                [weak self] in self?.current(shot) == true
            }
        } catch { report(error) }
    }

    func returnToSequence() {
        let target = viewer.shot
        viewer.pause()
        if let target, current(target) { player.seek(target.playhead) }
        dual = false
    }

    func tryAnotherShot() {
        guard busy == nil, !closed else { return }
        do {
            let shot = try NLEShot(project: project, selection: selection, at: player.position,
                                   generation: generation, replacing: true)
            guard !offline.contains(shot.original.id) else {
                throw NLEShot.Issue("Verify or relink the selected original in Media first.")
            }
            showSource()
            if let source = viewer.source, viewer.ready, project.sources.contains(source),
               source.audioOnly != true, source.isStill != true, viewer.input < viewer.output {
                compare(source, with: shot, marks: viewer.input..<viewer.output)
            } else {
                viewer.beginComparison(shot)
            }
        } catch { report(error) }
    }

    private func compare(_ source: NLESource, with shot: NLEShot, marks: Range<Int64>? = nil) {
        guard current(shot), project.sources.contains(source) else {
            message = "Project changed. Select the shot again."
            return
        }
        viewer.open(source, target: shot, marks: marks) { [weak self] in self?.current(shot) == true }
    }

    func loadViewer(_ url: URL) {
        guard busy == nil, !closed else { return }
        showSource()
        if let source = project.sources.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
            if let shot = viewer.shot, viewer.comparing { compare(source, with: shot) }
            else { viewer.open(source) }
            return
        }
        guard !viewer.comparing else {
            message = "Choose a movie already in Media to replace the picture."
            return
        }
        viewer.close()
        busy = "Opening source…"
        work = Task {
            defer { busy = nil }
            do {
                let source = try await NLEImport.scan(url)
                try Task.checkCancellation()
                guard !closed, dual else { return }
                viewer.open(source)
            } catch is CancellationError {} catch { report(error) }
        }
    }

    func chooseShot(_ source: NLESource) {
        guard busy == nil, let shot = viewer.shot, viewer.comparing else { return }
        compare(source, with: shot)
    }

    var replacementIssue: String? {
        guard viewer.comparing, let shot = viewer.shot else { return "Choose Try Another Shot first." }
        guard current(shot) else { return "Project changed. Select the shot again." }
        guard let source = viewer.source else { return "Choose a movie from Media, then mark In." }
        if let error = viewer.error { return error }
        guard viewer.ready else { return "Checking the original…" }
        guard !offline.contains(source.id), !offline.contains(shot.original.id) else {
            return "Verify or relink both originals in Media."
        }
        if case .failure(let issue) = viewer.proposal { return issue.localizedDescription }
        return nil
    }

    var canReplacePicture: Bool {
        guard busy == nil, replacementIssue == nil, case .success = viewer.proposal else { return false }
        return true
    }

    func replacePicture() {
        guard busy == nil, !closed else { return }
        guard canReplacePicture, let shot = viewer.shot, let source = viewer.source else {
            message = replacementIssue
            return
        }
        viewer.pause()
        if player.playing { player.pause() }
        let request = viewer.openID
        let input = viewer.input, output = viewer.output
        busy = "Checking both originals…"
        work = Task {
            defer { busy = nil }
            do {
                // Check the actual picture index as well as file contents. A
                // project can contain stale or hand-edited presentation times.
                let inputs = source.id == shot.original.id ? [source] : [shot.original, source]
                let before = inputs.map { NLEImport.identity($0.url) }
                for original in inputs {
                    let actual = try await NLEImport.scan(original.url)
                    try Task.checkCancellation()
                    guard current(shot), viewer.openID == request, viewer.comparing else { return }
                    guard actual.fingerprint == original.fingerprint, actual.duration == original.duration,
                          actual.presentationTimes == original.presentationTimes,
                          actual.audioOnly != true, actual.isStill != true else { throw NLEImport.Failure.changed }
                }
                guard inputs.map({ NLEImport.identity($0.url) }) == before,
                      canConfirm(request: request, source: source, input: input, output: output) else {
                    throw NLEShot.Issue("The source or range changed. Check both originals and try again.")
                }
                let next = try shot.replacing(in: project, selection: selection, generation: generation,
                                              source: source, input: input, output: output)
                try commit(next)
                dual = false
                notice = "Picture replaced on \(shot.trackName). Audio unchanged. Undo with ⌘Z."
            } catch is CancellationError {} catch {
                if !closed, viewer.openID == request, viewer.comparing { report(error) }
            }
        }
    }

    private func canConfirm(request: UUID, source: NLESource, input: Int64, output: Int64) -> Bool {
        viewer.openID == request && viewer.source == source && viewer.input == input &&
            viewer.output == output && replacementIssue == nil
    }

    func placeViewer(overwrite: Bool) {
        guard !viewer.comparing, let source = viewer.source, viewer.ready, viewer.output > viewer.input else { return }
        viewer.pause()
        player.pause()
        let targets: NLETrackRouting.Placement
        do { targets = try routing.placement(in: sequence, video: source.audioOnly != true, audio: viewer.hasAudio) }
        catch { report(error); return }
        let video = targets.video
        let audio = targets.audio
        _ = place(source: source, sourceIn: viewer.input, sourceOut: viewer.output, at: player.position,
                  videoTrack: source.audioOnly == true ? nil : video, audioTrack: viewer.hasAudio ? audio : nil,
                  hasAudio: viewer.hasAudio, overwrite: overwrite)
    }

    func attachProxy(_ source: NLESource) {
        guard busy == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a proxy with matching frame times"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = "Checking proxy…"
        work = Task {
            defer { busy = nil }
            do {
                var value = project
                guard let i = value.sources.firstIndex(where: { $0.id == source.id }) else { return }
                value.sources[i] = try await NLEVariants.attaching(url, to: source, kind: .proxy)
                let proxy = try await NLEImport.proxy(for: value.sources[i])
                try await NLEProxyWriter.checkLayout(source, proxy)
                try await NLEMedia.verify(source)
                guard project.sources.contains(source), !closed,
                      let current = project.sources.firstIndex(of: source) else { return }
                var updated = project
                updated.sources[current] = value.sources[i]
                try Task.checkCancellation()
                proxyEnabled = true
                try commit(updated)
            } catch { report(error) }
        }
    }
}
