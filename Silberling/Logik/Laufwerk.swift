import Foundation

/// Liest rohe Sektoren. Auf dem Mac das echte Laufwerk, in Tests eine simulierte CD.
protocol SectorReader: AnyObject {
    var supportsC2: Bool { get }
    /// Liest `count` Sektoren nach `buffer`. `c2[i]` wird true, wenn das Laufwerk im Sektor Fehler meldet.
    func read(lba: Int, count: Int, into buffer: UnsafeMutablePointer<UInt8>, c2: inout [Bool]) throws
    /// Q-Unterkanal, 16 Byte je Sektor
    func readSubQ(lba: Int, count: Int) throws -> [UInt8]
}

struct RangeResult {
    var pcm: Data
    var suspicious: [Int] = []                // LBAs, bei denen keine sichere Lesung gelang
    var retriedSectors = 0
    var c2Sectors = 0
    var passes = 1
}

/// Mehrfaches Lesen mit Vergleich auf Sektorebene. Setzt ein Laufwerk mit "Accurate Stream"
/// voraus (praktisch alle Laufwerke seit etwa 2000).
final class SecureReader {
    let device: SectorReader
    let discEnd: Int
    var settings: RipSettings
    var isCancelled: () -> Bool = { false }
    /// Anteil 0…1 und Beschreibung
    var progress: (Double, String) -> Void = { _, _ in }

    static let chunk = 20
    /// So viele Sektoren passen in die üblichen Laufwerks-Caches (2 MB) sicher nicht mehr.
    static let cacheSectors = 1000
    private let neededVotes = 3

    init(device: SectorReader, discEnd: Int, settings: RipSettings) {
        self.device = device
        self.discEnd = discEnd
        self.settings = settings
    }

    /// Liest die Sektoren `first ..< first + count`. Bereiche außerhalb der CD werden mit Stille gefüllt.
    /// `verify` bekommt das Ergebnis des ersten Durchgangs; bei true entfällt der zweite.
    func read(first: Int, count: Int, verify: (Data) -> Bool = { _ in false }) throws -> RangeResult {
        var pcm = Data(count: count * sectorBytes)
        var bad = Set<Int>()                      // Index relativ zu `first`
        var c2Count = 0
        var result = RangeResult(pcm: Data())

        let from = max(0, -first), to = min(count, discEnd - first)
        guard from < to else { result.pcm = pcm; return result }

        // 1. Durchgang
        try pass(first: first, from: from, to: to, label: "Lesen") { i, n, p, c2, failed in
            pcm.withUnsafeMutableBytes { raw in
                _ = memcpy(raw.baseAddress! + i * sectorBytes, p, n * sectorBytes)
            }
            for k in 0..<n where c2[k] || failed[k] { bad.insert(i + k); if c2[k] { c2Count += 1 } }
        }

        if settings.mode == .fast || (bad.isEmpty && verify(pcm)) {
            result.pcm = pcm
            result.c2Sectors = c2Count
            result.suspicious = bad.sorted().map { $0 + first }
            return result
        }

        // 2. Durchgang mit Vergleich
        var votes: [Int: [(data: Data, count: Int)]] = [:]
        for i in bad { votes[i] = [] }
        try flushCache(awayFrom: first + from, length: to - from)
        result.passes = 2
        try pass(first: first, from: from, to: to, label: "Prüfen") { i, n, p, c2, failed in
            pcm.withUnsafeBytes { raw in
                for k in 0..<n {
                    let old = raw.baseAddress! + (i + k) * sectorBytes, new = p + k * sectorBytes
                    if votes[i + k] == nil, !c2[k], !failed[k], memcmp(old, new, sectorBytes) == 0 { continue }
                    var list = votes[i + k] ?? [(Data(bytes: old, count: sectorBytes), 1)]
                    if !failed[k], !c2[k] { Self.vote(&list, Data(bytes: new, count: sectorBytes)) }
                    if c2[k] { c2Count += 1 }
                    votes[i + k] = list
                }
            }
        }

        // Strittige Sektoren erneut lesen, bis genügend Lesungen übereinstimmen
        result.retriedSectors = votes.count
        var open = votes.keys.sorted()
        var attempt = 0
        while !open.isEmpty, attempt < settings.maxRetries {
            attempt += 1
            try flushCache(awayFrom: first + open[0], length: open.last! - open[0] + 1)
            progress(1, "\(open.count) Sektoren erneut lesen (Versuch \(attempt) von \(settings.maxRetries))")
            for run in Self.runs(open, limit: Self.chunk) {
                try checkCancel()
                let (buf, c2, failed) = readRun(lba: first + run.lowerBound, count: run.count)
                for k in 0..<run.count where !failed[k] && !c2[k] {
                    let i = run.lowerBound + k
                    Self.vote(&votes[i]!, buf.subdata(in: k * sectorBytes..<(k + 1) * sectorBytes))
                }
            }
            open.removeAll { i in votes[i]!.contains { $0.count >= neededVotes } }
        }

        for (i, list) in votes {
            if let best = list.max(by: { $0.count < $1.count }) {
                pcm.replaceSubrange(i * sectorBytes..<(i + 1) * sectorBytes, with: best.data)
            }
        }
        result.pcm = pcm
        result.c2Sectors = c2Count
        result.suspicious = open.map { $0 + first }
        return result
    }

