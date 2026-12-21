// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Owned by one open editor, never serialized into the document, its
/// autosave, another tab, or a queued job. IDs survive selection and moves.
struct SequenceAudioDrafts {
    struct Target: Hashable {
        let sequence: UUID
        let clip: UUID?
        let bus: AudioGroup?
        let fxReturn: Bool
        init(_ sequence: UUID, clip: UUID? = nil, bus: AudioGroup? = nil, fxReturn: Bool = false) {
            self.fxReturn = fxReturn
            self.bus = bus
            self.sequence = sequence
            self.clip = clip
        }
    }

    private enum Value {
        case clip(UUID, NLEAudioSettings)
        case master(NLEMastering)
        case group(GroupMix)
        case fxReturn(SharedAudioReturn)
    }

    private var values = [Target: Value]()
    var count: Int { values.count }
    var targets: Set<Target> { Set(values.keys) }
    func contains(_ target: Target) -> Bool { values[target] != nil }
    mutating func discard(_ targets: Set<Target>) {
        for target in targets { values.removeValue(forKey: target) }
    }

    func settings(_ clip: NLEClip, in sequence: UUID) -> NLEAudioSettings {
        if case let .clip(source, value) = values[Target(sequence, clip: clip.id)], source == clip.sourceID {
            return value
        }
        return clip.audio ?? NLEAudioSettings()
    }

    func group(_ bus: AudioGroup, in sequence: NLESequence) -> GroupMix {
        if case let .group(value) = values[Target(sequence.id,bus:bus)] { return value }
        return sequence.audioGroups?[bus] ?? GroupMix()
    }
    mutating func set(_ value: GroupMix, bus: AudioGroup, in sequence: NLESequence) {
        values[Target(sequence.id,bus:bus)] = value == (sequence.audioGroups?[bus] ?? GroupMix()) ? nil : .group(value)
    }

    func settings(_ sequence: NLESequence) -> NLEMastering {
        if case let .master(value) = values[Target(sequence.id)] { return value }
        return sequence.mastering ?? NLEMastering()
    }

    func sharedReturn(in sequence: NLESequence) -> SharedAudioReturn {
        if case let .fxReturn(config) = values[Target(sequence.id,fxReturn:true)] { return config }
        return sequence.audioReturn ?? SharedAudioReturn()
    }

    mutating func set(_ config: SharedAudioReturn, in sequence: NLESequence) {
        values[Target(sequence.id,fxReturn:true)] =
            config == (sequence.audioReturn ?? SharedAudioReturn()) ? nil : .fxReturn(config)
    }

    mutating func set(_ value: NLEAudioSettings, for clip: NLEClip, in sequence: UUID) {
        values[Target(sequence, clip: clip.id)] = value == (clip.audio ?? NLEAudioSettings())
            ? nil : .clip(clip.sourceID, value)
    }

    mutating func set(_ value: NLEMastering, for sequence: NLESequence) {
        values[Target(sequence.id)] = value == (sequence.mastering ?? NLEMastering()) ? nil : .master(value)
    }

    /// Build a complete transaction before touching history. A missing clip
    /// stays pending so Undo can bring it back, or the user can discard it.
    func applying(_ targets: Set<Target>, to project: NLEProject) throws -> NLEProject {
        var next = project
        let missing = SequenceImport.Issue("Audio preview target changed. Undo the removal or discard that preview in Audio.")
        for target in targets {
            guard let i = next.sequences.firstIndex(where: { $0.id == target.sequence }),
                  let value = values[target] else { throw missing }
            switch value {
            case let .fxReturn(config):
                next.sequences[i].audioReturn = config == SharedAudioReturn() ? nil : config
            case let .group(group):
                guard let bus = target.bus else { throw missing }
                var groups = next.sequences[i].audioGroups ?? [:]
                groups[bus] = group
                next.sequences[i].audioGroups = groups
            case let .master(master):
                next.sequences[i].mastering = master == NLEMastering() ? nil : master
            case let .clip(source, settings):
                let sequence = next.sequences[i]
                guard let id = target.clip, let t = sequence.tracks.firstIndex(where: {
                    $0.kind == .audio && $0.clips.contains { $0.id == id }
                }), let c = sequence.tracks[t].clips.firstIndex(where: { $0.id == id && $0.sourceID == source })
                else { throw missing }
                if let lock = sequence.lockedMember(of: sequence.tracks[t], clipID: id) {
                    throw NLEProject.Failure.locked(lock)
                }
                next.sequences[i].tracks[t].clips[c].audio = settings == NLEAudioSettings() ? nil : settings
            }
        }
        try next.validate()
        return next
    }
}

extension SequenceEditor {
    typealias AudioTarget = SequenceAudioDrafts.Target

    func audioLabel(_ target: AudioTarget) -> String {
        guard let seq = project.sequences.first(where: { $0.id == target.sequence }) else { return "Removed sequence" }
        if let bus = target.bus { return seq.name + " · " + bus.rawValue }
        if target.fxReturn { return seq.name + " · FX Return" }
        guard let id = target.clip else { return seq.name + " · Master" }
        for track in seq.tracks where track.kind == .audio {
            if let clip = track.clips.first(where: { $0.id == id }) {
                return [seq.name, track.name, displayName(clip), SequenceText.timestamp(clip.start)].joined(separator: " · ")
            }
        }
        return seq.name + " · Removed clip"
    }

    @discardableResult
    func applyAudio(_ targets: Set<AudioTarget>) -> Bool {
        guard busy == nil, !closed else { return false }
        do {
            try commit(audioDrafts.applying(targets, to: project))
            audioDrafts.discard(targets)
            return true
        } catch { report(error); return false }
    }

    func allowExportWithDrafts() -> Bool { resolveAudio(closing: false) }
    func allowCloseWithDrafts() -> Bool { resolveAudio(closing: true) }

    private func resolveAudio(closing: Bool) -> Bool {
        let targets = audioDrafts.targets.filter { closing || $0.sequence == sequence.id }
        guard !targets.isEmpty else { return true }
        let window = NSApp.keyWindow
        let focus = window?.firstResponder
        let alert = NSAlert()
        let title = document?.revision.url.lastPathComponent ?? sequence.name
        alert.messageText = "\(title) · \(targets.count) audio previews not applied"
        let list = targets.map(audioLabel).sorted()
        let details = list.prefix(5).joined(separator: "\n") + (list.count > 5 ? "\n…" : "")
        alert.informativeText = details + "\n\n" + (closing
            ? "Apply the previews to the project before closing, or discard them. Applied changes still need to be saved."
            : "Apply previews to this sequence, or use the applied mix and keep previews for later.")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: closing ? "Discard" : "Use Applied Mix").hasDestructiveAction = closing
        switch alert.runModal() {
        case .alertSecondButtonReturn: return applyAudio(targets)
        case .alertThirdButtonReturn:
            if closing { audioDrafts.discard(targets) }
            return true
        default:
            if let focus { window?.makeFirstResponder(focus) }
            return false
        }
    }
}
