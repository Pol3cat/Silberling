import Foundation

struct TagSet {
    var title = "", artist = "", album = "", albumArtist = "", year = "", genre = "", isrc = "", catalog = ""
    var track = 0, trackCount = 0, disc = 1, discCount = 1
    var compilation = false
    var cueSheet = ""
    var cover: Data?
    var musicBrainzRelease = ""
}

enum ImageKind {
    case jpeg, png
    init?(_ d: Data) {
        let b = [UInt8](d.prefix(4))
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { self = .jpeg }
        else if b == [0x89, 0x50, 0x4E, 0x47] { self = .png }
        else { return nil }
    }
    var mime: String { self == .jpeg ? "image/jpeg" : "image/png" }
    var fileExtension: String { self == .jpeg ? "jpg" : "png" }
}

extension Data {
    mutating func be16(_ v: Int) { append(contentsOf: [UInt8(v >> 8 & 255), UInt8(v & 255)]) }
    mutating func be32(_ v: Int) { be16(v >> 16 & 0xFFFF); be16(v & 0xFFFF) }
    mutating func le16(_ v: Int) { append(contentsOf: [UInt8(v & 255), UInt8(v >> 8 & 255)]) }
    mutating func le32(_ v: Int) { le16(v & 0xFFFF); le16(v >> 16 & 0xFFFF) }
}

// MARK: FLAC

enum FLACFile {
    static func write(pcm: Data, tags: TagSet, to url: URL) throws {
        let meta = metadata(tags)
        let rc = pcm.withUnsafeBytes { p in
            meta.withUnsafeBytes { m in
                sb_flac_write(url.path, p.bindMemory(to: UInt8.self).baseAddress, UInt64(pcm.count / sampleBytes),
                              m.bindMemory(to: UInt8.self).baseAddress, meta.count)
            }
        }
        guard rc == 0 else {
            throw RipError.file("FLAC-Datei konnte nicht geschrieben werden: \(String(cString: strerror(rc)))")
        }
    }

    static func metadata(_ t: TagSet) -> Data {
        var comments: [String] = []
        func add(_ k: String, _ v: String) { if !v.isEmpty { comments.append("\(k)=\(v)") } }
        add("TITLE", t.title); add("ARTIST", t.artist); add("ALBUM", t.album)
        add("ALBUMARTIST", t.albumArtist); add("DATE", t.year); add("GENRE", t.genre)
        if t.track > 0 { add("TRACKNUMBER", String(t.track)); add("TRACKTOTAL", String(t.trackCount)) }
        add("DISCNUMBER", String(t.disc)); add("DISCTOTAL", String(t.discCount))
        if t.compilation { add("COMPILATION", "1") }
        add("ISRC", t.isrc); add("BARCODE", t.catalog)
        add("MUSICBRAINZ_ALBUMID", t.musicBrainzRelease); add("CUESHEET", t.cueSheet)

        var vc = Data()
        let vendor = Data("Silberling 1.0".utf8)
        vc.le32(vendor.count); vc.append(vendor)
        vc.le32(comments.count)
        for c in comments { let d = Data(c.utf8); vc.le32(d.count); vc.append(d) }

        var out = Data()
        func block(_ type: UInt8, _ body: Data, last: Bool = false) {
            out.append(type | (last ? 0x80 : 0))
            out.append(contentsOf: [UInt8(body.count >> 16 & 255), UInt8(body.count >> 8 & 255), UInt8(body.count & 255)])
            out.append(body)
        }
        block(4, vc)
        if let cover = t.cover, let kind = ImageKind(cover), cover.count < 0xFF_0000 {
            var p = Data()
            p.be32(3)
            p.be32(kind.mime.utf8.count); p.append(Data(kind.mime.utf8))
            p.be32(0)
            p.be32(0); p.be32(0); p.be32(24); p.be32(0)
            p.be32(cover.count); p.append(cover)
            block(6, p)
        }
        block(1, Data(count: 4096), last: true)
        return out
    }
}

// MARK: ID3 (für MP3, WAV, AIFF)

