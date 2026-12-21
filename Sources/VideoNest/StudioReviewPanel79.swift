// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

struct StudioReviewPanel79: View {
    @ObservedObject var model: SequenceEditor
    @Environment(\.dismiss) private var dismiss
    @State private var book: StudioReview79?
    @State private var identity: StudioReview79.Identity?
    @State private var generation: UInt64?
    @State private var selected: UUID?
    @State private var label = ""
    @State private var comment = ""
    @State private var message = ""
    @State private var onlyOpen = false
    @State private var task: Task<Void,Never>?
    @State private var rendering = false
    private var current: StudioReview79.Cut? { book?.versions.first { $0.id == selected } }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard task == nil else { return }
        message = ""
        task = Task {
            defer { task = nil; rendering = false }
            do { try await action() }
            catch is CancellationError { message = "Cancelled." }
            catch { message = error.localizedDescription }
        }
    }

    private func create() {
        guard let book, let identity, generation == model.generation, model.ready, model.audioDrafts.count == 0 else { message = "Apply audio changes and check original media first."; return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "Choose a destination for a new review folder. Check the rendered picture and audio before sharing."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let cut = StudioReview79.Cut(name:label,digest:identity.digest,duration:model.sequence.duration)
        let project = model.project, sequence = model.sequence
        rendering = true
        perform {
            let url = try await StudioReview79.render(cut,project:project,sequence:sequence,folder:folder)
            // Complete the ledger write even if cancellation arrived after the folder was published.
            do { self.book = try await Task.detached { try await book.save(cut) }.value }
            catch { throw StudioReview79.Issue("Saved \(url.lastPathComponent), but could not register it. Reopen this panel and create a new copy before sharing. " + error.localizedDescription) }
            comment = ""
            selected = cut.id
            label = "Version " + String(book.versions.count+2)
            message = "Saved \(url.lastPathComponent). Share both files together."
        }
    }

    private func receive(_ version: StudioReview79.Cut) {
        guard let book else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "Choose the comments file returned by the reviewer."
        guard panel.runModal() == .OK, let file = panel.url else { return }
        perform {
            var next = version
            try next.merge(try await StudioReview79.incoming(file))
            self.book = try await book.save(next)
            message = "Added \(next.notes.count-version.notes.count) comments."
        }
    }

    @ViewBuilder private func notes(_ version: StudioReview79.Cut) -> some View {
        let matches = generation == model.generation && identity?.matches(version) == true
        if !matches {
            Text("The sequence has changed. Times refer to the reviewed cut. Open the corresponding project version to jump to a comment.")
                .font(.callout).foregroundStyle(.orange)
        }
        let items = version.notes.filter { !onlyOpen || $0.resolved != true }
        List(items) { note in
            HStack(alignment:.top,spacing:10) {
                Button(SequenceText.timestamp(note.ms*(NLETime.scale/1000))) {
                    guard generation == model.generation, identity?.matches(version) == true else { return }
                    model.player.seek(note.ms*(NLETime.scale/1000))
                    dismiss()
                }.monospacedDigit().disabled(!matches)
                VStack(alignment:.leading,spacing:4) {
                    Text(note.author.isEmpty ? "Reviewer" : note.author).font(.caption.bold()).foregroundStyle(.secondary)
                    Text(verbatim:note.text).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                }
                Spacer()
                Button(note.resolved == true ? "Reopen" : "Resolve") {
                    guard let book, let i = version.notes.firstIndex(where: { $0.id == note.id }) else { return }
                    perform {
                        var next = version
                        next.notes[i].resolved = note.resolved != true
                        self.book = try await book.save(next)
                    }
                }
            }.padding(.vertical,4)
        }.overlay { if items.isEmpty { Text("No comments in this view").foregroundStyle(.secondary) } }
        if matches {
            HStack {
                TextField("Note at " + SequenceText.timestamp(model.player.position),text:$comment)
                Button("Add Note") {
                    guard let book else { return }
                    perform {
                        var next = version
                        let note = StudioReview79.Note(ms:min(version.lastMS,model.player.position/(NLETime.scale/1000)),author:"Editor",text:comment)
                        try next.merge(.init(version:version.id,notes:[note]))
                        self.book = try await book.save(next)
                        comment = ""
                    }
                }.disabled(comment.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label("Client Review",systemImage:"text.bubble").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.disabled(task != nil).keyboardShortcut(.cancelAction)
            }
            Group {
                Text("Create a movie and an offline review page. Ask the reviewer to open Review.html and send back the saved JSON file. Nothing is uploaded.")
                    .foregroundStyle(.secondary)
                HStack {
                    TextField("Version name",text:$label).textFieldStyle(.roundedBorder)
                    Text(StudioReview79.mode(model.sequence.settings).title)
                    Button("Create Review Copy…",action:create).amberPrimary()
                        .disabled(book == nil || generation != model.generation || !model.ready || label.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || label.utf8.count > 256)
                }
                Divider()
                if let book, let cut = current {
                    HStack {
                        Picker("Version",selection:$selected) {
                            ForEach(book.versions) { item in
                                Text(item.name + " · " + item.id.uuidString.prefix(8)).tag(Optional(item.id))
                            }
                        }
                        Toggle("Open only",isOn:$onlyOpen)
                        Button("Import Comments…") { receive(cut) }
                    }
                    notes(cut)
                } else {
                    ContentUnavailableView("No Review Versions",systemImage:"text.bubble",description:Text("Create your first review copy to collect timed comments.")).frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }.disabled(task != nil)
            HStack {
                if task != nil { ProgressView().controlSize(.small) }
                if rendering {
                    Text("Rendering the applied sequence…")
                    Button("Cancel") { task?.cancel() }
                } else { Text(message).foregroundStyle(.secondary).textSelection(.enabled) }
            }.font(.callout)
            Text("Versions and comments are saved on this Mac, outside the project.").font(.caption).foregroundStyle(.secondary)
        }.padding(20).frame(width:760,height:525).interactiveDismissDisabled(task != nil)
        .onAppear {
            let directory = ReviewStore.storageDirectory
            perform {
                let project = model.project, sequence = model.sequence
                generation = model.generation
                let ledger = try await StudioReview79(directory:directory,project:project.id,sequence:sequence.id).load()
                identity = try await StudioReview79.identity(sequence, sources: project.sources, reviews: ledger.versions)
                book = ledger
                selected = ledger.versions.first?.id
                label = "Version " + String(ledger.versions.count+1)
            }
        }
        .onChange(of:selected) { _,_ in comment = "" }
        .onDisappear { task?.cancel() }
    }
}
