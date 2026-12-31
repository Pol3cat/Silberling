import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum Net {
    /// Lädt eine Adresse. Ist der Server überlastet oder die Verbindung gestört, folgen weitere Versuche.
    /// Bei 404 kommt nil zurück.
    static func load(_ url: URL, service: String, attempts: Int = 4) async throws -> Data? {
        var reason = ""
        for i in 0..<attempts {
            if i > 0 { try await Task.sleep(nanoseconds: UInt64(i) * 2_000_000_000) }
            do {
                let (data, response) = try await URLSession.shared.data(for: MusicBrainz.request(url))
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                switch status {
                case 200: return data
                case 404: return nil
                case 429, 500...599: reason = "\(service) ist gerade überlastet (Fehler \(status))."
                default: throw RipError.network("\(service) lehnt die Anfrage ab (Fehler \(status)).")
                }
            } catch let e as URLError {
                switch e.code {
                case .notConnectedToInternet: throw RipError.network("Keine Internetverbindung.")
                case .timedOut: reason = "\(service) antwortet nicht."
                default: reason = "\(service) ist nicht erreichbar (\(e.localizedDescription))"
                }
            }
        }
        throw RipError.network(reason)
    }

    static func url(_ address: String, _ query: [String: String]) -> URL {
        var c = URLComponents(string: address)!
        c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return c.url!
    }
}

/// Weitere Quelle für Titel und Cover, ohne Anmeldung nutzbar.
enum Deezer {
    struct Found: Decodable { var data: [Hit] }
    struct Artist: Decodable { var name: String? }
    struct Hit: Decodable { var id: Int; var title: String?; var cover_xl: String?; var nb_tracks: Int?; var artist: Artist? }
    struct Album: Decodable {
        struct Tracks: Decodable { var data: [Track] }
        struct Track: Decodable { var title: String?; var duration: Double?; var artist: Artist? }
        struct Genres: Decodable { struct Genre: Decodable { var name: String? }; var data: [Genre] }
        var id: Int
        var title: String?
        var cover_xl: String?
        var release_date: String?
        var artist: Artist?
        var genres: Genres?
        var tracks: Tracks?
    }

    static func hits(_ text: String) async throws -> [Hit] {
        guard let d = try await Net.load(Net.url("https://api.deezer.com/search/album", ["q": text, "limit": "25"]), service: "Deezer", attempts: 2)
        else { return [] }
        return try JSONDecoder().decode(Found.self, from: d).data
    }

    static func search(_ text: String, toc: DiscTOC) async throws -> [ReleaseCandidate] {
        var out: [ReleaseCandidate] = []
        for h in try await hits(text).filter({ $0.nb_tracks == toc.audioTracks.count }).prefix(5) {
            guard let url = URL(string: "https://api.deezer.com/album/\(h.id)"),
                  let d = try? await Net.load(url, service: "Deezer", attempts: 2),
                  let c = try? parse(d, toc: toc) else { continue }
            out.append(c)
        }
        return out
    }

    static func parse(_ data: Data, toc: DiscTOC) throws -> ReleaseCandidate? {
        let a = try JSONDecoder().decode(Album.self, from: data)
        let songs = a.tracks?.data ?? []
        guard songs.count == toc.audioTracks.count else { return nil }
        var album = AlbumInfo()
        album.title = a.title ?? ""
        album.artist = a.artist?.name ?? ""
        album.year = String((a.release_date ?? "").prefix(4))
        album.genre = a.genres?.data.first?.name ?? ""
        var names: [Int: (title: String, artist: String)] = [:]
        for (t, s) in zip(toc.audioTracks, songs) { names[t.number] = (s.title ?? "", s.artist?.name ?? "") }
        return ReleaseCandidate(id: "deezer-\(a.id)", groupID: "", album: album, detail: album.year, tracks: names,
                                hasFrontCover: a.cover_xl != nil, fittingTracks: toc.fitting(lengths: songs.map { $0.duration ?? 0 }),
                                coverURL: a.cover_xl.flatMap(URL.init(string:)), source: "Deezer")
    }
}

/// Sucht ein Cover nach Interpret und Album: erst Apple Music, dann Deezer.
enum CoverSearch {
    static func find(artist: String, album: String) async -> Data? {
        let query = "\(artist) \(album)".trimmingCharacters(in: .whitespaces)
        guard !album.isEmpty else { return nil }
        var addresses: [String] = []
        if let hits = try? await AppleSearch.covers(query),
           let h = hits.first(where: { matches(artist, album, $0.artist, $0.album) }) { addresses.append(h.address) }
        for a in addresses { if let u = URL(string: a), let d = await MusicBrainz.image(u) { return d } }
        if let hits = try? await Deezer.hits(query),
           let h = hits.first(where: { matches(artist, album, $0.artist?.name ?? "", $0.title ?? "") }),
           let u = h.cover_xl.flatMap(URL.init(string:)) { return await MusicBrainz.image(u) }
        return nil
    }

    /// Nur Treffer, deren Name wirklich passt – lieber kein Cover als ein falsches.
    static func matches(_ artist: String, _ album: String, _ foundArtist: String, _ foundAlbum: String) -> Bool {
        func plain(_ s: String) -> String {
            String(s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased().filter { $0.isLetter || $0.isNumber })
        }
        func same(_ a: String, _ b: String) -> Bool {
            if a == b { return true }
            return min(a.count, b.count) >= 5 && (a.contains(b) || b.contains(a))
        }
        let various = ["", "verschiedeneinterpreten", "variousartists"]
        let a = plain(artist), f = plain(foundArtist)
        return same(plain(album), plain(foundAlbum)) && (various.contains(a) || same(a, f))
    }
}
