import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct ReleaseCandidate: Identifiable, Equatable {
    var id: String
    var groupID: String
    var album: AlbumInfo
    var detail: String                        // "2004, DE, Label"
    var tracks: [Int: (title: String, artist: String)]
    var hasFrontCover: Bool
    var isExact = false                       // Kennung der CD stimmt überein
    var fittingTracks = 0                     // Titel, deren Länge zur CD passt
    var fitsLengths: Bool { fittingTracks > 0 && fittingTracks * 4 >= tracks.count * 3 }
    var coverURL: URL?
    var source = "MusicBrainz"

    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.album.discNumber == b.album.discNumber }
}

enum MusicBrainz {
    /// MusicBrainz bittet um eine Kontaktadresse. Der Nutzer trägt sie unter Einstellungen > Titeldaten ein.
    static var contact = ""

    /// Die Kontaktadresse geht nur an MusicBrainz, nicht an die anderen Dienste.
    static func userAgent(for url: URL) -> String {
        let host = url.host ?? ""
        let address = String(contact.filter { $0.isASCII && !$0.isWhitespace && !$0.isNewline && !"()".contains($0) })
        guard host == "musicbrainz.org" || host.hasSuffix(".musicbrainz.org"), !address.isEmpty else { return "Silberling/1.0" }
        return "Silberling/1.0 ( \(address) )"
    }

