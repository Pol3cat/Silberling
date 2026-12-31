import Foundation

struct TrackReport {
    var track: TrackInfo
    var pregap = 0
    var crc: UInt32 = 0
    var arV1: UInt32 = 0
    var arV2: UInt32 = 0
    var peak = 0
    var accurateRip: AccurateRipData.Result = .unknown
    var suspicious: [Int] = []
    var retriedSectors = 0
    var c2Sectors = 0
    var passes = 1

    enum Verdict { case perfect, good, warning }
    var verdict: Verdict {
        if accurateRip.isMatch { return .perfect }
        return suspicious.isEmpty ? .good : .warning
    }
    var summary: String {
        switch accurateRip {
        case .match(let n, _): return "Bestätigt (AccurateRip, \(n))"
        case .mismatch where suspicious.isEmpty: return "Ohne Lesefehler, weicht von AccurateRip ab"
        default:
            return suspicious.isEmpty ? (passes > 1 ? "Ohne Lesefehler" : "Gelesen")
                                      : "\(suspicious.count) unsichere Sektoren"
        }
    }
}

enum RipEvent {
    case trackStarted(Int)
    case progress(track: Int, fraction: Double, text: String)
    case trackFinished(TrackReport)
    case message(String)
}

/// Codiert Formate, für die Bibliotheken des Systems nötig sind (ALAC, AAC).
typealias ExternalEncoder = (_ format: OutputFormat, _ pcm: Data, _ tags: TagSet, _ url: URL) throws -> Void

final class RipJob {
    var toc: DiscTOC
    var tracks: [TrackInfo]
    var album: AlbumInfo
    var cover: Data?
    /// Verkleinertes Cover für MP3, weil viele Player große Bilder nicht anzeigen
    var smallCover: Data?
    var settings: RipSettings
    var offset = 0
    var driveName = ""
    var accurateRip: AccurateRipData?
    var device: SectorReader
    var encoder: ExternalEncoder
    var isCancelled: () -> Bool = { false }
    var onEvent: (RipEvent) -> Void = { _ in }

    init(toc: DiscTOC, tracks: [TrackInfo], album: AlbumInfo, settings: RipSettings,
         device: SectorReader, encoder: @escaping ExternalEncoder) {
        self.toc = toc; self.tracks = tracks; self.album = album
        self.settings = settings; self.device = device; self.encoder = encoder
    }

    private(set) var reports: [TrackReport] = []
    private(set) var createdFiles: [URL] = []
    private let fm = FileManager.default

    /// Führt den Auftrag aus und liefert den Albumordner.
    func run() throws -> URL {
        let started = Date()
        let chosen = settings.singleImage ? tracks : tracks.filter(\.selected)
        guard !chosen.isEmpty else { throw RipError.file("Es ist kein Titel ausgewählt.") }
        let formats = OutputFormat.allCases.filter(settings.formats.contains)
        guard !formats.isEmpty else { throw RipError.file("Es ist kein Ausgabeformat ausgewählt.") }

        let root = URL(fileURLWithPath: settings.outputFolder, isDirectory: true)
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw RipError.file("Der Zielordner ist nicht erreichbar: \(settings.outputFolder)")
        }
        let namer = FileNamer(album: album, trackCount: tracks.count)
        let template = album.isCompilation ? settings.compilationTemplate : settings.template
        let folderTemplate = template.split(separator: "/").dropLast().joined(separator: "/")
        let folder = folderTemplate.isEmpty ? root
            : root.appendingPathComponent(namer.path(template: folderTemplate, track: nil), isDirectory: true)

