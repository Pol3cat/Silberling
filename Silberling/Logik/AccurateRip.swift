import Foundation

/// Einträge der AccurateRip-Datenbank zu einer CD.
struct AccurateRipData {
    struct Entry { var confidence: Int; var crc: UInt32 }
    var tracks: [[Entry]]                     // Index = Audiotitel (0-basiert)

    init(tracks: [[Entry]]) { self.tracks = tracks }

    init?(data: Data, toc: DiscTOC) {
        let b = [UInt8](data)
        func le(_ i: Int) -> UInt32 {
            UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
        }
        let count = toc.audioTracks.count
        let ids = toc.accurateRipIDs
        tracks = Array(repeating: [], count: count)
        var i = 0
        while i + 13 <= b.count {
            let n = Int(b[i])
            guard n > 0, i + 13 + 9 * n <= b.count else { break }
            if n == count, le(i + 1) == ids.0, le(i + 5) == ids.1, le(i + 9) == toc.cddbID {
                for t in 0..<n {
                    let p = i + 13 + 9 * t
                    let crc = le(p + 1)
                    if crc != 0 { tracks[t].append(Entry(confidence: Int(b[p]), crc: crc)) }
                }
            }
            i += 13 + 9 * n
        }
        if tracks.allSatisfy(\.isEmpty) { return nil }
    }

    enum Result: Equatable {
        case match(confidence: Int, version: Int)
        case mismatch(best: Int)
        case unknown

        var isMatch: Bool { if case .match = self { return true }; return false }
    }

    func check(index: Int, v1: UInt32, v2: UInt32) -> Result {
        guard tracks.indices.contains(index), !tracks[index].isEmpty else { return .unknown }
        let entries = tracks[index]
        let c2 = entries.filter { $0.crc == v2 }.map(\.confidence).reduce(0, +)
        let c1 = entries.filter { $0.crc == v1 }.map(\.confidence).reduce(0, +)
        if c2 > 0 || c1 > 0 { return .match(confidence: c1 + (v1 == v2 ? 0 : c2), version: c2 >= c1 ? 2 : 1) }
        return .mismatch(best: entries.map(\.confidence).max() ?? 0)
    }
}

/// Liste der Lese-Offsets bekannter Laufwerke (DriveOffsets.bin von AccurateRip).
struct DriveOffsetList {
    static let url = URL(string: "http://www.accuraterip.com/accuraterip/DriveOffsets.bin")!
    private var offsets: [String: Int] = [:]
    var count: Int { offsets.count }

    init(data: Data) {
        let b = [UInt8](data)
        var i = 0
        while i + 69 <= b.count {
            let value = Int(Int16(bitPattern: UInt16(b[i]) | UInt16(b[i + 1]) << 8))
            let raw = b[(i + 2)..<(i + 34)].prefix { $0 != 0 }
            let name = String(decoding: raw, as: UTF8.self)
            if (-2940...2940).contains(value), !name.isEmpty { offsets[Self.normalize(name)] = value }
            i += 69
        }
    }

    /// AccurateRip führt manche Hersteller unter anderem Namen als das Laufwerk selbst.
    private static let vendorNames = ["JLMS": "Lite-ON", "HL-DT-ST": "LG Electronics", "MATSHITA": "Panasonic"]

    private static func normalize(_ s: String) -> String {
        s.uppercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
    }

    func offset(vendor: String, model: String) -> Int? {
        let v = vendor.trimmingCharacters(in: .whitespaces)
        let m = model.trimmingCharacters(in: .whitespaces)
        for name in [v, Self.vendorNames[v.uppercased()] ?? v] {
            if let o = offsets[Self.normalize(name + " - " + m)] { return o }
        }
        return nil
    }
}

struct OffsetCandidate: Equatable { var offset: Int; var confidence: Int }

/// Sucht den Versatz, bei dem ein Titel zur Datenbank passt.
/// `pcm` enthält zusätzlich `range` Samples vor und hinter dem Titel.
func findOffsets(pcm: Data, trackSamples: Int, range: Int, entries: [AccurateRipData.Entry]) -> [OffsetCandidate] {
    guard pcm.count >= (trackSamples + 2 * range) * sampleBytes else { return [] }
    var crcs = [UInt32](repeating: 0, count: 2 * range + 1)
    pcm.withUnsafeBytes { p in
        sb_accuraterip_scan(p.bindMemory(to: UInt8.self).baseAddress!, UInt64(trackSamples), UInt32(range), &crcs)
    }
    var known: [UInt32: Int] = [:]
    for e in entries { known[e.crc, default: 0] += e.confidence }
    return crcs.enumerated().compactMap { i, crc in
        known[crc].map { OffsetCandidate(offset: i - range, confidence: $0) }
    }.sorted { $0.confidence > $1.confidence }
}