    static func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.setValue(userAgent(for: url), forHTTPHeaderField: "User-Agent")
        return r
    }

    static func url(for toc: DiscTOC) -> URL {
        URL(string: "https://musicbrainz.org/ws/2/discid/\(toc.musicBrainzID)"
            + "?fmt=json&cdstubs=no&inc=recordings+artist-credits+labels+release-groups&toc=\(toc.musicBrainzTOC)")!
    }

    static func lookup(toc: DiscTOC) async throws -> [ReleaseCandidate] {
        guard let data = try await Net.load(url(for: toc), service: "MusicBrainz") else { return [] }
        return try parse(data, toc: toc)
    }

    static func cover(for release: ReleaseCandidate) async -> Data? {
        if let url = release.coverURL, let data = await image(url) { return data }
        if release.source != "MusicBrainz" {
            return await CoverSearch.find(artist: release.album.artist, album: release.album.title)
        }
        var addresses = ["https://coverartarchive.org/release/\(release.id)/front-1200"]
        if !release.groupID.isEmpty {
            addresses.append("https://coverartarchive.org/release-group/\(release.groupID)/front-1200")
        }
        for a in addresses {
            if let url = URL(string: a), let data = await image(url) { return data }
        }
        return await CoverSearch.find(artist: release.album.isCompilation ? "" : release.album.artist, album: release.album.title)
    }

    static func image(_ url: URL) async -> Data? {
        guard let (data, response) = try? await URLSession.shared.data(for: request(url)),
              (response as? HTTPURLResponse)?.statusCode == 200, ImageKind(data) != nil else { return nil }
        return data
    }

    /// Suche nach Namen. Liefert nur Ausgaben mit passender Titelzahl.
    static func search(_ text: String, toc: DiscTOC) async throws -> [ReleaseCandidate] {
        var c = URLComponents(string: "https://musicbrainz.org/ws/2/release")!
        let plain = String(text.map { $0.isLetter || $0.isNumber ? $0 : " " })
        c.queryItems = [URLQueryItem(name: "query", value: plain), URLQueryItem(name: "fmt", value: "json"),
                        URLQueryItem(name: "limit", value: "25")]
        guard let data = try await Net.load(c.url!, service: "MusicBrainz") else { return [] }
        let count = toc.audioTracks.count
        let hits = (try JSONDecoder().decode(Reply.self, from: data).releases ?? [])
            .filter { ($0.media ?? []).contains { $0.trackCount == count } }.prefix(4)
        var out: [ReleaseCandidate] = []
        for h in hits {
            try await Task.sleep(nanoseconds: 1_100_000_000)      // MusicBrainz erlaubt eine Anfrage pro Sekunde
            guard let url = URL(string: "https://musicbrainz.org/ws/2/release/\(h.id)?fmt=json&inc=recordings+artist-credits+labels+release-groups+discids"),
                  let d = try? await Net.load(url, service: "MusicBrainz"),
                  let r = try? JSONDecoder().decode(Release.self, from: d) else { continue }
            out += (r.media ?? []).filter { ($0.trackCount ?? $0.tracks?.count) == count }
                .map { candidate(r, $0, toc: toc, exact: false) }
        }
        return out
    }

    // MARK: Antwort auswerten

    private struct Reply: Decodable { var releases: [Release]? }
    private struct Release: Decodable {
        var id: String
        var title: String
        var date: String?
        var country: String?
        var barcode: String?
        var media: [Medium]?
        var artistCredit: [Credit]?
        var labelInfo: [LabelInfo]?
        var releaseGroup: Group?
        var coverArtArchive: Cover?
        enum CodingKeys: String, CodingKey {
            case id, title, date, country, barcode, media
            case artistCredit = "artist-credit", labelInfo = "label-info"
            case releaseGroup = "release-group", coverArtArchive = "cover-art-archive"
        }
    }
    private struct Cover: Decodable { var front: Bool? }
    private struct Group: Decodable {
        var id: String
        var firstReleaseDate: String?
        var secondaryTypes: [String]?
        enum CodingKeys: String, CodingKey {
            case id, firstReleaseDate = "first-release-date", secondaryTypes = "secondary-types"
        }
    }
    private struct LabelInfo: Decodable { struct Label: Decodable { var name: String? }; var label: Label? }
    private struct Credit: Decodable {
        struct Artist: Decodable { var id: String?; var name: String? }
        var name: String?
        var joinphrase: String?
        var artist: Artist?
    }
    private struct Medium: Decodable {
        struct Disc: Decodable { var id: String }
        struct Track: Decodable {
            struct Recording: Decodable { var title: String?; var artistCredit: [Credit]?
                enum CodingKeys: String, CodingKey { case title, artistCredit = "artist-credit" } }
            var position: Int?
            var title: String?
            var length: Double?
            var artistCredit: [Credit]?
            var recording: Recording?
            enum CodingKeys: String, CodingKey { case position, title, length, recording, artistCredit = "artist-credit" }
        }
        var position: Int?
        var format: String?
        var discs: [Disc]?
        var tracks: [Track]?
        var trackCount: Int?
        enum CodingKeys: String, CodingKey { case position, format, discs, tracks, trackCount = "track-count" }
    }

    private static let variousArtists = "89ad4ac3-39f7-470e-963a-56509c546377"

    private static func text(_ credits: [Credit]?) -> String {
        (credits ?? []).map { ($0.name ?? $0.artist?.name ?? "") + ($0.joinphrase ?? "") }.joined()
    }

    private static func candidate(_ r: Release, _ m: Medium, toc: DiscTOC, exact: Bool) -> ReleaseCandidate {
        var album = AlbumInfo()
        album.title = r.title
        album.artist = text(r.artistCredit)
        album.year = String((r.releaseGroup?.firstReleaseDate ?? r.date ?? "").prefix(4))
        if album.year.isEmpty { album.year = String((r.date ?? "").prefix(4)) }
        album.discNumber = m.position ?? 1
        album.discCount = max(1, (r.media ?? []).count)
        album.releaseID = r.id
        album.isCompilation = r.artistCredit?.first?.artist?.id == variousArtists
        if album.isCompilation { album.artist = "Verschiedene Interpreten" }
        var tracks: [Int: (title: String, artist: String)] = [:]
        for (i, t) in (m.tracks ?? []).enumerated() {
            tracks[t.position ?? i + 1] = (t.title ?? t.recording?.title ?? "",
                                           text(t.artistCredit ?? t.recording?.artistCredit))
        }
        let label = r.labelInfo?.compactMap { $0.label?.name }.first
        var detail = [r.date, r.country, label].compactMap { $0 }.filter { !$0.isEmpty }
        if album.discCount > 1 { detail.append("CD \(album.discNumber) von \(album.discCount)") }
        let lengths = (m.tracks ?? []).map { ($0.length ?? 0) / 1000 }
        return ReleaseCandidate(id: r.id, groupID: r.releaseGroup?.id ?? "", album: album,
                                detail: detail.joined(separator: ", "), tracks: tracks,
                                hasFrontCover: r.coverArtArchive?.front ?? false,
                                isExact: exact, fittingTracks: toc.fitting(lengths: lengths))
    }

    static func parse(_ data: Data, toc: DiscTOC) throws -> [ReleaseCandidate] {
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        let id = toc.musicBrainzID
        let session = toc.tracks.first?.session
        let count = toc.tracks.filter { $0.session == session }.count
        var exact: [ReleaseCandidate] = [], similar: [ReleaseCandidate] = []
        for r in reply.releases ?? [] {
            let media = r.media ?? []
            let hit = media.first { ($0.discs ?? []).contains { $0.id == id } }
            guard let m = hit ?? media.first(where: { ($0.trackCount ?? $0.tracks?.count) == count }) else { continue }
            let c = candidate(r, m, toc: toc, exact: hit != nil)
            if hit != nil { exact.append(c) } else { similar.append(c) }
        }
        let list = exact.isEmpty ? similar : exact
        // Ausgaben mit Cover zuerst, sonst Reihenfolge von MusicBrainz
        return list.filter(\.hasFrontCover) + list.filter { !$0.hasFrontCover }
    }
}