        let temp = fm.temporaryDirectory.appendingPathComponent("Silberling-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        var gaps: [Int: Int] = [:]
        if settings.writeCue, settings.detectGaps {
            onEvent(.message("Pausen zwischen den Titeln ermitteln …"))
            for (i, t) in tracks.enumerated() where i > 0 && t.number > 1 {
                if isCancelled() { throw CancellationError() }
                // Nur echte Vorgänger, nicht über eine Lücke zwischen Sessions hinweg
                guard tracks[i - 1].end == t.start else { continue }
                gaps[t.number] = SecureReader.pregap(device: device, track: t.number, start: t.start,
                                                     previousStart: tracks[i - 1].start)
            }
        }

        let imageRaw = temp.appendingPathComponent("abbild.pcm")
        if settings.singleImage { _ = fm.createFile(atPath: imageRaw.path, contents: nil) }
        var fileNames: [Int: [OutputFormat: String]] = [:]

        for t in chosen {
            onEvent(.trackStarted(t.number))
            var (report, pcm) = try rip(t)
            report.pregap = gaps[t.number] ?? 0
            if settings.singleImage {
                let h = try FileHandle(forWritingTo: imageRaw)
                defer { try? h.close() }
                _ = try h.seekToEnd()
                try h.write(contentsOf: pcm)
            } else {
                let base = folder.appendingPathComponent(
                    namer.path(template: String(template.split(separator: "/").last ?? "%n - %t"), track: t)).lastPathComponent
                for f in formats {
                    onEvent(.progress(track: t.number, fraction: 1, text: "\(f.name) schreiben"))
                    let url = try encode(pcm, as: f, tags: tags(for: t), name: base, folder: folder,
                                         formats: formats, temp: temp)
                    fileNames[t.number, default: [:]][f] = url.lastPathComponent
                }
            }
            reports.append(report)
            onEvent(.trackFinished(report))
        }

        if settings.singleImage {
            let pcm = try Data(contentsOf: imageRaw, options: .mappedIfSafe)
            let base = FileNamer.clean([album.artist, album.title].filter { !$0.isEmpty }.joined(separator: " - "))
            let name = base.isEmpty ? "CD" : base
            let number = chosen[0].number
            for f in formats {
                onEvent(.progress(track: number, fraction: 1, text: "\(f.name)-Abbild schreiben"))
                var tg = tags(for: nil)
                tg.cueSheet = cue(imageName: name + "." + f.fileExtension, format: f, names: [:])
                let url = try encode(pcm, as: f, tags: tg, name: name, folder: folder, formats: formats, temp: temp)
                if settings.writeCue {
                    try writeText(cue(imageName: url.lastPathComponent, format: f, names: [:]),
                                  to: url.deletingPathExtension().appendingPathExtension("cue"))
                }
            }
        } else {
            for f in formats {
                let dir = formatFolder(f, in: folder, formats: formats)
                let names = fileNames.compactMapValues { $0[f] }
                let title = FileNamer.clean(album.title).isEmpty ? "CD" : FileNamer.clean(album.title)
                if settings.writeCue {
                    try writeText(cue(imageName: nil, format: f, names: names),
                                  to: free(dir.appendingPathComponent(title + ".cue")))
                }
                if settings.writePlaylist {
                    let lines = chosen.compactMap { t -> String? in
                        names[t.number].map { "#EXTINF:\(t.sectors / 75),\(t.artist.isEmpty ? album.artist : t.artist) - \(t.title)\n\($0)" }
                    }
                    try writeText("#EXTM3U\n" + lines.joined(separator: "\n") + "\n",
                                  to: free(dir.appendingPathComponent(title + ".m3u8")))
                }
            }
        }

        if settings.saveCoverFile, let cover, let kind = ImageKind(cover) {
            let url = folder.appendingPathComponent("cover." + kind.fileExtension)
            if !fm.fileExists(atPath: url.path) { try cover.write(to: url); createdFiles.append(url) }
        }
        if settings.writeLog {
            try writeText(log(started: started), to: free(folder.appendingPathComponent("Silberling-Protokoll.log")))
        }
        return folder
    }

    // MARK: Einen Titel lesen

