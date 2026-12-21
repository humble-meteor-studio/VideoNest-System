// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Created on demand by Edit. The worker survives dismissing the sheet.
@MainActor final class SequenceProxyController: ObservableObject {
    static let shared = SequenceProxyController()
    private let cache: NLEProxyCache
    private let preference: URL
    @Published private(set) var limit: Int
    @Published private(set) var stats: NLEProxyCache.Stats?
    @Published private(set) var activity: String?
    @Published private(set) var progress: Double?
    @Published private(set) var message = ""
    private var task: Task<Void, Never>?

    private init() {
        let regression = ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"]
        let root = regression.map { URL(fileURLWithPath: $0, isDirectory: true) } ??
            URL.cachesDirectory.appendingPathComponent(SystemStorage.folder, isDirectory: true)
        cache = NLEProxyCache(directory: root.appendingPathComponent("Preview Proxies", isDirectory: true))
        let file = ReviewStore.storageDirectory.appendingPathComponent("PreviewProxyLimit.txt")
        preference = file
        if let text = try? String(contentsOf: file, encoding: .utf8), let value = Int(text),
           (1...1024).contains(value) { limit = value }
        else { limit = NLEProxyCache.defaultLimit }
    }

    func setLimit(_ value: Int) {
        guard activity == nil, (1...1024).contains(value) else { return }
        do {
            try FileManager.default.createDirectory(at: preference.deletingLastPathComponent(), withIntermediateDirectories: true)
            try String(value).write(to: preference, atomically: true, encoding: .utf8)
            limit = value
        } catch { message = error.localizedDescription }
    }

    func refresh() async {
        do { stats = try await cache.stats() }
        catch { message = error.localizedDescription }
    }

    @Published var automatic = UserDefaults.standard.bool(forKey: "autoEditProxies") {
        didSet { UserDefaults.standard.set(automatic, forKey: "autoEditProxies") }
    }
    private weak var pending: SequenceEditor?

    func missing(_ model: SequenceEditor) -> [NLESource] {
        let active = model.used
        let online = model.project.sources.filter {
            $0.audioOnly != true && $0.isStill != true && !model.offline.contains($0.id)
                && !$0.presentationTimes.isEmpty && !$0.variants.contains {
                    $0.kind == .proxy && FileManager.default.fileExists(atPath: $0.url.path)
                }
        }
        return online.filter { active.contains($0.id) } + online.filter { !active.contains($0.id) }
    }

    /// Opt-in, editor-only. Do not retry failed/cancelled or undone jobs in a loop.
    func consider(_ model: SequenceEditor) {
        guard !model.sequence.settings.isHLG, model.project.autoProxies ?? automatic, !model.closed else { return }
        guard activity == nil else { pending = model; return }
        let tried = model.autoProxyAttempts
        generate(missing(model).filter { !tried.contains($0.id) }, model: model)
    }

    private func finish() {
        activity = nil
        progress = nil
        task = nil
        if let model = pending {
            pending = nil
            consider(model)
        }
    }

