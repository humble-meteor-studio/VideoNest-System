// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

// AAF Stored Format v1.0.1 over MS-CFB v3. Only baseline objects and
// external mono WAVs. No third-party SDK, runtime or media in this file.
private func le<T: FixedWidthInteger>(_ x: T) -> Data {
    withUnsafeBytes(of: x.littleEndian) { Data($0) }
}
private func wide(_ text: String) -> Data {
    text.data(using: .utf16LittleEndian)! + Data([0,0])
}
private func guid(_ literal: String) -> Data {
    let bytes = withUnsafeBytes(of: UUID(uuidString: literal)!.uuid) { Array($0) }
    return Data([3,2,1,0,5,4,7,6,8,9,10,11,12,13,14,15].map { bytes[$0] })
}

private final class CompoundEntry {
    static let free = UInt32.max, end = UInt32.max - 1
    var name: String
    let cls: Data
    var bytes: Data?
    var children = [CompoundEntry]()
    var left = free, right = free, first = free
    var black = true
    var sector: UInt32 = 0

    init(_ name: String, _ cls: Data, stream: Data? = nil) {
        self.name = name
        self.cls = cls
        self.bytes = stream
    }
    func stream(_ name: String, _ value: Data) {
        children.append(CompoundEntry(name, Data(count: 16), stream: value))
    }

    // Only generated ASCII storage names. CFB orders by UTF-16 length
    // first. Median splitting gives heights differing by at most one.
    private func flatten(_ list: inout [CompoundEntry]) {
        guard !children.isEmpty else { return }
        children.sort { ($0.name.utf16.count, $0.name.uppercased()) < ($1.name.utf16.count, $1.name.uppercased()) }
        let offset = list.count
        list.append(contentsOf: children)
        func tree(_ range: Range<Int>, depth: Int) -> UInt32 {
            if range.isEmpty { return Self.free }
            let mid = range.lowerBound + range.count/2
            let child = children[mid]
            child.black = depth == 0 || (1 << (depth + 1)) <= children.count
            child.left = tree(range.lowerBound..<mid, depth: depth+1)
            child.right = tree(mid+1..<range.upperBound, depth: depth+1)
            return UInt32(offset + mid)
        }
        first = tree(children.indices, depth: 0)
        for child in children { child.flatten(&list) }
    }

    func encoded() throws -> Data {
        var list = [self]
        flatten(&list)
        var mini = Data(), body = Data()
        var miniFat = [UInt32](), fat = [UInt32]()
        func append(_ bytes: Data, size: Int, to buffer: inout Data, table: inout [UInt32]) -> UInt32 {
            if bytes.isEmpty { return Self.end }
            let start = UInt32(table.count)
            buffer.append(bytes)
            buffer.append(Data(count: (size - bytes.count % size) % size))
            for _ in 0..<((bytes.count+size-1)/size) { table.append(UInt32(table.count+1)) }
            table[table.count-1] = Self.end
            return start
        }
        for item in list {
            guard let data = item.bytes else { continue }
            if data.count < 4096 {
                item.sector = append(data, size: 64, to: &mini, table: &miniFat)
            } else {
                item.sector = append(data, size: 512, to: &body, table: &fat)
            }
        }
        sector = append(mini, size: 512, to: &body, table: &fat)
        func tableBytes(_ words: [UInt32]) -> Data {
            var out = Data()
            for word in words { out += le(word) }
            out += Data(repeating: 255, count: (512-out.count%512)%512)
            return out
        }
        let indexes = tableBytes(miniFat)
        let firstMini = append(indexes, size: 512, to: &body, table: &fat)
        var directory = Data()
        for item in list {
            let label = wide(item.name)
            guard label.count <= 64 else { throw SequenceExchange.Issue("AAF storage name too long.") }
            directory += label + Data(count: 64-label.count) + le(UInt16(label.count))
            directory.append(item === self ? 5 : item.bytes == nil ? 1 : 2)
            directory.append(item.black ? 1 : 0)
            directory += le(item.left) + le(item.right) + le(item.first)
            directory += item.cls + Data(count: 20) + le(item.sector)
            directory += le(UInt64(item === self ? mini.count : item.bytes?.count ?? 0))
        }
        let firstDir = append(directory, size: 512, to: &body, table: &fat)
        // Each FAT sector consumes one of its own 128 entries.
        let firstFat = fat.count, count = (fat.count+126)/127
        guard count <= 109 else { throw SequenceExchange.Issue("Too many AAF cuts. Export fewer tracks.") }
        fat += Array(repeating: 0xfffffffd, count: count)
        var header = Data([0xd0,0xcf,0x11,0xe0,0xa1,0xb1,0x1a,0xe1])
        header += guid("42464141-000d-4d4f-060e-2b34010101ff")
        for value: UInt16 in [0x3e,3,0xfffe,9,6] { header += le(value) }
        header += Data(count: 10)
        for value: UInt32 in [UInt32(count),firstDir,0,4096,firstMini,UInt32(indexes.count/512),Self.end,0] {
            header += le(value)
        }
        for i in 0..<109 { header += le(i<count ? UInt32(firstFat+i) : Self.free) }
        return header + body + tableBytes(fat)
    }
}