enum ID3 {
    static func tag(_ t: TagSet) -> Data {
        var frames = Data()
        func frame(_ id: String, _ body: Data) {
            frames.append(Data(id.utf8)); frames.be32(body.count); frames.be16(0); frames.append(body)
        }
        func utf16(_ s: String) -> Data {
            var d = Data([0xFF, 0xFE])
            for u in s.utf16 { d.le16(Int(u)) }
            return d
        }
        func text(_ id: String, _ s: String) { if !s.isEmpty { frame(id, Data([1]) + utf16(s)) } }
        text("TIT2", t.title); text("TPE1", t.artist); text("TPE2", t.albumArtist); text("TALB", t.album)
        text("TYER", t.year); text("TCON", t.genre); text("TSRC", t.isrc)
        if t.track > 0 { text("TRCK", "\(t.track)/\(t.trackCount)") }
        text("TPOS", "\(t.disc)/\(t.discCount)")
        if t.compilation { text("TCMP", "1") }
        if let cover = t.cover, let kind = ImageKind(cover) {
            frame("APIC", Data([0]) + Data(kind.mime.utf8) + Data([0, 3, 0]) + cover)
        }
        var out = Data("ID3".utf8)
        out.append(contentsOf: [3, 0, 0])
        for shift in [21, 14, 7, 0] { out.append(UInt8(frames.count >> shift & 0x7F)) }
        return out + frames
    }
}

enum MP3File {
    static func write(pcm: Data, tags: TagSet, bitrate: Int, to url: URL) throws {
        let id3 = ID3.tag(tags)
        let rc = pcm.withUnsafeBytes { p in
            id3.withUnsafeBytes { t in
                sb_mp3_write(url.path, p.bindMemory(to: UInt8.self).baseAddress, UInt64(pcm.count / sampleBytes),
                             t.bindMemory(to: UInt8.self).baseAddress, id3.count, Int32(bitrate))
            }
        }
        if rc > 0 { throw RipError.file("MP3-Datei konnte nicht geschrieben werden: \(String(cString: strerror(rc)))") }
        if rc < 0 { throw RipError.encoder("Der MP3-Encoder meldet Fehler \(rc).") }
    }
}

// MARK: WAV und AIFF

enum PCMFile {
    static func writeWAV(pcm: Data, tags: TagSet?, to url: URL) throws {
        var tail = Data()
        if let tags {
            let id3 = ID3.tag(tags)
            tail.append(Data("id3 ".utf8)); tail.le32(id3.count); tail.append(id3)
            if id3.count % 2 == 1 { tail.append(0) }
        }
        var head = Data("RIFF".utf8)
        head.le32(36 + pcm.count + tail.count)
        head.append(Data("WAVEfmt ".utf8)); head.le32(16)
        head.le16(1); head.le16(2); head.le32(44100); head.le32(176400); head.le16(4); head.le16(16)
        head.append(Data("data".utf8)); head.le32(pcm.count)
        try write([head, pcm, tail], to: url)
    }

    static func writeAIFF(pcm: Data, tags: TagSet, to url: URL) throws {
        var swapped = pcm
        swapped.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt16.self)
            for i in p.indices { p[i] = p[i].byteSwapped }
        }
        let id3 = ID3.tag(tags)
        var tail = Data("ID3 ".utf8)
        tail.be32(id3.count); tail.append(id3)
        if id3.count % 2 == 1 { tail.append(0) }
        var head = Data("FORM".utf8)
        head.be32(4 + 26 + 16 + pcm.count + tail.count)
        head.append(Data("AIFFCOMM".utf8)); head.be32(18)
        head.be16(2); head.be32(pcm.count / 4); head.be16(16)
        head.append(contentsOf: [0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0])      // 44100 als 80-Bit-Zahl
        head.append(Data("SSND".utf8)); head.be32(8 + pcm.count); head.be32(0); head.be32(0)
        try write([head, swapped, tail], to: url)
    }

    static func write(_ parts: [Data], to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw RipError.file("Datei konnte nicht angelegt werden: \(url.lastPathComponent)")
        }
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        for p in parts { try h.write(contentsOf: p) }
    }
}

// MARK: MP4-Tags (ALAC, AAC)

enum MP4Tagger {
    private struct Box { var type: String; var start: Int; var header: Int; var end: Int }

    static func write(_ tags: TagSet, to url: URL) throws {
        let input = try Data(contentsOf: url)
        guard let output = apply(tags, to: input) else {
            throw RipError.file("Titeldaten konnten nicht in \(url.lastPathComponent) geschrieben werden.")
        }
        try output.write(to: url, options: .atomic)
    }