    func generate(_ inputs: [NLESource], model: SequenceEditor) {
        guard activity == nil, !inputs.isEmpty, !model.closed else { return }
        model.autoProxyAttempts.formUnion(inputs.map(\.id))
        activity = "Preparing proxies…"
        progress = 0
        message = ""
        let budget = Int64(limit) << 30
        task = Task(priority: .utility) { [weak model] in
            defer { finish() }
            var completed = [UUID: (NLESource, NLEVariant)]()
            var failure: String?
            for (index, source) in inputs.enumerated() {
                guard !Task.isCancelled, model?.closed == false else { break }
                activity = "Proxy \(index+1) of \(inputs.count) · \(source.url.lastPathComponent)"
                do {
                    let copy = try await cache.generate(source, limit: budget) { [self] value in
                        await setProgress((Double(index) + value) / Double(inputs.count))
                    }
                    completed[source.id] = (source, copy)
                } catch is CancellationError { break }
                catch NLEProxyCache.Failure.quota { failure = NLEProxyCache.Failure.quota.localizedDescription; break }
                catch NLEProxyCache.Failure.space { failure = NLEProxyCache.Failure.space.localizedDescription; break }
                catch { failure = error.localizedDescription }
            }
            await refresh()
            activity = "Waiting to link verified proxies…"
            do {
                while let model, !model.closed && (model.busy != nil || model.player.playing) {
                    try await Task.sleep(for: .milliseconds(250))
                }
                try Task.checkCancellation()
                guard let model, !model.closed else { return }
                var next = model.project
                var count = 0
                for index in next.sources.indices {
                    guard let (input, copy) = completed[next.sources[index].id],
                          next.sources[index] == input else { continue }
                    next.sources[index].variants.removeAll {
                        $0.kind == .proxy && $0.url.deletingLastPathComponent() == copy.url.deletingLastPathComponent()
                    }
                    next.sources[index].variants.append(copy)
                    count += 1
                }
                if count > 0 { try model.commit(next) }
                message = "Linked \(count) of \(inputs.count) proxies. " + (failure ?? (count == inputs.count
                    ? "Save the project to keep these links." : "Some sources changed."))
                model.notice = message
            } catch is CancellationError { message = "Cancelled. Unlinked copies can be cleared." }
            catch { message = error.localizedDescription }
        }
    }

    func relink(_ model: SequenceEditor) {
        guard activity == nil, model.busy == nil, !model.closed else { return }
        let sources = model.project.sources.filter { model.offline.contains($0.id) }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Verify Folder"
        panel.message = "Search this folder and its subfolders. Only unique matches by name and SHA-256 will be linked. Ambiguous files stay offline."
        guard !sources.isEmpty, panel.runModal() == .OK, let url = panel.url else { return }
        activity = "Verifying originals…"
        message = ""
        task = Task(priority: .utility) { [weak model] in
            defer { finish() }
            do {
                let found = try await NLEFolderRelink.scan(sources, under: url)
                try Task.checkCancellation()
                guard let model, !model.closed, model.busy == nil else {
                    message = "Project busy or closed. No files linked."
                    return
                }
                var next = model.project
                let before = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
                var linked = 0
                for i in next.sources.indices {
                    let old = next.sources[i]
                    if let replacement = found.replacements[old.id], old == before[old.id], model.offline.contains(old.id) {
                        next.sources[i] = replacement
                        linked += 1
                    }
                }
                if linked > 0 { try model.commit(next) }
                message = "Relinked \(linked) of \(sources.count). Ambiguous \(found.ambiguous) · unreadable \(found.inaccessible)."
                model.notice = message
            } catch is CancellationError { message = "Search cancelled. No files linked." }
            catch { message = error.localizedDescription }
        }
    }

    private func setProgress(_ value: Double) { progress = value }
    func cancel() { task?.cancel() }

    func clear() {
        guard activity == nil else { return }
        activity = "Checking unused proxies…"
        message = ""
        task = Task(priority: .utility) {
            defer { finish() }
            do {
                let count = try await cache.clear {
                    (NLEExportJob.activeSources() + NLEExportQueue.activeSources()).map(\.url)
                }
                message = "Removed \(count) unused proxies."
            } catch is CancellationError { message = "Cleanup stopped. Already cleared proxies can be regenerated." }
            catch { message = error.localizedDescription }
            await refresh()
        }
    }
}

struct SequenceProxyView: View {
    @ObservedObject var model: SequenceEditor
    @ObservedObject private var worker = SequenceProxyController.shared
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var clear = false

    private var sources: [NLESource] {
        model.project.sources.filter { $0.isStill != true && $0.audioOnly != true }
    }
    private var source: NLESource? { sources.first { $0.id == selected } }

