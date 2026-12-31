import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Suche im Katalog von Apple Music/iTunes. Kennt viele deutsche Hörspiele, die bei MusicBrainz fehlen.
enum AppleSearch {
    private struct Reply: Decodable { var results: [Item] }
    private struct Item: Decodable {
        var wrapperType: String?
        var collectionId: Int?
        var collectionName: String?
        var artistName: String?
        var collectionArtistName: String?
        var artworkUrl100: String?
        var releaseDate: String?
        var primaryGenreName: String?
        var trackCount: Int?
        var trackName: String?
        var trackNumber: Int?
        var trackTimeMillis: Double?
        var discNumber: Int?
        var discCount: Int?
    }

    static func search(_ text: String, toc: DiscTOC) async throws -> [ReleaseCandidate] {
        let albums = try await load("https://itunes.apple.com/search",
                                    ["term": text, "country": "DE", "lang": "de_de", "media": "music", "entity": "album", "limit": "25"])
        let count = toc.audioTracks.count
        // Alben mit gleicher Titelzahl zuerst; längere können Boxen mit mehreren CDs sein
        let list = albums.results.filter { ($0.trackCount ?? 0) >= count }
            .sorted { ($0.trackCount == count ? 0 : 1) < ($1.trackCount == count ? 0 : 1) }
        let ids = list.compactMap(\.collectionId).prefix(8)
        guard !ids.isEmpty else { return [] }
        let data = try await loadData("https://itunes.apple.com/lookup",
                                      ["id": ids.map(String.init).joined(separator: ","), "country": "DE",
                                       "lang": "de_de", "entity": "song", "limit": "200"])
        return try parse(data, toc: toc)
    }

    static func covers(_ text: String) async throws -> [(artist: String, album: String, address: String)] {
        try await load("https://itunes.apple.com/search", ["term": text, "country": "DE", "media": "music", "entity": "album", "limit": "10"])
            .results.compactMap { r in
                r.artworkUrl100.map { (r.artistName ?? "", r.collectionName ?? "", $0.replacingOccurrences(of: "100x100bb", with: "1200x1200bb")) }
            }
    }

    static func parse(_ data: Data, toc: DiscTOC) throws -> [ReleaseCandidate] {
        let items = try JSONDecoder().decode(Reply.self, from: data).results
        let count = toc.audioTracks.count
        var out: [ReleaseCandidate] = []
        for a in items where a.wrapperType == "collection" {
            let songs = items.filter { $0.wrapperType == "track" && $0.collectionId == a.collectionId }
            for (disc, tracks) in Dictionary(grouping: songs, by: { $0.discNumber ?? 1 }) where tracks.count == count {
                let sorted = tracks.sorted { ($0.trackNumber ?? 0) < ($1.trackNumber ?? 0) }
                var album = AlbumInfo()
                album.title = a.collectionName ?? ""
                album.artist = a.artistName ?? ""
                album.year = String((a.releaseDate ?? "").prefix(4))
                album.genre = a.primaryGenreName ?? ""
                album.discNumber = disc
                album.discCount = max(disc, sorted.first?.discCount ?? 1)
                var names: [Int: (title: String, artist: String)] = [:]
                for (t, s) in zip(toc.audioTracks, sorted) { names[t.number] = (s.trackName ?? "", s.artistName ?? "") }
                let art = a.artworkUrl100?.replacingOccurrences(of: "100x100bb", with: "1200x1200bb")
                let detail = [album.year, album.discCount > 1 ? "CD \(disc) von \(album.discCount)" : ""].filter { !$0.isEmpty }
                out.append(ReleaseCandidate(
                    id: "apple-\(a.collectionId ?? 0)-\(disc)", groupID: "", album: album,
                    detail: detail.joined(separator: ", "), tracks: names, hasFrontCover: art != nil,
                    fittingTracks: toc.fitting(lengths: sorted.map { ($0.trackTimeMillis ?? 0) / 1000 }),
                    coverURL: art.flatMap(URL.init(string:)), source: "Apple Music"))
            }
        }
        return out
    }

    private static func load(_ address: String, _ query: [String: String]) async throws -> Reply {
        try JSONDecoder().decode(Reply.self, from: try await loadData(address, query))
    }

    private static func loadData(_ address: String, _ query: [String: String]) async throws -> Data {
        guard let data = try await Net.load(Net.url(address, query), service: "Apple Music", attempts: 2) else {
            throw RipError.network("Apple Music ist nicht erreichbar.")
        }
        return data
    }
}
