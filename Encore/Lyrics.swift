import Foundation

struct LyricWord: Equatable {
    let text: String
    let start: TimeInterval
}

struct LyricLine: Identifiable, Equatable {
    let id: Int
    let time: TimeInterval
    let end: TimeInterval
    let text: String
    let words: [LyricWord]
}

enum LyricsState: Equatable {
    case loading
    case synced([LyricLine])
    case unavailable
}

/// Finds time-synced lyrics on LRCLIB (lrclib.net), a free community database.
enum LyricsService {
    private struct Record: Decodable {
        let duration: Double?
        let syncedLyrics: String?
    }

    /// Throws only when LRCLIB can't be reached. A song without lyrics returns .unavailable.
    static func find(for track: Track) async throws -> LyricsState {
        // Adverts and podcasts don't have lyrics.
        guard !track.id.hasPrefix("spotify:ad"), !track.id.hasPrefix("spotify:episode") else {
            return .unavailable
        }

        // Start both lookups together, so a miss on the first doesn't add a second wait.
        async let exactMatch = fetch(Record.self, from: "get", [
            "track_name": track.title,
            "artist_name": track.artist,
            "duration": String(Int(track.duration.rounded()))
        ])
        // Spotify adds things like "- Remastered 2011" to titles, so search without them.
        async let searchResults = fetch([Record].self, from: "search", [
            "track_name": simplified(track.title),
            "artist_name": track.artist
        ])

        if let exact = try? await exactMatch, let lines = lines(in: exact) { return .synced(lines) }
        let results = try await searchResults ?? []

        // Another version of the song would be out of time, so the length has to match.
        func difference(_ record: Record) -> Double {
            abs((record.duration ?? .infinity) - track.duration)
        }
        let closest = results
            .filter { lines(in: $0) != nil && difference($0) <= 3 }
            .min { difference($0) < difference($1) }

        if let lines = lines(in: closest) { return .synced(lines) }
        return .unavailable
    }

    private static func lines(in record: Record?) -> [LyricLine]? {
        guard let text = record?.syncedLyrics else { return nil }
        let lines = parse(text)
        return lines.isEmpty ? nil : lines
    }

    private static func fetch<Value: Decodable>(
        _ type: Value.Type,
        from endpoint: String,
        _ parameters: [String: String]
    ) async throws -> Value? {
        var components = URLComponents(string: "https://lrclib.net/api/\(endpoint)")
        components?.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents leaves "+" alone, but servers read it as a space.
        let query = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components?.percentEncodedQuery = query
        guard let url = components?.url else { return nil }

        var request = URLRequest(url: url, timeoutInterval: 20)
        // Songs you've played before load from this Mac instead of the internet.
        request.cachePolicy = .returnCacheDataElseLoad
        request.setValue("Encore/1.0 (personal Mac app)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        // Don't remember a miss, because someone may add the lyrics later.
        if code != 200 { URLCache.shared.removeCachedResponse(for: request) }
        if code == 404 { return nil }
        guard code == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(type, from: data)
    }

    /// "Song - Remastered 2011" and "Song (feat. Someone)" both become "Song".
    static func simplified(_ title: String) -> String {
        var result = title
        if let dash = result.range(of: " - ") {
            result = String(result[..<dash.lowerBound])
        }
        result = result.replacingOccurrences(
            of: "\\s*[(\\[](feat|ft|with|from)\\b[^)\\]]*[)\\]]",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        result = result.trimmingCharacters(in: .whitespaces)
        return result.isEmpty ? title : result
    }

    /// Reads the LRC format, where each line starts with its time, like "[01:23.45]Words".
    static func parse(_ text: String) -> [LyricLine] {
        var found: [(time: TimeInterval, text: String)] = []

        for rawLine in text.components(separatedBy: .newlines) {
            var rest = rawLine.trimmingCharacters(in: .whitespaces)
            var times: [TimeInterval] = []

            // A repeated line can have several times in front of it.
            while rest.hasPrefix("["), let end = rest.firstIndex(of: "]") {
                guard let time = seconds(in: rest[rest.index(after: rest.startIndex)..<end]) else { break }
                times.append(time)
                rest = String(rest[rest.index(after: end)...]).trimmingCharacters(in: .whitespaces)
            }

            for time in times { found.append((time: time, text: rest)) }
        }

        found.sort { $0.time < $1.time }

        // Blank lines are instrumental gaps. Show one note for each gap.
        var merged: [(time: TimeInterval, text: String)] = []
        for item in found {
            let words = item.text.isEmpty ? "♪" : item.text
            if words == "♪", merged.last?.text == "♪" { continue }
            merged.append((time: item.time, text: words))
        }

        var lines: [LyricLine] = []
        for (index, item) in merged.enumerated() {
            let end = index + 1 < merged.count ? merged[index + 1].time : item.time + 6
            let words = timedWords(in: item.text, from: item.time, to: end)
            guard !words.isEmpty else { continue }
            lines.append(LyricLine(
                id: lines.count,
                time: item.time,
                end: end,
                text: words.map(\.text).joined(separator: " "),
                words: words
            ))
        }
        if lines.last?.text == "♪" { lines.removeLast() }
        return lines
    }

    /// Works out when each word is sung.
    static func timedWords(in text: String, from start: TimeInterval, to end: TimeInterval) -> [LyricWord] {
        // Some songs have a time for every word, like "<00:12.30>Hello <00:12.80>there".
        if text.contains("<") {
            var words: [LyricWord] = []
            var time = start
            for piece in text.components(separatedBy: "<") {
                var content = piece[...]
                if let close = piece.firstIndex(of: ">"), let exact = seconds(in: piece[..<close]) {
                    time = exact
                    content = piece[piece.index(after: close)...]
                }
                for word in content.split(separator: " ") {
                    words.append(LyricWord(text: String(word), start: time))
                }
            }
            return words
        }

        // Most only have a time for each line, so estimate: longer words take longer to sing.
        let parts = text.split(separator: " ").map(String.init)
        let length = min((end - start) * 0.82, Double(parts.count) * 0.8)
        let total = Double(parts.reduce(0) { $0 + $1.count + 2 })
        var sung = 0.0
        return parts.map { part in
            let word = LyricWord(text: part, start: start + length * sung / total)
            sung += Double(part.count + 2)
            return word
        }
    }

    /// Reads "01:23.45" as 83.45 seconds.
    private static func seconds(in tag: Substring) -> TimeInterval? {
        let parts = tag.split(separator: ":")
        guard parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]) else {
            return nil
        }
        return minutes * 60 + seconds
    }
}
