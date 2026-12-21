// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AVFoundation

struct SequenceRecordingView: View {
    @ObservedObject var model: SequenceEditor
    @StateObject private var recording: NLERecording
    @Environment(\.dismiss) private var dismiss
    @State private var guide: CGImage?
    @State private var choices: [StudioMic] = []
    @State private var mic: StudioMic?
    @State private var channel = 0
    @State private var audition: AVAudioPlayer?
    @State private var inserted = false
    @State private var insertionError: String?

    init(model: SequenceEditor) {
        self.model = model
        _recording = StateObject(wrappedValue: NLERecording(projectID: model.project.id,
            sequenceID: model.sequence.id, at: model.player.position,
            directory: ReviewStore.storageDirectory, input: NLEMicrophone()))
    }

    private var status: String {
        switch recording.phase {
        case .idle: "Ready"
        case .permission: "Checking microphone access…"
        case .countdown(let value): "Starting in \(value)…"
        case .recording: "Recording"
        case .saving: "Saving and verifying…"
        case .saved: inserted ? "Take added on a new audio track" : "Take saved"
        case .failed: "No take saved"
        case .cancelled: "Countdown canceled"
        }
    }

    private func add() {
        guard !inserted else { return }
        do {
            guard !model.closed, model.busy == nil, model.sequence.id == recording.sequenceID else {
                throw NLERecording.Failure.changed
            }
            let (next, id) = try recording.inserting(into: model.project)
            try model.commit(next)
            model.selection = [id]
            model.notice = "Voice-over added. Save the project to keep this edit."
            inserted = true
            insertionError = nil
        } catch { insertionError = error.localizedDescription }
    }

    /// The reference picture follows recorded media time. Never feed audio
    /// into the speakers or change the editor's playhead while capturing.
    private func follow() async {
        guard recording.phase == .recording,
              let picture = try? NLEPicture(model.project, sequenceID: recording.sequenceID) else { return }
        do {
            while recording.phase == .recording {
                let elapsed = Int64(recording.seconds * Double(NLETime.scale))
                let tick = Int64(clamping: Int128(recording.position) + Int128(elapsed))
                guard tick < picture.sequence.duration else { break }
                let frame = try await picture.frame(at: tick)
                try Task.checkCancellation()
                guide = frame
                try await Task.sleep(for: .milliseconds(65))
            }
        } catch { /* Missing preview media does not interrupt the recording. */ }
    }

    @ViewBuilder private var actions: some View {
        switch recording.phase {
        case .recording:
            Button("Stop & Add Take") { recording.stop() }
                .keyboardShortcut(.defaultAction)
                .amberPrimary()
        case .permission, .countdown:
            Button("Cancel") { recording.cancel() }.keyboardShortcut(.cancelAction)
        case .saving:
            ProgressView().controlSize(.small)
        case .saved:
            Button("Listen") {
                do {
                    audition = try AVAudioPlayer(contentsOf: recording.destination)
                    audition?.play()
                } catch { insertionError = error.localizedDescription }
            }
            Button("Stop") { audition?.stop() }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([recording.destination]) }
            Spacer()
            if !inserted { Button("Add Saved Take", action: add) }
            Button("Done") { dismiss() }.amberPrimary().keyboardShortcut(.defaultAction)
        default:
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Spacer()
            Button("Record") {
                guide = nil
                recording.start()
            }.amberPrimary().disabled(model.busy != nil || model.closed)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Record Voice-over").font(.title2.bold())
            HStack {
                Label(recording.inputName, systemImage: "mic")
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("48 kHz mono").foregroundStyle(.secondary)
            }
            if recording.source == nil {
                HStack {
                    Picker("Input",selection:$mic) {
                        Text("System input").tag(nil as StudioMic?)
                        ForEach(choices) { choice in Text(choice.name).tag(Optional(choice)) }
                    }
                    if let mic {
                        Picker("Channel",selection:$channel) {
                            ForEach(0..<mic.channels,id:\.self) { i in Text(String(i+1)).tag(i) }
                        }.frame(width:112)
                    }
                }
                .disabled(recording.running)
                .onChange(of:mic) { channel = 0; recording.selectMic(mic,channel:0) }
                .onChange(of:channel) { recording.selectMic(mic,channel:channel) }
            }
            ZStack {
                Rectangle().fill(.black)
                if let image = guide ?? model.player.frame {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                }
                if case .countdown(let value) = recording.phase {
                    Text("\(value)").font(.system(size: 66, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white).padding(20).background(.black.opacity(0.7), in: Circle())
                }
            }.frame(height: 200).clipShape(RoundedRectangle(cornerRadius: 6))
            HStack {
                if recording.phase == .recording { Circle().fill(.red).frame(width: 10, height: 10) }
                Text(status).font(.headline)
                Spacer()
                Text(String(format: "%.1f s", recording.seconds)).monospacedDigit()
            }
            HStack {
                ProgressView(value: Double(min(1, max(0, (recording.level + 60) / 60))))
                    .tint(recording.level > -1 ? .red : .green)
                    .accessibilityLabel("Microphone peak")
                Text(recording.level <= -120 ? "−∞ dBFS" : String(format: "%.1f dBFS", recording.level))
                    .monospacedDigit().frame(minWidth: 88, alignment: .trailing)
            }
            Text(String(format: "New audio track at %.3f s · Silent picture guide",
                        Double(recording.position) / Double(NLETime.scale)))
            Text("Take location").font(.subheadline.bold())
            Text(recording.destination.path).textSelection(.enabled).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let issue = recording.issue {
                Text(issue).foregroundStyle(.orange)
                if recording.phase == .saved && !inserted { Text("The readable part is saved. Add it or keep the file separately.") }
            }
            if let insertionError { Text(insertionError).foregroundStyle(.orange) }
            HStack { actions }
        }
        .padding(22).frame(width: 540)
        .onAppear { model.player.pause(); model.viewer.pause(); choices = StudioMic.list() }
        .onChange(of: recording.phase) { _, phase in
            if phase == .saved && recording.issue == nil { add() }
        }
        .task(id: recording.phase == .recording) { await follow() }
        .interactiveDismissDisabled(recording.running)
        .onDisappear {
            audition?.stop()
            if recording.phase == .recording { recording.stop() }
            else if recording.phase != .saving { recording.cancel() }
        }
    }
}