    private static func vote(_ list: inout [(data: Data, count: Int)], _ d: Data) {
        if let k = list.firstIndex(where: { $0.data == d }) { list[k].count += 1 } else { list.append((d, 1)) }
    }

    /// Fasst aufeinanderfolgende Indizes zu Abschnitten zusammen.
    static func runs(_ sorted: [Int], limit: Int) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for i in sorted {
            if let l = out.last, l.upperBound == i, l.count < limit { out[out.count - 1] = l.lowerBound..<(i + 1) }
            else { out.append(i..<(i + 1)) }
        }
        return out
    }

    private func checkCancel() throws { if isCancelled() { throw CancellationError() } }

    private typealias Sink = (_ index: Int, _ count: Int, _ data: UnsafePointer<UInt8>, _ c2: [Bool], _ failed: [Bool]) -> Void

    private func pass(first: Int, from: Int, to: Int, label: String, sink: Sink) throws {
        var i = from
        while i < to {
            try checkCancel()
            let n = min(Self.chunk, to - i)
            let (buf, c2, failed) = readRun(lba: first + i, count: n)
            if failed.allSatisfy({ $0 }), i == from {
                // Schon der allererste Zugriff scheitert: Laufwerk oder CD weg?
                var dummy = [Bool](repeating: false, count: 1)
                let probe = UnsafeMutablePointer<UInt8>.allocate(capacity: sectorBytes)
                defer { probe.deallocate() }
                try device.read(lba: max(0, first + i), count: 1, into: probe, c2: &dummy)
            }
            buf.withUnsafeBytes { sink(i, n, $0.bindMemory(to: UInt8.self).baseAddress!, c2, failed) }
            i += n
            progress(Double(i - from) / Double(to - from), label)
        }
    }

    /// Liest einen Abschnitt; bei einem Fehler Sektor für Sektor.
    private func readRun(lba: Int, count: Int) -> (Data, [Bool], [Bool]) {
        var data = Data(count: count * sectorBytes)
        var c2 = [Bool](repeating: false, count: count)
        var failed = [Bool](repeating: false, count: count)
        data.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt8.self).baseAddress!
            do {
                try device.read(lba: lba, count: count, into: p, c2: &c2)
            } catch {
                c2 = [Bool](repeating: false, count: count)
                for k in 0..<count {
                    if isCancelled() { failed[k] = true; continue }
                    var one = [false]
                    do {
                        try device.read(lba: lba + k, count: 1, into: p + k * sectorBytes, c2: &one)
                        c2[k] = one[0]
                    } catch {
                        failed[k] = true
                        memset(p + k * sectorBytes, 0, sectorBytes)
                    }
                }
            }
        }
        return (data, c2, failed)
    }

    /// Liest eine andere Stelle der CD, damit die nächste Lesung nicht aus dem Cache kommt.
    private func flushCache(awayFrom lba: Int, length: Int) throws {
        // Lange Bereiche überschreiben den Cache von selbst.
        if length > 2 * Self.cacheSectors { return }
        let after = lba + length + Self.cacheSectors
        var start = after + Self.cacheSectors <= discEnd ? after : max(0, lba - 2 * Self.cacheSectors)
        let stop = min(discEnd, start + Self.cacheSectors)
        while start < stop {
            try checkCancel()
            let n = min(Self.chunk, stop - start)
            _ = readRun(lba: start, count: n)
            start += n
        }
    }

    /// Länge der Pause (Index 00) vor einem Titel, ermittelt aus dem Q-Unterkanal.
    static func pregap(device: SectorReader, track: Int, start: Int, previousStart: Int) -> Int {
        let bcd = UInt8(track / 10 << 4 | track % 10)
        var gap = 0
        var end = start
        let limit = max(previousStart, start - 60 * sectorsPerSecond)
        while end > limit {
            let from = max(limit, end - Self.chunk)
            guard let q = try? device.readSubQ(lba: from, count: end - from), q.count >= (end - from) * 16 else { return gap }
            for s in stride(from: end - 1, through: from, by: -1) {
                let p = (s - from) * 16
                guard q[p] & 0x0F == 1 else { continue }          // MCN- oder ISRC-Rahmen überspringen
                if q[p + 1] == bcd, q[p + 2] == 0 { gap = start - s }
                else { return gap > 0 ? start - s - 1 : 0 }       // übersprungene Rahmen zählen zur Pause
            }
            end = from
        }
        return gap
    }
}
