import Foundation

public enum DownloadRelinkError: Error, Equatable, LocalizedError {
    case recordNotFound
    case targetNotFound(path: String)
    case unsupportedItem(name: String)
    case unreadable(name: String, reason: String)
    case alreadyLinked(chapterName: String)

    public var errorDescription: String? {
        switch self {
        case .recordNotFound:
            L10n.text("This chapter is no longer in the downloads list.")
        case .targetNotFound(let path):
            L10n.text("Nothing found at \(path).")
        case .unsupportedItem(let name):
            L10n.text("\(name) isn't a CBZ, a PDF, or a folder of images.")
        case .unreadable(let name, let reason):
            L10n.text("Couldn't read \(name): \(reason)")
        case .alreadyLinked(let chapterName):
            L10n.text("This file is already linked to \(chapterName).")
        }
    }
}

/// A file or folder the user picked, already checked and measured.
public struct DownloadRelinkCandidate: Sendable, Equatable {
    public let url: URL
    public let format: ExportFormat
    public let pageCount: Int
    public let fileSizeBytes: Int64
}

enum DownloadRelinkInspector {
    /// Only I/O, no manager state: runs in a detached task.
    static func inspect(_ url: URL) throws -> DownloadRelinkCandidate {
        let url = url.standardizedFileURL
        let name = url.lastPathComponent
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw DownloadRelinkError.targetNotFound(path: url.path)
        }

        let format: ExportFormat
        let pageCount: Int
        do {
            if isDirectory.boolValue {
                format = .folder
                pageCount = try FolderChapterReader.listImageURLs(at: url).count
            } else {
                switch url.pathExtension.lowercased() {
                case "cbz", "zip":
                    format = .cbz
                    pageCount = try CBZReader.listImageEntries(at: url).count
                case "pdf":
                    format = .pdf
                    pageCount = try PDFChapterReader.pageCount(at: url)
                default:
                    throw DownloadRelinkError.unsupportedItem(name: name)
                }
            }
        } catch let error as DownloadRelinkError {
            throw error
        } catch {
            throw DownloadRelinkError.unreadable(name: name, reason: error.localizedDescription)
        }

        guard pageCount > 0 else {
            throw DownloadRelinkError.unreadable(
                name: name,
                reason: ChapterReaderError.noReadablePages.localizedDescription
            )
        }
        return DownloadRelinkCandidate(
            url: url, format: format, pageCount: pageCount,
            fileSizeBytes: DownloadManager.fileSizeBytes(at: url)
        )
    }
}
