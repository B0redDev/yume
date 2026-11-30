import Foundation

public enum MangaStatus: Int, Codable, Hashable, Sendable {
    case ongoing = 0
    case completed = 1
    case hiatus = 2
    case canceled = 3
    case publishingFinished = 4
    case unknown = 5

    public var displayLabel: String {
        switch self {
        case .ongoing: return "In corso"
        case .completed, .publishingFinished: return "Completato"
        case .hiatus: return "In pausa"
        case .canceled: return "Cancellato"
        case .unknown: return "Sconosciuto"
        }
    }
}

public struct MangaSummary: Identifiable, Hashable, Codable, Sendable {
    public var id: String { "\(sourceKey)::\(link)" }
    public let sourceKey: String
    public let sourceName: String
    public let sourceLang: String
    public let name: String
    public let link: String
    public let imageUrl: String
    public let author: String?
    public let description: String?
    public let status: MangaStatus
    public let genres: [String]

    public init(
        sourceKey: String,
        sourceName: String,
        sourceLang: String,
        name: String,
        link: String,
        imageUrl: String = "",
        author: String? = nil,
        description: String? = nil,
        status: MangaStatus = .unknown,
        genres: [String] = []
    ) {
        self.sourceKey = sourceKey
        self.sourceName = sourceName
        self.sourceLang = sourceLang
        self.name = name
        self.link = link
        self.imageUrl = imageUrl
        self.author = author
        self.description = description
        self.status = status
        self.genres = genres
    }
}

private enum ChapterDateFormatter {
    private static let lock = NSLock()
    private static let formatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "it_IT")
        fmt.dateStyle = .medium
        fmt.timeStyle = .none
        return fmt
    }()

    static func format(raw: String?) -> String? {
        guard let raw, let ms = Double(raw), ms > 0 else { return nil }
        let seconds = ms > 10_000_000_000 ? ms / 1000.0 : ms
        let date = Date(timeIntervalSince1970: seconds)
        lock.lock()
        defer { lock.unlock() }
        return formatter.string(from: date)
    }
}

public struct ChapterInfo: Identifiable, Hashable, Codable, Sendable {
    public var id: String { url }
    public let name: String
    public let url: String
    public let dateUpload: String?
    public let scanlator: String?
    public let chapterNumber: Double?
    public let formattedDate: String?

    private static let chapterRegex = try? NSRegularExpression(
        pattern: #"(?i)(?:ch(?:apter)?|cap(?:itolo)?|ep(?:isode)?|#)\s*[:.]?\s*(\d+(?:[.,]\d+)?)"#
    )
    private static let fallbackNumberRegex = try? NSRegularExpression(
        pattern: #"(\d+(?:[.,]\d+)?)"#
    )

    private enum CodingKeys: String, CodingKey {
        case name
        case url
        case dateUpload
        case scanlator
        case chapterNumber
    }

    public init(
        name: String,
        url: String,
        dateUpload: String? = nil,
        scanlator: String? = nil,
        chapterNumber: Double? = nil
    ) {
        self.name = name
        self.url = url
        self.dateUpload = dateUpload
        self.scanlator = scanlator
        self.chapterNumber = chapterNumber ?? ChapterInfo.parseChapterNumber(from: name)
        self.formattedDate = ChapterDateFormatter.format(raw: dateUpload)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name = try container.decode(String.self, forKey: .name)
        let url = try container.decode(String.self, forKey: .url)
        let dateUpload = try container.decodeIfPresent(String.self, forKey: .dateUpload)
        let scanlator = try container.decodeIfPresent(String.self, forKey: .scanlator)
        let chapterNumber = try container.decodeIfPresent(Double.self, forKey: .chapterNumber)
        self.init(
            name: name,
            url: url,
            dateUpload: dateUpload,
            scanlator: scanlator,
            chapterNumber: chapterNumber
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(url, forKey: .url)
        try container.encodeIfPresent(dateUpload, forKey: .dateUpload)
        try container.encodeIfPresent(scanlator, forKey: .scanlator)
        try container.encodeIfPresent(chapterNumber, forKey: .chapterNumber)
    }

    public static func parseChapterNumber(from title: String) -> Double? {
        if let regex = chapterRegex,
           let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
           let range = Range(match.range(at: 1), in: title) {
            return Double(title[range].replacingOccurrences(of: ",", with: "."))
        }
        if let regex = fallbackNumberRegex,
           let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
           let range = Range(match.range(at: 1), in: title) {
            return Double(title[range].replacingOccurrences(of: ",", with: "."))
        }
        return nil
    }
}

public struct MangaDetail: Codable, Sendable {
    public let name: String
    public let link: String
    public let imageUrl: String
    public let author: String
    public let artist: String
    public let description: String
    public let genres: [String]
    public let status: MangaStatus
    public let chapters: [ChapterInfo]

    public init(
        name: String,
        link: String,
        imageUrl: String = "",
        author: String = "",
        artist: String = "",
        description: String = "",
        genres: [String] = [],
        status: MangaStatus = .unknown,
        chapters: [ChapterInfo] = []
    ) {
        self.name = name
        self.link = link
        self.imageUrl = imageUrl
        self.author = author
        self.artist = artist
        self.description = description
        self.genres = genres
        self.status = status
        self.chapters = chapters
    }
}

public struct MangaPageResult: Sendable {
    public let list: [MangaSummary]
    public let hasNextPage: Bool

    public init(list: [MangaSummary], hasNextPage: Bool) {
        self.list = list
        self.hasNextPage = hasNextPage
    }
}

public struct PageItem: Identifiable, Hashable, Sendable {
    public var id: String { "\(index)::\(url)" }
    public let index: Int
    public let url: String
    public let headers: [String: String]

    public init(index: Int, url: String, headers: [String: String] = [:]) {
        self.index = index
        self.url = url
        self.headers = headers
    }
}
