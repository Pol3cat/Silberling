import Foundation

enum OutputFormat: String, CaseIterable, Codable, Identifiable {
    case flac, alac, aac, mp3, wav, aiff
    var id: String { rawValue }

    var name: String {
        switch self {
        case .flac: return "FLAC"
        case .alac: return "Apple Lossless"
        case .aac:  return "AAC"
        case .mp3:  return "MP3"
        case .wav:  return "WAV"
        case .aiff: return "AIFF"
        }
    }
    var fileExtension: String {
        switch self {
        case .flac: return "flac"
        case .alac, .aac: return "m4a"
        case .mp3:  return "mp3"
        case .wav:  return "wav"
        case .aiff: return "aiff"
        }
    }
    var isLossless: Bool { self != .aac && self != .mp3 }
}

enum RipMode: String, CaseIterable, Codable, Identifiable {
    case secure, fast
    var id: String { rawValue }
    var name: String { self == .secure ? "Sicher (mehrfach lesen und vergleichen)" : "Schnell (einmal lesen)" }
}

struct RipSettings: Codable, Equatable {
    var formats: Set<OutputFormat> = [.flac]
    var outputFolder = ""
    var template = "%A/%T/%n - %t"
    var compilationTemplate = "Verschiedene Interpreten/%T/%n - %a - %t"

    var mode = RipMode.secure
    var maxRetries = 20
    var useC2 = true
    var skipSecondPass = true
    var speed = 0                             // 0 = Maximum, sonst z. B. 8 für 8x
    var useAccurateRip = true
    var automaticOffset = true
    var manualOffsets: [String: Int] = [:]    // je Laufwerk

    var singleImage = false
    var writeCue = true
    var writeLog = true
    var writePlaylist = false
    var detectGaps = true

    var useMusicBrainz = true
    var musicBrainzContact = ""
    var embedCover = true
    var saveCoverFile = true

    var aacBitrate = 256
    var mp3Bitrate = 320
    var ejectWhenDone = false

    init() {}

    // Fehlende Schlüssel (z. B. nach einem Update) behalten ihren Standardwert.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ key: CodingKeys, _ target: inout T) {
            if let v = try? c.decodeIfPresent(T.self, forKey: key) { target = v }
        }
        get(.formats, &formats); get(.outputFolder, &outputFolder)
        get(.template, &template); get(.compilationTemplate, &compilationTemplate)
        get(.mode, &mode); get(.maxRetries, &maxRetries); get(.useC2, &useC2)
        get(.skipSecondPass, &skipSecondPass); get(.speed, &speed)
        get(.useAccurateRip, &useAccurateRip); get(.automaticOffset, &automaticOffset)
        get(.manualOffsets, &manualOffsets); get(.singleImage, &singleImage)
        get(.writeCue, &writeCue); get(.writeLog, &writeLog)
        get(.writePlaylist, &writePlaylist); get(.detectGaps, &detectGaps)
        get(.useMusicBrainz, &useMusicBrainz); get(.musicBrainzContact, &musicBrainzContact)
        get(.embedCover, &embedCover)
        get(.saveCoverFile, &saveCoverFile); get(.aacBitrate, &aacBitrate)
        get(.mp3Bitrate, &mp3Bitrate); get(.ejectWhenDone, &ejectWhenDone)
    }
}

struct AlbumInfo: Equatable {
    var title = ""
    var artist = ""
    var year = ""
    var genre = ""
    var discNumber = 1
    var discCount = 1
    var isCompilation = false
    var catalogNumber = ""                    // MCN / EAN
    var releaseID = ""
}

struct TrackInfo: Identifiable, Equatable {
    var id: Int { number }
    var number: Int                           // 0 = versteckter Titel vor Titel 1
    var start: Int
    var end: Int
    var preEmphasis = false
    var title = ""
    var artist = ""
    var isrc = ""
    var selected = true

    var sectors: Int { end - start }
}

struct FileNamer {
    var album: AlbumInfo
    var trackCount: Int

    /// Platzhalter wie in XLD: %n %t %a %A %T %y %g %D
    func path(template: String, track: TrackInfo?) -> String {
        let parts = template.split(separator: "/", omittingEmptySubsequences: true).map { part in
            Self.clean(fill(String(part), track: track))
        }.filter { !$0.isEmpty }
        return parts.isEmpty ? "Unbenannt" : parts.joined(separator: "/")
    }

    private func fill(_ s: String, track: TrackInfo?) -> String {
        var out = ""
        var it = s.makeIterator()
        while let c = it.next() {
            guard c == "%" else { out.append(c); continue }
            guard let k = it.next() else { out.append("%"); break }
            func or(_ v: String, _ fallback: String) -> String { v.isEmpty ? fallback : v }
            let albumArtist = or(album.artist, "Unbekannter Interpret")
            switch k {
            case "n": out += track.map { String(format: "%02d", $0.number) } ?? ""
            case "t": out += track.map { or($0.title, String(format: "Titel %02d", $0.number)) } ?? ""
            case "a": out += track.map { or($0.artist, albumArtist) } ?? albumArtist
            case "A": out += albumArtist
            case "T": out += or(album.title, "Unbekanntes Album")
            case "y": out += album.year
            case "g": out += album.genre
            case "D": out += String(album.discNumber)
            case "%": out += "%"
            default:  out += "%" + String(k)
            }
        }
        return out
    }

    /// Entfernt Zeichen, die auf Mac, NAS (SMB) oder Windows Probleme machen.
    static func clean(_ s: String) -> String {
        let map: [Character: Character] = ["/": "-", "\\": "-", ":": "-", "|": "-", "*": "_", "?": "_",
                                           "\"": "'", "<": "(", ">": ")"]
        var r = String(s.compactMap { c -> Character? in
            if c.unicodeScalars.allSatisfy({ $0.value < 32 || $0.value == 127 }) { return nil }
            return map[c] ?? c
        }).trimmingCharacters(in: .whitespaces)
        while r.hasPrefix(".") { r.removeFirst() }
        while r.hasSuffix(".") || r.hasSuffix(" ") { r.removeLast() }
        while r.utf8.count > 180 { r.removeLast() }
        return r.trimmingCharacters(in: .whitespaces)
    }
}
