import Foundation

/// Album- und Titelnamen, die auf der CD selbst gespeichert sind.
struct CDText: Equatable {
    var titles: [Int: String] = [:]       // 0 = Album
    var performers: [Int: String] = [:]

    var isEmpty: Bool { titles.isEmpty && performers.isEmpty }

    init() {}

    /// Rohdaten des TOC-Formats 5: 4 Byte Kopf, danach Pakete zu 18 Byte.
    init(raw: [UInt8]) {
        guard raw.count >= 4 else { return }
        let total = min(raw.count, (Int(raw[0]) << 8 | Int(raw[1])) + 2)
        var buffers: [UInt8: [UInt8]] = [:]
        var firstTrack: [UInt8: Int] = [:]
        var i = 4
        while i + 18 <= total {
            let type = raw[i], track = Int(raw[i + 1] & 0x7F), info = raw[i + 3]
            // Nur der erste Sprachblock und nur Ein-Byte-Zeichen
            if type == 0x80 || type == 0x81, (info >> 4) & 7 == 0, info & 0x80 == 0 {
                if firstTrack[type] == nil { firstTrack[type] = track }
                buffers[type, default: []] += raw[(i + 4)..<(i + 16)]
            }
            i += 18
        }
        func decode(_ type: UInt8) -> [Int: String] {
            var result: [Int: String] = [:]
            var track = firstTrack[type] ?? 0
            var previous = ""
            var text: [UInt8] = []
            for byte in buffers[type] ?? [] {
                if byte != 0 { text.append(byte); continue }
                var s = String(String.UnicodeScalarView(text.map { Unicode.Scalar($0) }))   // ISO 8859-1
                if s == "\t" { s = previous }          // Tabulator = "wie der vorige Titel"
                if !s.isEmpty, track <= 99 { result[track] = s; previous = s }
                text = []
                track += 1
            }
            return result
        }
        titles = decode(0x80)
        performers = decode(0x81)
    }
}
