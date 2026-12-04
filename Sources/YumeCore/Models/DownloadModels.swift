import Foundation

public enum ExportFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case cbz
    case pdf
    case folder

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cbz: return "CBZ"
        case .pdf: return "PDF"
        case .folder: return L10n.text("Folder")
        }
    }

    public var fileExtension: String {
        switch self {
        case .cbz: return "cbz"
        case .pdf: return "pdf"
        case .folder: return ""
        }
    }
}

public enum DownloadState: Equatable, Codable, Sendable {
    case queued
    case fetchingPages
    case downloading
    case packaging
    case paused
    case completed
    case failed(String)

    public var isActive: Bool {
        switch self {
        case .queued, .fetchingPages, .downloading, .packaging:
            return true
        default:
            return false
        }
    }

    public var isTerminalCompleted: Bool {
        if case .completed = self { return true }
        return false
    }

    public var statusText: String {
        switch self {
        case .queued: return L10n.text("Queued")
        case .fetchingPages: return L10n.text("Loading pages…")
        case .downloading: return L10n.text("Downloading")
        case .packaging: return L10n.text("Packaging…")
        case .paused: return L10n.text("Paused")
        case .completed: return L10n.text("Completed")
        case .failed(let msg): return msg
        }
    }
}

public struct DownloadTaskItem: Identifiable, Codable, Sendable {
    public let id: String
    public let sourceKey: String
    public let sourceName: String
    public let mangaTitle: String
    public let mangaLink: String
    public let coverUrl: String
    public let chapterName: String
    public let chapterUrl: String
    public var format: ExportFormat
    public var state: DownloadState
    public var author: String
    // Transient: a restart always begins again at the first page, so none of this is persisted.
    public var pagesDone: Int = 0
    public var totalPages: Int = 0
    public var bytesPerSecond: Double = 0
    public var totalBytesDownloaded: Int64 = 0
    public var outputPath: String?
    public let createdAt: Date

    private enum CodingKeys: String, CodingKey {
        case id, sourceKey, sourceName, mangaTitle, mangaLink, coverUrl
        case chapterName, chapterUrl, format, state, author, createdAt
    }

    public init(
        sourceKey: String,
        sourceName: String,
        mangaTitle: String,
        mangaLink: String,
        coverUrl: String,
        chapterName: String,
        chapterUrl: String,
        format: ExportFormat,
        author: String = ""
    ) {
        self.id = "\(sourceKey)::\(chapterUrl)"
        self.sourceKey = sourceKey
        self.sourceName = sourceName
        self.mangaTitle = mangaTitle
        self.mangaLink = mangaLink
        self.coverUrl = coverUrl
        self.chapterName = chapterName
        self.chapterUrl = chapterUrl
        self.format = format
        self.state = .queued
        self.author = author
        self.createdAt = Date()
    }

    public var progress: Double {
        guard totalPages > 0 else {
            if case .completed = state { return 1.0 }
            return 0.0
        }
        return min(1.0, Double(pagesDone) / Double(totalPages))
    }

    public var formattedSpeed: String {
        guard bytesPerSecond > 0 else { return "—" }
        let mb = bytesPerSecond / (1024.0 * 1024.0)
        if mb >= 1.0 {
            return String(format: "%.1f MB/s", locale: Locale.current, mb)
        }
        let kb = bytesPerSecond / 1024.0
        return String(format: "%.0f KB/s", locale: Locale.current, kb)
    }
}

public struct LocalDownloadRecord: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let sourceKey: String
    public let sourceName: String
    public let mangaTitle: String
    public let chapterName: String
    public let chapterUrl: String
    public let format: ExportFormat
    public let outputPath: String
    public let fileSizeBytes: Int64
    public let pageCount: Int
    public let downloadedAt: Date
    public let coverUrl: String?

    public init(
        id: String,
        sourceKey: String,
        sourceName: String,
        mangaTitle: String,
        chapterName: String,
        chapterUrl: String,
        format: ExportFormat,
        outputPath: String,
        fileSizeBytes: Int64,
        pageCount: Int,
        downloadedAt: Date = Date(),
        coverUrl: String? = nil
    ) {
        self.id = id
        self.sourceKey = sourceKey
        self.sourceName = sourceName
        self.mangaTitle = mangaTitle
        self.chapterName = chapterName
        self.chapterUrl = chapterUrl
        self.format = format
        self.outputPath = outputPath
        self.fileSizeBytes = fileSizeBytes
        self.pageCount = pageCount
        self.downloadedAt = downloadedAt
        self.coverUrl = coverUrl
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    /// Same chapter (same id, so reading progress carries over), new location.
    func relinked(to candidate: DownloadRelinkCandidate) -> LocalDownloadRecord {
        LocalDownloadRecord(
            id: id, sourceKey: sourceKey, sourceName: sourceName, mangaTitle: mangaTitle,
            chapterName: chapterName, chapterUrl: chapterUrl,
            format: candidate.format, outputPath: candidate.url.path,
            fileSizeBytes: candidate.fileSizeBytes, pageCount: candidate.pageCount,
            downloadedAt: downloadedAt, coverUrl: coverUrl
        )
    }
}
