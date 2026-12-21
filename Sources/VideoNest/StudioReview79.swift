// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import CryptoKit
import UniformTypeIdentifiers

/// The client receives a flattened movie and a self-contained offline page.
/// The editable ledger stays in the editor's profile, separate from project media.
struct StudioReview79: Sendable {
    typealias Issue = SequenceExchange.Issue
    struct Note: Codable, Identifiable, Equatable, Sendable {
        var id = UUID()
        let ms: Int64
        let author: String
        let text: String
        var resolved: Bool? = nil
    }
    struct Packet: Codable, Sendable {
        let version: UUID
        let notes: [Note]
    }
    struct Cut: Identifiable, Codable, Sendable {
        var id = UUID()
        let name: String
        let digest: Data
        let duration: Int64
        var notes = [Note]()
        var lastMS: Int64 { (duration-1)/(NLETime.scale/1000) }
        func validate() throws {
            guard duration > 0, duration <= SequenceExchange.day, digest.count == 32,
                  !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  name.utf8.count <= 256, notes.count <= 5000,
                  Set(notes.map(\.id)).count == notes.count,
                  notes.allSatisfy({ $0.ms >= 0 && $0.ms <= lastMS && $0.author.utf8.count <= 256 &&
                      !$0.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && $0.text.utf8.count <= 8000 })
            else { throw Issue("Check the version name, comment size and times. Use a film up to 24 hours.") }
        }
        mutating func merge(_ packet: Packet) throws {
            guard packet.version == id else { throw Issue("These comments belong to another review. Select the matching version first.") }
            var next = self
            var existing = Dictionary(uniqueKeysWithValues:notes.map{($0.id,$0)})
            for var comment in packet.notes {
                if let old = existing[comment.id] {
                    guard old.text == comment.text && old.ms == comment.ms && old.author == comment.author else {
                        throw Issue("A comment ID has conflicting content. No changes were made.")
                    }
                    continue
                }
                comment.resolved = nil
                existing[comment.id] = comment
                next.notes.append(comment)
            }
            try next.validate()
            next.notes.sort { $0.ms < $1.ms }
            self = next
        }
    }

    private(set) var versions = [Cut]()
    private var revision: NLERevision?
    let url: URL

    init(directory: URL, project: UUID, sequence: UUID) {
        url = directory.appendingPathComponent("Client Reviews").appendingPathComponent(project.uuidString+"-"+sequence.uuidString)
            .appendingPathComponent("Feedback.vnindex")
    }
    private func prepare() throws {
        for folder in [url.deletingLastPathComponent().deletingLastPathComponent(),url.deletingLastPathComponent()] {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            var info = stat()
            guard lstat(folder.path,&info)==0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFDIR,
                  info.st_mode & 0o077 == 0 else { throw NLEDocument.Failure.privateFolder }
        }
    }
    private func token(_ bytes: Data, _ stamp: NLERevisionFile.Stamp) -> NLERevision {
        NLERevision(id:UUID(),url:url,projectID:UUID(),isDraft:false,previousID:nil,stamp:stamp,checksum:Data(SHA256.hash(data:bytes)))
    }
    @concurrent func load() async throws -> Self {
        try prepare()
        var info = stat()
        guard lstat(url.path,&info) == 0 else {
            guard errno == ENOENT else { throw NLEDocument.Failure.conflict }
            return self
        }
        let (bytes,stamp) = try NLERevisionFile(url,index:true).read(limit:16*1024*1024)
        guard bytes.suffix(32).elementsEqual(SHA256.hash(data:bytes.dropLast(32))) else { throw NLEDocument.Failure.invalid }
        var copy = self
        copy.versions = try JSONDecoder().decode([Cut].self,from:bytes.dropLast(32))
        guard Set(copy.versions.map(\.id)).count == copy.versions.count else { throw NLEDocument.Failure.invalid }
        for cut in copy.versions { try cut.validate() }
        copy.revision = token(bytes,stamp)
        return copy
    }
    @concurrent func save(_ cut: Cut) async throws -> Self {
        try cut.validate()
        var copy = self
        if let index = versions.firstIndex(where: { $0.id == cut.id }) {
            copy.versions[index] = cut
        } else { copy.versions.insert(cut,at:0) }
        var bytes = try JSONEncoder().encode(copy.versions)
        bytes.append(contentsOf:SHA256.hash(data:bytes))
        guard bytes.count <= 16*1024*1024 else { throw NLEDocument.Failure.capacity }
        let file = try NLERevisionFile(url,writing:true,index:true)
        if let revision { _ = try file.verified(revision) }
        copy.revision = token(bytes,try file.publish(bytes,replacing:revision))
        return copy
    }
    struct Identity: Sendable {
        let digest: Data
        fileprivate let duration: Int64
        fileprivate var earlier = Set<Data>()

