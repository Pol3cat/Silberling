import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum TrackState: Equatable {
    case idle, waiting
    case working(Double, String)
    case done(String, TrackReport.Verdict)
}

/// Vom Hintergrund-Thread abgefragter Abbruchwunsch
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var drives: [Drive] = []
    @Published var selectedDrive: String? { didSet { if oldValue != selectedDrive { loadDisc() } } }
    @Published var toc: DiscTOC?
    @Published var album = AlbumInfo()
    @Published var tracks: [TrackInfo] = []
    @Published var states: [Int: TrackState] = [:]
    @Published var cover: Data?
    @Published var releases: [ReleaseCandidate] = []
    @Published var chosenRelease: String?
    @Published var isLoading = false
    @Published var isSearching = false
    @Published var showsSearch = false
    @Published var searchText = ""
    @Published var searchResults: [ReleaseCandidate] = []
    @Published var isNameSearching = false
    @Published var searchNote = ""
    @Published var isRipping = false
    @Published var isCalibrating = false
    @Published var message = ""
    @Published var errorText: String?
    @Published var resultFolder: URL?
    @Published var logFile: URL?
    @Published var offsetCount = 0
    @Published var settings: RipSettings {
        didSet {
            MusicBrainz.contact = settings.musicBrainzContact
            if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: "einstellungen") }
        }
    }

    private let monitor = DriveMonitor()
    private let driveQueue = DispatchQueue(label: "silberling.laufwerk", qos: .userInitiated)
    private var offsetList: DriveOffsetList?
    private var loadID = UUID()
    private var cancelFlag = CancelFlag()
    private var activity: NSObjectProtocol?

    init() {
        settings = UserDefaults.standard.data(forKey: "einstellungen")
            .flatMap { try? JSONDecoder().decode(RipSettings.self, from: $0) } ?? RipSettings()
        MusicBrainz.contact = settings.musicBrainzContact
        monitor.onChange = { [weak self] list in
            MainActor.assumeIsolated { self?.drivesChanged(list) }
        }
        monitor.start()
        Task { await loadOffsetList() }
    }

    var drive: Drive? { drives.first { $0.id == selectedDrive } }
    var totalSectors: Int { tracks.reduce(0) { $0 + $1.sectors } }
    var canRip: Bool { toc != nil && !isRipping && !isLoading && !isCalibrating && tracks.contains(where: \.selected) && !settings.formats.isEmpty }

    var overallProgress: Double {
        let list = settings.singleImage ? tracks : tracks.filter(\.selected)
        let total = Double(list.reduce(0) { $0 + $1.sectors })
        guard total > 0 else { return 0 }
        return list.reduce(0.0) { sum, t in
            switch states[t.number] {
            case .done: return sum + Double(t.sectors)
            case .working(let f, _): return sum + Double(t.sectors) * f
            default: return sum
            }
        } / total
    }

    // MARK: Laufwerke und CD

    private func drivesChanged(_ list: [Drive]) {
        let demo = drives.filter(\.isDemo)
        drives = list + demo
        if let s = selectedDrive, !drives.contains(where: { $0.id == s }) {
            cancelFlag.set()
            selectedDrive = drives.first?.id
        } else if selectedDrive == nil {
            selectedDrive = drives.first?.id
        }
    }

    #if DEBUG
    func loadDemo() {
        if !drives.contains(where: \.isDemo) {
            drives.append(Drive(bsdName: "demo", vendor: "Test", model: "Test-CD", isDemo: true))
        }
        selectedDrive = "demo"
    }
    #endif

    private func clearDisc() {
        toc = nil; album = AlbumInfo(); tracks = []; states = [:]; cover = nil
        searchText = ""; searchResults = []; searchNote = ""
        releases = []; chosenRelease = nil; resultFolder = nil; logFile = nil; message = ""
    }

    func loadDisc() {
        guard !isRipping else { return }
        clearDisc()
        let id = UUID()
        loadID = id
        guard let drive else { isLoading = false; return }
        isLoading = true
        driveQueue.async {
            let result = Result { () throws -> (DiscTOC, CDText, String) in
                #if DEBUG
                if drive.isDemo { return (DemoCD.toc, CDText(), "") }
                #endif
                let device = try CDDevice(drive: drive)
                return (try device.readTOC(), device.readCDText(), device.readMCN())
            }
            Task { @MainActor in
                guard self.loadID == id else { return }
                self.isLoading = false
                switch result {
                case .failure(let e): self.errorText = e.localizedDescription
                case .success(let (toc, text, mcn)): self.show(toc, text, mcn)
                }
            }
        }
    }

    private func show(_ toc: DiscTOC, _ text: CDText, _ mcn: String) {
        guard !toc.audioTracks.isEmpty else {
            errorText = "Diese CD enthält keine Audiotitel."
            return
        }
        self.toc = toc
        album.title = text.titles[0] ?? ""
        album.artist = text.performers[0] ?? ""
        album.catalogNumber = mcn
        tracks = toc.audioTracks.map { t in
            TrackInfo(number: t.number, start: t.lba, end: toc.end(of: t), preEmphasis: t.preEmphasis,
                      title: text.titles[t.number] ?? "", artist: text.performers[t.number] ?? "")
        }
        // Musik, die vor Titel 1 versteckt ist (mehr als zwei Sekunden)
        if let first = toc.tracks.first, first.isAudio, first.number == 1, first.lba > 150 {
            tracks.insert(TrackInfo(number: 0, start: 0, end: first.lba, title: "Versteckter Titel", selected: false), at: 0)
        }
        if settings.useMusicBrainz { searchMetadata() }
    }

    func eject() {
        guard let drive, !isRipping else { return }
        #if DEBUG
        if drive.isDemo { drives.removeAll(where: \.isDemo); selectedDrive = drives.first?.id; return }
        #endif
        driveQueue.async {
            let r = try? Tool.run("/usr/sbin/diskutil", ["eject", drive.bsdName])
            if r?.status != 0 {
                Task { @MainActor in self.errorText = "Die CD ließ sich nicht auswerfen. Vielleicht wird sie noch von einem anderen Programm benutzt." }
            }
        }
    }

    // MARK: Titeldaten

    func searchMetadata() {
        guard let toc else { return }
        let id = loadID
        isSearching = true
        Task {
            defer { if self.loadID == id { self.isSearching = false } }
            do {
                let found = try await MusicBrainz.lookup(toc: toc)
                guard self.loadID == id, !self.isRipping else { return }
                // Nur übernehmen, wenn die Kennung der CD stimmt. Alben mit bloß ähnlichen
                // Titellängen sind oft etwas völlig anderes und dienen höchstens als Vorschlag.
                let exact = found.filter(\.isExact)
                self.releases = exact
                if let first = exact.first { self.apply(first) }
                else {
                    self.searchResults = found
                    self.searchNote = found.isEmpty ? "" : "MusicBrainz kennt nur Alben mit ähnlichen Titellängen. Das sind oft Zufallstreffer."
                    self.message = "MusicBrainz kennt diese CD nicht. Suche sie nach Namen oder trage die Titel von Hand ein."
                }
            } catch {
                guard self.loadID == id else { return }
                self.message = "\(error.localizedDescription) Suche die CD nach Namen oder trage die Titel ein."
            }
        }
    }

    /// Sucht bei Apple Music und MusicBrainz nach dem eingegebenen Namen.
    func searchByName() {
        let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let toc, !text.isEmpty, !isNameSearching else { return }
        let id = loadID
        isNameSearching = true
        searchResults = []
        searchNote = ""
        Task {
            var failures = 0
            var found: [ReleaseCandidate] = []
            @MainActor func add(_ list: [ReleaseCandidate]) {
                found += list
                guard self.loadID == id else { return }
                self.searchResults = found.filter(\.fitsLengths) + found.filter { !$0.fitsLengths }
            }
            do { add(try await AppleSearch.search(text, toc: toc)) } catch { failures += 1 }
            if !found.contains(where: \.fitsLengths) {
                do { add(try await Deezer.search(text, toc: toc)) } catch { failures += 1 }
            }
            if !found.contains(where: \.fitsLengths) {
                do { add(try await MusicBrainz.search(text, toc: toc)) } catch { failures += 1 }
            }
            self.isNameSearching = false
            guard self.loadID == id else { return }
            if found.isEmpty {
                self.searchNote = failures == 3 ? "Die Suche ist gerade nicht erreichbar."
                    : "Nichts mit \(toc.audioTracks.count) Titeln gefunden. Versuche es mit weniger Wörtern."
            }
        }
    }

    func choose(_ r: ReleaseCandidate) {
        releases = []
        album.genre = r.album.genre
        cover = nil
        apply(r)
        showsSearch = false
    }

    /// Verkleinert das Cover für MP3-Player.
    nonisolated static func smallCover(_ data: Data) -> Data? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 500,
                       kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let out = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(target) ? out as Data : nil
    }

    func apply(_ r: ReleaseCandidate) {
        chosenRelease = r.id
        let mcn = album.catalogNumber, genre = album.genre
        album = r.album
        album.catalogNumber = mcn
        album.genre = genre
        for i in tracks.indices {
            if let t = r.tracks[tracks[i].number] {
                tracks[i].title = t.title
                tracks[i].artist = t.artist
            }
        }
        message = ""
        let id = loadID
        Task {
            let image = await MusicBrainz.cover(for: r)
            guard self.loadID == id, self.chosenRelease == r.id else { return }
            self.cover = image
        }
    }

    /// Sucht ein Cover zu den eingetragenen Namen.
    func searchCover() {
        let id = loadID, album = self.album
        guard !album.title.isEmpty, !isSearching else { return }
        isSearching = true
        message = "Cover wird gesucht …"
        Task {
            let image = await CoverSearch.find(artist: album.isCompilation ? "" : album.artist, album: album.title)
            self.isSearching = false
            guard self.loadID == id else { return }
            if let image { self.cover = image; self.message = "" }
            else { self.message = "Weder Apple Music noch Deezer haben ein passendes Cover." }
        }
    }

    func setCover(from url: URL) {
        guard let d = try? Data(contentsOf: url) else { return }
        setCover(data: d)
    }

    func setCover(data: Data) {
        if ImageKind(data) != nil { cover = data; return }
        // Andere Bildformate in JPEG umwandeln
        if let rep = NSBitmapImageRep(data: data),
           let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) { cover = jpeg }
    }

    func chooseCover() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        if p.runModal() == .OK, let u = p.url { setCover(from: u) }
    }

    @discardableResult
    func chooseFolder() -> Bool {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Auswählen"
        p.message = "Wohin sollen die Musikdateien?"
        guard p.runModal() == .OK, let u = p.url else { return false }
        settings.outputFolder = u.path
        return true
    }

    // MARK: Lese-Offset

    private var offsetCache: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("Silberling", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("DriveOffsets.bin")
    }

    private func loadOffsetList() async {
        if let u = offsetCache, let d = try? Data(contentsOf: u) { use(DriveOffsetList(data: d)) }
        guard settings.useAccurateRip else { return }
        let age = offsetCache.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
        if let age, offsetCount > 0, Date().timeIntervalSince(age) < 30 * 86400 { return }
        if let (d, r) = try? await URLSession.shared.data(from: DriveOffsetList.url),
           (r as? HTTPURLResponse)?.statusCode == 200 {
            let list = DriveOffsetList(data: d)
            guard list.count > 0 else { return }
            use(list)
            if let u = offsetCache { try? d.write(to: u) }
        }
    }

    private func use(_ l: DriveOffsetList) { offsetList = l; offsetCount = l.count }

    func listedOffset(for d: Drive) -> Int? { offsetList?.offset(vendor: d.vendor, model: d.model) }

    /// nil = unbekannt
    func offset(for d: Drive) -> Int? {
        if d.isDemo { return 0 }
        if settings.automaticOffset, let o = listedOffset(for: d) { return o }
        return settings.manualOffsets[d.key]
    }

    /// Ermittelt den Offset mit der eingelegten CD, falls AccurateRip sie kennt.
    func calibrate() {
        guard let toc, let drive, !drive.isDemo, !isRipping, !isCalibrating else { return }
        isCalibrating = true
        message = "Offset wird ermittelt …"
        Task {
            defer { self.isCalibrating = false }
            guard let ar = await self.fetchAccurateRip(toc) else {
                self.message = "Diese CD ist nicht in der AccurateRip-Datenbank. Bitte eine andere, möglichst bekannte CD nehmen."
                return
            }
            let audio = toc.audioTracks
            // Mittlere Titel, der kürzeste zuerst; Rand-Titel haben Sonderregeln
            let candidates = audio.indices.filter { $0 > 0 && $0 < audio.count - 1 && !ar.tracks[$0].isEmpty }
                .sorted { toc.end(of: audio[$0]) - audio[$0].lba < toc.end(of: audio[$1]) - audio[$1].lba }.prefix(3)
            guard !candidates.isEmpty else {
                self.message = "Diese CD eignet sich nicht zum Ermitteln. Sie braucht mindestens drei Titel."
                return
            }
            let found: Result<[OffsetCandidate], Error> = await withCheckedContinuation { c in
                self.driveQueue.async {
                    c.resume(returning: Result {
                        let device = try CDDevice(drive: drive)
                        var s = RipSettings()
                        s.mode = .fast
                        for i in candidates {
                            let t = audio[i], n = toc.end(of: t) - t.lba
                            guard n > 20 else { continue }
                            let r = try SecureReader(device: device, discEnd: toc.audioEnd, settings: s).read(first: t.lba - 5, count: n + 10)
                            let hits = findOffsets(pcm: r.pcm, trackSamples: n * samplesPerSector, range: 5 * samplesPerSector, entries: ar.tracks[i])
                            if !hits.isEmpty { return hits }
                        }
                        return []
                    })
                }
            }
            switch found {
            case .failure(let e): self.errorText = e.localizedDescription; self.message = ""
            case .success(let hits):
                if let best = hits.first {
                    self.settings.manualOffsets[drive.key] = best.offset
                    self.message = "Offset \(best.offset) gefunden (\(best.confidence) Übereinstimmungen). Prüfe ihn am besten mit einer zweiten CD."
                } else {
                    self.message = "Mit dieser CD ließ sich kein Offset ermitteln. Bitte eine andere CD versuchen."
                }
            }
        }
    }

    private func fetchAccurateRip(_ toc: DiscTOC) async -> AccurateRipData? {
        guard let (d, r) = try? await URLSession.shared.data(for: MusicBrainz.request(toc.accurateRipURL)),
              (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return AccurateRipData(data: d, toc: toc)
    }

    // MARK: Auslesen

    func cancel() { cancelFlag.set(); message = "Wird abgebrochen …" }

    func rip() {
        guard canRip, let toc, let drive else { return }
        if settings.outputFolder.isEmpty, !chooseFolder() { return }
        isRipping = true
        resultFolder = nil
        logFile = nil
        message = ""
        let flag = CancelFlag()
        cancelFlag = flag
        states = [:]
        for t in tracks where t.selected || settings.singleImage { states[t.number] = .waiting }
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "CD wird ausgelesen")
        let settings = self.settings, album = self.album, cover = self.cover, tracks = self.tracks
        let offset = self.offset(for: drive)
        let send: (RipEvent) -> Void = { event in
            DispatchQueue.main.async { MainActor.assumeIsolated { self.handle(event) } }
        }
        Task {
            var ar: AccurateRipData?
            if settings.useAccurateRip, !drive.isDemo { ar = await self.fetchAccurateRip(toc) }
            let arData = ar
            let result: Result<(URL, URL?, [TrackReport]), Error> = await withCheckedContinuation { c in
                self.driveQueue.async {
                    c.resume(returning: Result {
                        var tracks = tracks
                        let device: SectorReader
                        #if DEBUG
                        let demo = drive.isDemo
                        #else
                        let demo = false
                        #endif
                        if demo {
                            #if DEBUG
                            device = DemoCD()
                            #else
                            throw RipError.drive("Kein Laufwerk")
                            #endif
                        } else {
                            let cd = try CDDevice(drive: drive, useC2: settings.useC2, speed: settings.speed)
                            send(.message("ISRC-Codes lesen …"))
                            for i in tracks.indices where tracks[i].number > 0 {
                                if flag.isSet { throw CancellationError() }
                                tracks[i].isrc = cd.readISRC(track: tracks[i].number)
                            }
                            device = cd
                        }
                        let job = RipJob(toc: toc, tracks: tracks, album: album, settings: settings, device: device) {
                            try SystemEncoder.encode($0, pcm: $1, tags: $2, url: $3, settings: settings)
                        }
                        job.offset = offset ?? 0
                        job.cover = cover
                        job.smallCover = cover.flatMap(AppModel.smallCover)
                        job.accurateRip = arData
                        job.driveName = "\(drive.label) \(drive.revision)".trimmingCharacters(in: .whitespaces)
                        job.isCancelled = { flag.isSet }
                        job.onEvent = send
                        let folder = try job.run()
                        return (folder, job.createdFiles.last { $0.pathExtension == "log" }, job.reports)
                    })
                }
            }
            self.finish(result, drive: drive)
        }
    }

    private func handle(_ e: RipEvent) {
        guard isRipping, !cancelFlag.isSet else { return }
        switch e {
        case .message(let s): message = s
        case .trackStarted(let n): message = ""; states[n] = .working(0, "Lesen")
        case .progress(let n, let f, let s): states[n] = .working(f, s)
        case .trackFinished(let r): states[r.track.number] = .done(r.summary, r.verdict)
        }
    }

    private func finish(_ result: Result<(URL, URL?, [TrackReport]), Error>, drive: Drive) {
        isRipping = false
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        switch result {
        case .success(let (folder, log, reports)):
            for r in reports { states[r.track.number] = .done(r.summary, r.verdict) }
            resultFolder = folder
            logFile = log
            let bad = reports.filter { $0.verdict == .warning }.count
            message = bad == 0 ? "Fertig – alles ohne Lesefehler ausgelesen."
                : "Fertig – \(bad) Titel mit unsicheren Stellen, siehe Protokoll."
            NSSound(named: "Glass")?.play()
            if settings.ejectWhenDone, self.drive == drive { eject() }
        case .failure(let e):
            for (n, s) in states { if case .done = s { continue }; states[n] = .idle }
            if e is CancellationError {
                message = "Abgebrochen. Bereits fertige Titel bleiben erhalten."
            } else {
                message = ""
                errorText = e.localizedDescription
            }
        }
        // Während des Lesens entfernte oder gewechselte CD nachholen
        if self.drive == nil { clearDisc() } else if self.drive != drive { loadDisc() }
    }
}