    private func rip(_ t: TrackInfo) throws -> (TrackReport, Data) {
        let reader = SecureReader(device: device, discEnd: toc.audioEnd, settings: settings)
        reader.isCancelled = isCancelled
        reader.progress = { [onEvent] f, s in onEvent(.progress(track: t.number, fraction: f, text: s)) }

        // Offset-Korrektur: Die Audiodaten liegen `offset` Samples später im Datenstrom.
        let firstSample = t.start * samplesPerSector + offset
        let firstSector = Int((Double(firstSample) / Double(samplesPerSector)).rounded(.down))
        let skip = (firstSample - firstSector * samplesPerSector) * sampleBytes
        let bytes = t.sectors * sectorBytes
        let count = t.sectors + (skip > 0 ? 1 : 0)

        let audio = toc.audioTracks
        let index = audio.firstIndex { $0.number == t.number }
        var v1: UInt32 = 0, v2: UInt32 = 0
        func checksum(_ d: Data) {
            guard let index else { return }
            d.withUnsafeBytes {
                sb_accuraterip($0.bindMemory(to: UInt8.self).baseAddress, UInt64(d.count / sampleBytes),
                               index == 0 ? 1 : 0, index == audio.count - 1 ? 1 : 0, &v1, &v2)
            }
        }
        let result = try reader.read(first: firstSector, count: count) { data in
            guard self.settings.skipSecondPass, let ar = self.accurateRip, let index else { return false }
            checksum(data.subdata(in: skip..<(skip + bytes)))
            if case .match(let n, _) = ar.check(index: index, v1: v1, v2: v2) { return n >= 2 }
            return false
        }
        let pcm = result.pcm.subdata(in: skip..<(skip + bytes))
        checksum(pcm)

        var r = TrackReport(track: t)
        r.arV1 = v1; r.arV2 = v2
        pcm.withUnsafeBytes {
            let p = $0.bindMemory(to: UInt8.self).baseAddress
            r.crc = sb_crc32(p, UInt64(pcm.count))
            r.peak = Int(sb_peak(p, UInt64(pcm.count / sampleBytes)))
        }
        if let accurateRip, let index { r.accurateRip = accurateRip.check(index: index, v1: v1, v2: v2) }
        r.suspicious = result.suspicious
        r.retriedSectors = result.retriedSectors
        r.c2Sectors = result.c2Sectors
        r.passes = result.passes
        return (r, pcm)
    }

    // MARK: Dateien

    private func formatFolder(_ f: OutputFormat, in folder: URL, formats: [OutputFormat]) -> URL {
        formats.count > 1 ? folder.appendingPathComponent(f.name, isDirectory: true) : folder
    }