        func matches(_ cut: Cut) -> Bool {
            duration == cut.duration && (digest == cut.digest || earlier.contains(cut.digest))
        }
    }

    /// JSONEncoder encodes [AudioGroup: Double] as alternating array entries.
    /// sortedKeys cannot order the array. Keep the existing wire format and
    /// order the pairs explicitly without changing the saved project.
    private struct Sends: Encodable {
        let entries: [(AudioGroup, Double)]
        func encode(to encoder: Encoder) throws {
            var list = encoder.unkeyedContainer()
            for (group, gain) in entries {
                try list.encode(group)
                try list.encode(gain)
            }
        }
    }

    @concurrent static func signature(_ sequence: NLESequence, sources: [NLESource]) async throws -> Data {
        try await identity(sequence, sources: sources, reviews: []).digest
    }

    @concurrent static func identity(_ sequence: NLESequence, sources: [NLESource], reviews: [Cut]) async throws -> Identity {
        var value = sequence
        value.resumePosition = nil
        let groups = value.audioGroups
        value.audioGroups = nil
        let sends = (value.audioReturn?.sends ?? [:]).sorted { $0.key.rawValue < $1.key.rawValue }
        value.audioReturn?.sends = [:]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let encoded = try encoder.encode(value)
        var prefix = SHA256()
        var suffix = Data()
        if sends.isEmpty {
            prefix.update(data: encoded)
        } else {
            // Split once at the sole empty sends array. Preserve every other
            // encoded field and numeric representation byte for byte.
            let marker = Data(#""sends":[]"#.utf8)
            guard let span = encoded.range(of: marker),
                  encoded[span.upperBound...].range(of: marker) == nil else { throw NLEDocument.Failure.invalid }
            prefix.update(data: encoded[..<(span.upperBound - 2)])
            suffix = encoded[span.upperBound...]
        }
        let groupData = try encoder.encode(AudioGroup.allCases.map { groups?[$0] })
        let used = Set(value.tracks.flatMap(\.clips).map(\.sourceID))
        let references = sources.filter { used.contains($0.id) }.sorted { $0.id.uuidString < $1.id.uuidString }
            .map { Data(($0.fingerprint ?? $0.url.path).utf8) }
        func digest(_ order: [(AudioGroup, Double)]) throws -> Data {
            var result = prefix
            if !order.isEmpty { result.update(data: try encoder.encode(Sends(entries: order))) }
            result.update(data: suffix)
            result.update(data: groupData)
            for reference in references { result.update(data: reference) }
            return Data(result.finalize())
        }

        let primary = try digest(sends)
        let duration = sequence.duration
        var identity = Identity(digest: primary, duration: duration)
        // Build 79 could save any ordering of up to four sends. Match only
        // identities actually in this ledger, with exactly the same mix and
        // sources. Never rewrite a review ID or modify an old comments file.
        guard (2...4).contains(sends.count) else { return identity }
        var pending = Set(reviews.filter { $0.duration == duration && $0.digest != primary }.map(\.digest))
        func visit(_ order: [(AudioGroup, Double)], _ index: Int) throws {
            guard !pending.isEmpty else { return }
            try Task.checkCancellation()
            if index == order.count - 1 {
                let key = try digest(order)
                if pending.remove(key) != nil { identity.earlier.insert(key) }
                return
            }
            for i in index..<order.count {
                var next = order
                next.swapAt(i, index)
                try visit(next, index + 1)
            }
        }
        try visit(sends, 0)
        return identity
    }

    @concurrent static func incoming(_ url: URL) async throws -> Packet {
        let fd = open(url.path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK)
        guard fd >= 0 else { throw NLEDocument.Failure.invalid }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd,&st)==0,st.st_mode & S_IFMT == S_IFREG, st.st_size > 0, st.st_size <= 8*1024*1024,
              let data = try handle.read(upToCount:Int(st.st_size)+1), data.count == st.st_size else { throw Issue("Choose a review JSON file up to 8 MB.") }
        return try JSONDecoder().decode(Packet.self,from:data)
    }

    static func mode(_ settings: NLESettings) -> NLEExportOptions.Mode {
        if settings.isHLG { return .hevc }
        return settings.channels <= 2 && settings.sampleRate <= 48_000 ? .mp4 : .render
    }

