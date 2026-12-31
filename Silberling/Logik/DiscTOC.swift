import Foundation

let sampleBytes = 4
let samplesPerSector = 588
let sectorBytes = 2352
let sectorsPerSecond = 75

/// Ein Eintrag im Inhaltsverzeichnis der CD. LBA 0 = erster Sektor nach dem Vorspann.
struct TOCTrack: Equatable {
    var number: Int
    var lba: Int
    var control: UInt8
    var session: Int

    var isAudio: Bool { control & 0x04 == 0 }
    var preEmphasis: Bool { isAudio && control & 0x01 != 0 }
}

struct DiscTOC: Equatable {
    var tracks: [TOCTrack]
    var leadOuts: [Int: Int]          // Session -> LBA

    /// Abstand zwischen Audio- und Datensession bei "Enhanced CDs".
    static let sessionGap = 11400

    init(tracks: [TOCTrack], leadOuts: [Int: Int]) {
        self.tracks = tracks.sorted { $0.number < $1.number }
        self.leadOuts = leadOuts
    }

    /// Wertet das vollständige TOC (MMC-Format 2) aus.
    init?(fullTOC bytes: [UInt8]) {
        guard bytes.count >= 4 else { return nil }
        let total = min(bytes.count, (Int(bytes[0]) << 8 | Int(bytes[1])) + 2)
        var found: [TOCTrack] = []
        var outs: [Int: Int] = [:]
        var i = 4
        while i + 11 <= total {
            let session = Int(bytes[i]), adr = bytes[i + 1] >> 4, control = bytes[i + 1] & 0x0F
            let point = Int(bytes[i + 3])
            let lba = (Int(bytes[i + 8]) * 60 + Int(bytes[i + 9])) * 75 + Int(bytes[i + 10]) - 150
            if adr == 1 {
                if (1...99).contains(point) {
                    if !found.contains(where: { $0.number == point }) {
                        found.append(TOCTrack(number: point, lba: lba, control: control, session: session))
                    }
                } else if point == 0xA2 {
                    outs[session] = lba
                }
            }
            i += 11
        }
        guard !found.isEmpty, !outs.isEmpty else { return nil }
        self.init(tracks: found, leadOuts: outs)
    }

    var audioTracks: [TOCTrack] { tracks.filter(\.isAudio) }
    var leadOut: Int { leadOuts.values.max() ?? 0 }

    /// Erster Sektor hinter dem Titel.
    func end(of track: TOCTrack) -> Int {
        guard let i = tracks.firstIndex(of: track) else { return track.lba }
        if i + 1 < tracks.count {
            let next = tracks[i + 1]
            if next.session != track.session {
                return leadOuts[track.session] ?? next.lba - Self.sessionGap
            }
            return next.lba
        }
        return leadOuts[track.session] ?? leadOut
    }

    /// Ende des zusammenhängend lesbaren Audiobereichs.
    var audioEnd: Int { audioTracks.last.map { end(of: $0) } ?? 0 }

    /// Vergleicht Titellängen in Sekunden mit der CD. Zwei Sekunden Abweichung je Titel sind erlaubt.
    /// Liefert die Zahl der passenden Titel.
    func fitting(lengths: [Double]) -> Int {
        let own = audioTracks.map { Double(end(of: $0) - $0.lba) / 75 }
        return own.count == lengths.count ? zip(own, lengths).filter { abs($0 - $1) <= 2 }.count : 0
    }

    // MARK: Kennungen

    /// FreeDB-/CDDB-Kennung (auch Bestandteil der AccurateRip-Kennung)
    var cddbID: UInt32 {
        func digits(_ n: Int) -> Int { String(n).compactMap(\.wholeNumberValue).reduce(0, +) }
        let sum = tracks.reduce(0) { $0 + digits(($1.lba + 150) / 75) }
        let length = (leadOut + 150) / 75 - ((tracks.first?.lba ?? 0) + 150) / 75
        return UInt32(sum % 255) << 24 | UInt32(length & 0xFFFF) << 8 | UInt32(tracks.count)
    }

    var accurateRipIDs: (UInt32, UInt32) {
        var a: UInt32 = 0, b: UInt32 = 0
        for (i, t) in audioTracks.enumerated() {
            a &+= UInt32(max(0, t.lba))
            b &+= UInt32(max(1, t.lba)) &* UInt32(i + 1)
        }
        a &+= UInt32(leadOut)
        b &+= UInt32(leadOut) &* UInt32(audioTracks.count + 1)
        return (a, b)
    }

    var accurateRipName: String {
        let (a, b) = accurateRipIDs
        return String(format: "%03d-%08x-%08x-%08x", audioTracks.count, a, b, cddbID)
    }

    var accurateRipURL: URL {
        let h = Array(String(format: "%08x", accurateRipIDs.0))
        return URL(string: "http://www.accuraterip.com/accuraterip/\(h[7])/\(h[6])/\(h[5])/dBAR-\(accurateRipName).bin")!
    }

    /// Für MusicBrainz zählt nur die erste Session.
    private var firstSession: (tracks: [TOCTrack], leadOut: Int) {
        guard let s = tracks.first?.session else { return ([], 0) }
        let own = tracks.filter { $0.session == s }
        return (own, own.last.map { end(of: $0) } ?? 0)
    }

    var musicBrainzID: String {
        let (own, out) = firstSession
        guard let first = own.first, let last = own.last else { return "" }
        var text = String(format: "%02X%02X%08X", first.number, last.number, out + 150)
        for n in 1...99 {
            text += String(format: "%08X", own.first { $0.number == n }.map { $0.lba + 150 } ?? 0)
        }
        return Hash.sha1(Data(text.utf8)).base64EncodedString()
            .replacingOccurrences(of: "+", with: ".")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "-")
    }

    /// Unscharfe Suche bei MusicBrainz: "erster+letzter+Ende+Anfang1+Anfang2…"
    var musicBrainzTOC: String {
        let (own, out) = firstSession
        guard let first = own.first, let last = own.last else { return "" }
        return ([first.number, last.number, out + 150] + own.map { $0.lba + 150 })
            .map(String.init).joined(separator: "+")
    }
}

enum Hash {
    static func sha1(_ d: Data) -> Data {
        var out = [UInt8](repeating: 0, count: 20)
        let bytes = [UInt8](d)
        sb_sha1(bytes, UInt64(bytes.count), &out)
        return Data(out)
    }
}

/// Zeitangaben: "mm:ss" für die Anzeige, "mm:ss:ff" für Cuesheets.
func timeString(sectors: Int) -> String {
    let s = (sectors + 37) / 75
    return String(format: "%d:%02d", s / 60, s % 60)
}

func msf(_ sectors: Int) -> String {
    String(format: "%02d:%02d:%02d", sectors / 4500, sectors / 75 % 60, sectors % 75)
}