    /// Überschreibt nie: Existiert die Datei schon, bekommt der Name eine Nummer.
    private func free(_ url: URL) -> URL {
        var candidate = url
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            let name = url.deletingPathExtension().lastPathComponent + " (\(n))"
            candidate = url.deletingLastPathComponent().appendingPathComponent(name).appendingPathExtension(url.pathExtension)
            n += 1
        }
        return candidate
    }

    private func encode(_ pcm: Data, as f: OutputFormat, tags: TagSet, name: String, folder: URL,
                        formats: [OutputFormat], temp: URL) throws -> URL {
        if isCancelled() { throw CancellationError() }
        let dir = formatFolder(f, in: folder, formats: formats)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let work = temp.appendingPathComponent(UUID().uuidString).appendingPathExtension(f.fileExtension)
        switch f {
        case .flac: try FLACFile.write(pcm: pcm, tags: tags, to: work)
        case .wav:  try PCMFile.writeWAV(pcm: pcm, tags: tags, to: work)
        case .aiff: try PCMFile.writeAIFF(pcm: pcm, tags: tags, to: work)
        case .mp3:
            var small = tags
            if tags.cover != nil, let smallCover { small.cover = smallCover }
            try MP3File.write(pcm: pcm, tags: small, bitrate: settings.mp3Bitrate, to: work)
        case .alac, .aac: try encoder(f, pcm, tags, work)
        }
        let target = free(dir.appendingPathComponent(name + "." + f.fileExtension))
        try fm.moveItem(at: work, to: target)
        createdFiles.append(target)
        return target
    }

    private func writeText(_ s: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(s.utf8).write(to: url, options: .atomic)
        createdFiles.append(url)
    }

    private func tags(for t: TrackInfo?) -> TagSet {
        var g = TagSet()
        g.album = album.title; g.albumArtist = album.artist
        g.year = album.year; g.genre = album.genre
        g.disc = album.discNumber; g.discCount = max(album.discCount, album.discNumber)
        g.compilation = album.isCompilation
        g.catalog = album.catalogNumber
        g.musicBrainzRelease = album.releaseID
        g.cover = settings.embedCover ? cover : nil
        g.trackCount = tracks.map(\.number).max() ?? tracks.count
        if let t {
            g.title = t.title.isEmpty ? String(format: "Titel %02d", t.number) : t.title
            g.artist = t.artist.isEmpty ? album.artist : t.artist
            g.track = t.number
            g.isrc = t.isrc
        } else {
            g.title = album.title; g.artist = album.artist
        }
        return g
    }

    // MARK: Cuesheet

    func cue(imageName: String?, format: OutputFormat, names: [Int: String]) -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "'") + "\"" }
        let type = format == .mp3 ? "MP3" : format == .aiff ? "AIFF" : "WAVE"
        var o: [String] = []
        if !album.genre.isEmpty { o.append("REM GENRE \(q(album.genre))") }
        if !album.year.isEmpty { o.append("REM DATE \(album.year)") }
        o.append("REM DISCID " + String(format: "%08X", toc.cddbID))
        o.append("REM COMMENT \"Silberling 1.0\"")
        if album.catalogNumber.count == 13 { o.append("CATALOG \(album.catalogNumber)") }
        o.append("PERFORMER \(q(album.artist))")
        o.append("TITLE \(q(album.title))")

        let gapOf = Dictionary(uniqueKeysWithValues: reports.map { ($0.track.number, $0.pregap) })
        func header(_ t: TrackInfo) {
            o.append(String(format: "  TRACK %02d AUDIO", t.number))
            o.append("    TITLE \(q(t.title))")
            o.append("    PERFORMER \(q(t.artist.isEmpty ? album.artist : t.artist))")
            if t.isrc.count == 12 { o.append("    ISRC \(t.isrc)") }
            if t.preEmphasis { o.append("    FLAGS PRE") }
        }

        if let imageName {
            o.append("FILE \(q(imageName)) \(type)")
            var position = 0
            var hidden = 0
            for t in tracks {
                if t.number == 0 { hidden = t.sectors; position += t.sectors; continue }
                header(t)
                let gap = hidden > 0 ? hidden : gapOf[t.number] ?? 0
                hidden = 0
                if gap > 0 { o.append("    INDEX 00 " + msf(position - gap)) }
                o.append("    INDEX 01 " + msf(position))
                position += t.sectors
            }
        } else {
            // Die Pause hängt – wie bei XLD und EAC üblich – am Ende der vorigen Datei.
            var previous: TrackInfo?
            for t in tracks {
                guard let name = names[t.number] else { previous = nil; continue }
                if t.number == 0 { continue }
                let gap = gapOf[t.number] ?? 0
                if gap > 0, let p = previous {
                    header(t)
                    o.append("    INDEX 00 " + msf(p.sectors - gap))
                    o.append("FILE \(q(name)) \(type)")
                } else {
                    o.append("FILE \(q(name)) \(type)")
                    header(t)
                }
                o.append("    INDEX 01 00:00:00")
                previous = t
            }
        }
        return o.joined(separator: "\r\n") + "\r\n"
    }

    // MARK: Protokoll

    func log(started: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "dd.MM.yyyy HH:mm:ss"
        func line(_ k: String, _ v: String) -> String { k.padding(toLength: 26, withPad: " ", startingAt: 0) + ": " + v }
        var o: [String] = []
        o.append("Silberling 1.0 – Protokoll vom \(df.string(from: started))")
        o.append("")
        o.append("\(album.artist) / \(album.title)")
        o.append("")
        o.append(line("Laufwerk", driveName))
        o.append(line("Lesemodus", settings.mode == .secure ? "Sicher" : "Schnell"))
        o.append(line("C2-Fehlermeldungen", settings.useC2 && device.supportsC2 ? "genutzt" : "nicht genutzt"))
        o.append(line("Lese-Offset", "\(offset) Samples"))
        o.append(line("Höchstzahl Wiederholungen", "\(settings.maxRetries)"))
        o.append(line("MusicBrainz-Disc-ID", toc.musicBrainzID))
        o.append(line("AccurateRip-ID", toc.accurateRipName))
        o.append("")
        o.append("Inhaltsverzeichnis der CD")
        o.append("  Titel |   Beginn |    Länge | Startsektor | Endsektor")
        for t in toc.tracks {
            let e = toc.end(of: t)
            o.append(String(format: "  %5d | ", t.number) + "\(msf(t.lba)) | \(msf(e - t.lba)) | "
                     + String(format: "%11d | %9d", t.lba, e - 1) + (t.isAudio ? "" : "  (Daten)"))
        }
        o.append("")
        let ok = reports.filter { $0.accurateRip.isMatch }.count
        if accurateRip == nil {
            o.append(settings.useAccurateRip ? "AccurateRip: CD nicht in der Datenbank oder Datenbank nicht erreichbar" : "AccurateRip: ausgeschaltet")
        } else {
            o.append("AccurateRip: \(ok) von \(reports.count) Titeln bestätigt")
        }
        o.append("")
        for r in reports {
            o.append(String(format: "Titel %02d", r.track.number) + (r.track.title.isEmpty ? "" : " – \(r.track.title)"))
            if r.pregap > 0 { o.append("  " + line("Pause davor", msf(r.pregap))) }
            if r.track.preEmphasis { o.append("  " + line("Pre-Emphasis", "ja")) }
            o.append("  " + line("Spitzenpegel", String(format: "%.1f %%", Double(r.peak) / 327.68)))
            o.append("  " + line("CRC32", String(format: "%08X", r.crc)))
            if r.track.number > 0 {
                o.append("  " + line("AccurateRip v1 / v2", String(format: "%08X / %08X", r.arV1, r.arV2)))
                switch r.accurateRip {
                case .match(let n, let v): o.append("  -> Bestätigt: stimmt mit \(n) anderen Auslesungen überein (v\(v))")
                case .mismatch(let n): o.append("  -> Weicht von AccurateRip ab (dort bis zu \(n) Übereinstimmungen) – andere Pressung, falscher Offset oder Lesefehler")
                case .unknown: break
                }
            }
            o.append("  " + line("Lesedurchgänge", "\(r.passes)"))
            if settings.useC2, device.supportsC2 { o.append("  " + line("Sektoren mit C2-Fehlern", "\(r.c2Sectors)")) }
            if r.retriedSectors > 0 { o.append("  " + line("Erneut gelesene Sektoren", "\(r.retriedSectors)")) }
            if r.suspicious.isEmpty {
                o.append(settings.mode == .secure ? "  Keine Lesefehler" : "  Keine gemeldeten Lesefehler")
            } else {
                o.append("  \(r.suspicious.count) unsichere Sektoren, mögliche Störungen bei:")
                for run in SecureReader.runs(r.suspicious, limit: .max).prefix(20) {
                    o.append("    " + msf(max(0, run.lowerBound - r.track.start)))
                }
            }
            o.append("")
        }
        let bad = reports.filter { $0.verdict == .warning }.count
        o.append(bad == 0 ? "Ergebnis: Alle Titel ohne Lesefehler ausgelesen." : "Ergebnis: \(bad) Titel mit unsicheren Stellen.")
        o.append("")
        return o.joined(separator: "\n")
    }
}