    static func apply(_ tags: TagSet, to file: Data) -> Data? {
        let b = [UInt8](file)
        guard let top = boxes(b, 0, b.count), let moov = top.first(where: { $0.type == "moov" }),
              let children = boxes(b, moov.start + moov.header, moov.end) else { return nil }

        var kept: [UInt8] = []                          // vorhandene, nicht ersetzte Einträge der Tag-Liste
        var udtaRest: [UInt8] = []
        var body: [UInt8] = []
        let items = ilst(tags)
        for c in children {
            guard c.type == "udta" else { body += b[c.start..<c.end]; continue }
            for u in boxes(b, c.start + c.header, c.end) ?? [] {
                guard u.type == "meta" else { udtaRest += b[u.start..<u.end]; continue }
                for m in boxes(b, u.start + u.header + 4, u.end) ?? [] where m.type == "ilst" {
                    for i in boxes(b, m.start + m.header, m.end) ?? [] where items[i.type] == nil {
                        kept += b[i.start..<i.end]
                    }
                }
            }
        }
        let hdlr = box("hdlr", [0, 0, 0, 0, 0, 0, 0, 0] + Array("mdirappl".utf8) + [UInt8](repeating: 0, count: 9))
        let list = box("ilst", items.sorted { $0.key < $1.key }.flatMap { box($0.key, $0.value) } + kept)
        body += box("udta", udtaRest + box("meta", [0, 0, 0, 0] + hdlr + list))
        var newMoov = box("moov", body)

        let delta = newMoov.count - (moov.end - moov.start)
        shiftOffsets(&newMoov, 0, newMoov.count, after: moov.start, by: delta)
        return Data(b[0..<moov.start]) + Data(newMoov) + Data(b[moov.end...])
    }

    private static func u32(_ b: [UInt8], _ i: Int) -> Int {
        Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
    }

    private static func boxes(_ b: [UInt8], _ from: Int, _ to: Int) -> [Box]? {
        var list: [Box] = []
        var i = from
        while i + 8 <= to {
            var size = u32(b, i), header = 8
            if size == 0 { size = to - i }
            if size == 1 {
                guard i + 16 <= to else { return nil }
                size = u32(b, i + 8) << 32 | u32(b, i + 12)
                header = 16
            }
            guard size >= header, size <= to - i else { return i + 8 > to - 8 ? list : nil }
            list.append(Box(type: String(String.UnicodeScalarView(b[(i + 4)..<(i + 8)].map { Unicode.Scalar($0) })), start: i, header: header, end: i + size))
            i += size
        }
        return list
    }

    private static func box(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let n = body.count + 8
        return [UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)]
            + type.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) } + body
    }

    private static func shiftOffsets(_ b: inout [UInt8], _ from: Int, _ to: Int, after: Int, by delta: Int) {
        for x in boxes(b, from, to) ?? [] {
            switch x.type {
            case "moov", "trak", "mdia", "minf", "stbl":
                shiftOffsets(&b, x.start + x.header, x.end, after: after, by: delta)
            case "stco", "co64":
                let wide = x.type == "co64"
                let count = u32(b, x.start + 12), step = wide ? 8 : 4
                for k in 0..<count {
                    let p = x.start + 16 + k * step
                    guard p + step <= x.end else { break }
                    var v = wide ? u32(b, p) << 32 | u32(b, p + 4) : u32(b, p)
                    if v > after { v += delta }
                    for j in 0..<step { b[p + j] = UInt8(v >> (8 * (step - 1 - j)) & 255) }
                }
            default: break
            }
        }
    }

    private static func ilst(_ t: TagSet) -> [String: [UInt8]] {
        var items: [String: [UInt8]] = [:]
        func add(_ key: String, _ type: UInt8, _ value: [UInt8]) {
            items[key] = box("data", [0, 0, 0, type, 0, 0, 0, 0] + value)
        }
        func text(_ key: String, _ s: String) { if !s.isEmpty { add(key, 1, Array(s.utf8)) } }
        text("©nam", t.title); text("©ART", t.artist); text("aART", t.albumArtist)
        text("©alb", t.album); text("©day", t.year); text("©gen", t.genre)
        func pair(_ a: Int, _ b: Int) -> [UInt8] { [0, 0, 0, UInt8(clamping: a), 0, UInt8(clamping: b)] }
        if t.track > 0 { add("trkn", 0, pair(t.track, t.trackCount) + [0, 0]) }
        add("disk", 0, pair(t.disc, t.discCount))
        if t.compilation { add("cpil", 21, [1]) }
        if let c = t.cover, let kind = ImageKind(c) { add("covr", kind == .jpeg ? 13 : 14, [UInt8](c)) }
        return items
    }
}