private final class AAFObject {
    let node: CompoundEntry
    var properties = [(UInt16,UInt16,Data)]()

    init(_ kind: Int) {
        let cls = String(format: "0d010101-0101-%02x00-060e-2b3402060101",kind)
        node = CompoundEntry("", guid(cls))
    }
    init(_ cls: String) { node = CompoundEntry("",guid(cls)) }

    func set(_ id: UInt16, _ bytes: Data, form: UInt16 = 0x82) {
        properties.append((id,form,bytes))
    }
    func add(_ id: UInt16, _ name: String, _ object: AAFObject) throws {
        set(id, wide(name), form: 0x22)
        node.children.append(try object.storage(name))
    }
    func collection(_ id: UInt16, _ name: String, _ items: [AAFObject], key: UInt16? = nil) throws {
        set(id,wide(name),form: key == nil ? 0x32 : 0x3a)
        let n = UInt32(items.count)
        var index = le(n) + le(n) + le(UInt32.max)
        if let key { index += le(key) + Data([key == 0x4401 ? 32 : 16]) }
        for (i,item) in items.enumerated() {
            index += le(UInt32(i))
            if let key {
                guard let ident = item.properties.first(where: { $0.0 == key }) else {
                    throw SequenceExchange.Issue("Missing AAF reference.")
                }
                index += le(UInt32(1)) + ident.2
            }
            node.children.append(try item.storage(name + "{" + String(i,radix:16) + "}"))
        }
        node.stream(name+" index",index)
    }
    func storage(_ name: String) throws -> CompoundEntry {
        node.name = name
        var index = Data([0x4c,0x20]) + le(UInt16(properties.count))
        var values = Data()
        for (pid,form,value) in properties.sorted(by: { $0.0 < $1.0 }) {
            guard let length = UInt16(exactly: value.count) else { throw SequenceExchange.Issue("AAF field too long.") }
            index += le(pid) + le(form) + le(length)
            values += value
        }
        node.stream("properties",index+values)
        return node
    }
}

enum StudioAAFStorage {
    struct Region: Sendable {
        let start: Int64
        let end: Int64
        var gap: Bool
        var mediaStart: Int64?
        var head: Int64 = 0
        var tail: Int64 = 0
    }
    struct Lane: Sendable {
        let title: String
        let file: String
        let regions: [Region]
        var fileLength: Int64?
        var waveHeader: Data?
    }

    static func encode(name: String, lanes: [Lane], summary: Data, length: Int64) throws -> Data {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT:0)!
        let now = calendar.dateComponents([.year,.month,.day,.hour,.minute,.second],from:Date())
        let stamp = le(UInt16(now.year!)) + Data([now.month!,now.day!,now.hour!,now.minute!,now.second!,0].map { UInt8($0) })
        let rate = le(UInt32(48_000)) + le(UInt32(1))
        let soundID = guid("01030202-0200-0000-060e-2b3404010101")
        let ref = le(UInt16(0)) + le(UInt16(0x1b01)) + Data([16]) + soundID
        func newID() -> Data {
            Data([6,10,43,52,1,1,1,5,1,1,15,32,19,0,0,0]) + guid(UUID().uuidString)
        }
        func mob(_ kind: Int, _ id: Data, _ label: String) -> AAFObject {
            let m = AAFObject(kind)
            m.set(0x4401,id)
            m.set(0x4402,wide(label))
            m.set(0x4404,stamp)
            m.set(0x4405,stamp)
            return m
        }
        func component(_ kind: Int, _ count: Int64) -> AAFObject {
            let c = AAFObject(kind)
            c.set(0x0201,ref,form: 2)
            c.set(0x0202,le(count))
            return c
        }
        func clip(_ id: Data?, _ start: Int64, _ count: Int64) -> AAFObject {
            let c = component(0x11,count)
            c.set(0x1101,id ?? Data(count:32))
            c.set(0x1102,le(UInt32(id == nil ? 0 : 1)))
            c.set(0x1201,le(start))
            return c
        }
        func slot(_ id: Int, _ label: String, _ segment: AAFObject) throws -> AAFObject {
            let s = AAFObject(0x3b)
            s.set(0x4801,le(UInt32(id)))
            s.set(0x4802,wide(label))
            try s.add(0x4803,"Segment-4803",segment)
            s.set(0x4804,le(UInt32(id)))
            s.set(0x4b01,rate)
            s.set(0x4b02,le(Int64(0)))
            return s
        }