    @concurrent static func render(_ cut: Cut, project: NLEProject, sequence: NLESequence, folder: URL) async throws -> URL {
        try cut.validate()
        guard cut.digest == (try await signature(sequence,sources:project.sources)),
              project.sequences.contains(sequence), cut.duration == sequence.duration else { throw Issue("The edit changed. Create another version.") }
        let fm = FileManager.default
        let target = folder.appendingPathComponent("Review-"+cut.id.uuidString.prefix(8),isDirectory:true)
        let temp = folder.appendingPathComponent(".review-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        var committed = false
        defer { if !committed { try? fm.removeItem(at:temp) } }
        let mode = Self.mode(sequence.settings)
        let name = "Review."+mode.fileExtension
        let job = try NLEExportJob(project:project,sequenceID:sequence.id,to:temp.appendingPathComponent(name),options:.init(mode:mode))
        try await job.start()
        _ = try await withTaskCancellationHandler(operation:{ try await job.wait() },onCancel:{ Task { await job.cancel() } })
        try Task.checkCancellation()
        try Data(page(cut,name).utf8).write(to:temp.appendingPathComponent("Review.html"),options:.withoutOverwriting)
        guard renamex_np(temp.path,target.path,UInt32(RENAME_EXCL)) == 0 else { throw Issue("Cannot create the review folder. Choose a new location.") }
        committed = true
        return target
    }

    static func page(_ cut: Cut, _ file: String) -> String {
        let name = cut.name.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;").replacingOccurrences(of:">",with:"&gt;")
        return """
        <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; media-src 'self' file:; base-uri 'none'; form-action 'none'">
        <title>VideoNest Review</title>
        <style>body{background:#121417;color:#f8f8f8;font:16px system-ui;margin:2em auto;width:min(94%,940px)}video{width:100%;max-height:56vh;background:black}small{color:#f8bb3f}button,input,textarea{font:inherit;padding:.6em;border-radius:8px;color:inherit;background:#262a30;border:1px solid #474c54}textarea{width:95%;margin:.6em 0}button{cursor:pointer}#save{background:#f8b32e;color:#07111c}p{overflow-wrap:anywhere;white-space:pre-wrap}</style>
        <small>VideoNest · Review · \(cut.id.uuidString.prefix(8))</small><h2>\(name)</h2>
        <video id="film" preload="metadata" controls playsinline src="\(file)"></video>
        <p id="missing" hidden>Keep the movie beside this page and try a compatible browser. HEVC and multichannel MOV may require Safari on a Mac.</p>
        <p>Pause or start writing to mark the current time. Save the comments file and send it back to the editor. Nothing is uploaded.</p>
        <input id="author" maxlength="60" placeholder="Your name"><br>
        <textarea id="note" maxlength="1500" placeholder="Comment on this frame"></textarea>
        <button id="add">Add comment</button> <button id="save" disabled>Save comments</button><div id="rows"></div>
        <script>
        const el=id=>document.getElementById(id), v=el('film'), n=el('note'), notes=[], version='\(cut.id.uuidString)';
        let dirty=false, at=0;
        v.addEventListener('error',()=>{el('missing').hidden=false});if(v.error)el('missing').hidden=false;
        function mark(){v.pause();at=Math.min(\(cut.lastMS),Math.round(v.currentTime*1000));el('add').textContent='Add at '+(at/1000).toFixed(3)+' s'}
        n.onfocus=()=>{if(!n.value)mark()};
        el('add').onclick=()=>{
          if(!v.duration){el('missing').hidden=false;return}
          if(notes.length>=1000){alert('Save these comments, then reload to start a new list.');return}
          if(!n.value.trim())return;
          const item={id:crypto.randomUUID(),ms:at,author:el('author').value.trim(),text:n.value.trim()};
          notes.push(item);dirty=true;n.value='';el('save').disabled=false;
          const row=document.createElement('p'), jump=document.createElement('button');
          jump.textContent=(at/1000).toFixed(3)+' s';jump.onclick=()=>{v.pause();v.currentTime=item.ms/1000};
          row.append(jump,document.createTextNode('  '+item.author+' · '+item.text));el('rows').append(row)
        };
        el('save').onclick=()=>{const a=document.createElement('a');a.href=URL.createObjectURL(new Blob([JSON.stringify({version,notes})],{type:'application/json'}));a.download='Comments-'+version.slice(0,8)+'.json';a.click();dirty=false;setTimeout(()=>URL.revokeObjectURL(a.href),30000)};
        window.onbeforeunload=e=>{if(dirty||n.value){e.preventDefault();e.returnValue=true}};
        </script></html>
        """
    }
}
