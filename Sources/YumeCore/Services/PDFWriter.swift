import AppKit
import Foundation
import PDFKit

public enum PDFWriterError: LocalizedError, Sendable {
    case noValidImages
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noValidImages:
            return "Nessuna immagine valida da convertire in PDF."
        case .writeFailed(let path):
            return "Impossibile scrivere il file PDF in \(path)."
        }
    }
}

/// Generates a multi-page `.pdf` document from downloaded manga page images using `PDFKit`.
public enum PDFWriter {
    public static func write(pages: [DownloadedPagePayload], to destinationURL: URL) throws {
        let sorted = pages.sorted { $0.index < $1.index }
        let pdf = PDFDocument()
        var inserted = 0

        for page in sorted {
            guard let img = NSImage(data: page.data),
                  let pdfPage = PDFPage(image: img) else {
                continue
            }
            pdf.insert(pdfPage, at: inserted)
            inserted += 1
        }

        guard inserted > 0 else {
            throw PDFWriterError.noValidImages
        }

        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        guard pdf.write(to: destinationURL) else {
            throw PDFWriterError.writeFailed(destinationURL.path)
        }
    }
}