        let composition = mob(0x35,newID(),name)
        var mobs = [composition], slots = [AAFObject]()
        for (i,lane) in lanes.enumerated() {
            try Task.checkCancellation()
            let reel = lane.fileLength ?? length
            let sourceID = newID(), masterID = newID()
            let locator = AAFObject(0x32)
            locator.set(0x4001,wide(lane.file))
            let wave = AAFObject(0x2c)
            try wave.collection(0x2f01,"Locator-2f01",[locator])
            wave.set(0x3001,rate)
            wave.set(0x3002,le(reel))
            wave.set(0x3801,lane.waveHeader ?? summary)
            let source = mob(0x37,sourceID,lane.file)
            try source.add(0x4701,"Essence-4701",wave)
            try source.collection(0x4403,"Slots-4403",[slot(1,lane.title,clip(nil,0,reel))])
            let master = mob(0x36,masterID,lane.title)
            try master.collection(0x4403,"Slots-4403",[slot(1,lane.title,clip(sourceID,0,reel))])
            mobs += [master,source]
            let seq = component(0x0f,length)
            let edits = lane.regions.map { r in
                r.gap ? component(0x09,r.end-r.start) : clip(masterID,r.mediaStart ?? r.start,r.end-r.start)
            }
            try seq.collection(0x1001,"Components-1001",edits)
            slots.append(try slot(i+1,lane.title,seq))
        }
        try composition.collection(0x4403,"Slots-4403",slots)
        let storage = AAFObject(0x18)
        try storage.collection(0x1901,"Mobs-1901",mobs,key:0x4401)
        let sound = AAFObject(0x1b)
        sound.set(0x1b01,soundID)
        sound.set(0x1b02,wide("DataDef_Sound"))
        let dictionary = AAFObject(0x22)
        try dictionary.collection(0x2605,"DataDefinitions-2605",[sound],key:0x1b01)
        let ident = AAFObject(0x30)
        ident.set(0x3c01,wide("Humble Meteor Studio"))
        ident.set(0x3c02,wide("VideoNest"))
        ident.set(0x3c04,wide(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "10.2.0"))
        ident.set(0x3c05,guid("92547146-2af0-46d3-aef9-9da6335efa96"))
        ident.set(0x3c06,stamp)
        ident.set(0x3c09,guid(UUID().uuidString))
        let header = AAFObject(0x2f)
        header.set(0x3b01,le(UInt16(0x4949)))
        header.set(0x3b02,stamp)
        try header.add(0x3b03,"Content-3b03",storage)
        try header.add(0x3b04,"Dictionary-3b04",dictionary)
        header.set(0x3b05,Data([1,2]))
        try header.collection(0x3b06,"Identification-3b06",[ident])
        header.set(0x3b07,le(UInt32(1)))
        let root = AAFObject("b3b398a5-1c90-11d4-8053-080036210804")
        let meta = AAFObject("0d010101-0225-0000-060e-2b3402060101")
        // An empty set still needs a CFB index. No vendor extensions.
        try meta.collection(3,"ClassDefinitions-3",[],key:5)
        try meta.collection(4,"TypeDefinitions-4",[],key:5)
        try root.add(1,"MetaDictionary-1",meta)
        try root.add(2,"Header-2",header)
        var paths = Data([0x4c]) + le(UInt16(1)) + le(UInt32(4))
        for pid: UInt16 in [2,0x3b04,0x2605,0] { paths += le(pid) }
        root.node.stream("referenced properties",paths)
        return try root.storage("Root Entry").encoded()
    }
}