    private func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .binary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Preview Proxies").font(.title2.bold())
            Text("Edit can use smaller H.264 pictures up to 960 px on the long edge. Audio uses the source. Final export needs the verified original or an explicitly selected repair.")
                .fixedSize(horizontal: false, vertical: true)
            if model.sequence.settings.isHLG {
                Text("HLG sequences use original pictures. Automatic proxy generation resumes in SDR sequences.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Use verified proxies in the timeline", isOn: Binding(get: { model.proxyEnabled }, set: {
                model.proxyEnabled = $0
                model.verify(at: model.player.position)
            }))
            Toggle(model.project.autoProxies == nil
                   ? "Automatically generate missing proxies when checking project media"
                   : "Automatically generate missing proxies for this project", isOn: Binding(
                get: { model.project.autoProxies ?? worker.automatic },
                set: { enabled in
                    if model.project.autoProxies == nil { worker.automatic = enabled }
                    else { model.update { doc, _ in doc.autoProxies = enabled } }
                    if enabled { model.proxyEnabled = true; model.verify(at: model.player.position) }
                }
            )).disabled(model.busy != nil || worker.activity != nil)
            HStack {
                Button("Generate Missing Proxies") { worker.generate(worker.missing(model), model: model) }
                    .disabled(sources.isEmpty)
                Button("Relink Offline Media by Folder…") { worker.relink(model) }
                    .disabled(model.offline.isEmpty)
            }.disabled(worker.activity != nil || model.busy != nil)
            List(sources, selection: $selected) { item in
                Row(source: item, offline: model.offline.contains(item.id), player: model.player)
                    .tag(item.id)
            }.frame(minHeight: 125)
            if let source {
                Text(source.url.path).font(.caption).lineLimit(1).truncationMode(.middle).help(source.url.path)
                HStack {
                    Button(source.variants.contains { $0.kind == .proxy } ? "Regenerate Proxy" : "Generate Proxy") {
                        worker.generate([source], model: model)
                    }
                    .disabled(worker.activity != nil || model.busy != nil || model.offline.contains(source.id))
                    Text("Estimated space \(bytes(NLEProxyCache.estimate(source)))").foregroundStyle(.secondary)
                }
            } else {
                Text("Choose a video source to generate a proxy.").foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Stepper("Proxy cache limit \(worker.limit) GiB",
                        value: Binding(get: { worker.limit }, set: worker.setLimit), in: 1...1024)
                    .disabled(worker.activity != nil)
                Spacer()
                Button("Clear Unused Proxies…") { clear = true }.disabled(worker.activity != nil)
            }
            if let stats = worker.stats {
                Text("\(stats.count) files · \(bytes(stats.bytes)) used · \(bytes(stats.free)) free · 1 GiB kept in reserve")
                    .font(.callout)
            }
            if let activity = worker.activity {
                HStack {
                    if let progress = worker.progress { ProgressView(value: progress).frame(width: 100) }
                    else { ProgressView().controlSize(.small) }
                    Text(activity).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Cancel") { worker.cancel() }
                }
                Text("Work continues after you close this panel.").font(.caption)
            }
            HStack {
                Text(worker.message).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(minWidth: 570, idealWidth: 610, minHeight: 530)
        .task {
            selected = sources.first { $0.id == model.selected?.sourceID }?.id ?? sources.first?.id
            await worker.refresh()
        }
        .confirmationDialog("Clear unused generated proxies in all projects?", isPresented: $clear) {
            Button("Clear Unused Proxies", role: .destructive) { worker.clear() }
        } message: {
            Text("Turn off proxy preview to release active copies. Other projects may return to originals until you regenerate. Files in use, missing originals and external proxies are protected.")
        }
    }

    private struct Row: View {
        let source: NLESource
        let offline: Bool
        @ObservedObject var player: NLEPlayback

        var body: some View {
            HStack {
                Text(source.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Spacer()
                if offline { Text("Checking or offline") }
                else if player.activeProxyIDs.contains(source.id) { Text("Proxy").bold() }
                else if source.variants.contains(where: { $0.kind == .proxy }) { Text("Original · proxy linked") }
                else { Text("Original") }
            }
        }
    }
}
