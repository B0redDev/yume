import Foundation
import zlib

public struct DownloadedPagePayload: Sendable {
    public let index: Int
    public let fileExtension: String
    public let data: Data

    public init(index: Int, fileExtension: String, data: Data) {
        self.index = index
        self.fileExtension = fileExtension
        self.data = data
    }
}

public struct ComicMetadata: Sendable {
    public let series: String
    public let chapter: String
    public let writer: String
    public let sourceName: String

    public init(series: String, chapter: String, writer: String = "", sourceName: String = "") {
        self.series = series
        self.chapter = chapter
        self.writer = writer
        self.sourceName = sourceName
    }
}

/// Pure Swift standard ZIP writer (STORE method, `zlib` CRC32) for `.cbz` manga archives.
public enum CBZWriter {
    private struct EntryRecord {
        let nameData: Data
        let crc32: UInt32
        let size: UInt32
        let localHeaderOffset: UInt32
    }

    public static func write(
        pages: [DownloadedPagePayload],
        metadata: ComicMetadata?,
        to destinationURL: URL
    ) throws {
        var archive = Data()
        var records: [EntryRecord] = []

        let sorted = pages.sorted { $0.index < $1.index }
        let (dosTime, dosDate) = currentDOSTimeAndDate()

        var entries: [(name: String, data: Data)] = sorted.enumerated().map { idx, page in
            let ext = page.fileExtension.isEmpty ? "jpg" : page.fileExtension
            let name = String(format: "%03d.%@", idx + 1, ext)
            return (name, page.data)
        }

        if let metadata {
            let xml = buildComicInfoXML(metadata: metadata, pageCount: sorted.count)
            if let xmlData = xml.data(using: .utf8) {
                entries.append(("ComicInfo.xml", xmlData))
            }
        }

        for entry in entries {
            guard let nameData = entry.name.data(using: .utf8) else { continue }
            let crc = computeCRC32(entry.data)
            let size = UInt32(entry.data.count)
            let offset = UInt32(archive.count)

            // Local file header (30 bytes + filename)
            archive.appendLE(UInt32(0x04034B50))
            archive.appendLE(UInt16(20))          // version needed
            archive.appendLE(UInt16(0x0800))      // UTF-8 filename flag
            archive.appendLE(UInt16(0))           // compression method: 0 (STORE)
            archive.appendLE(dosTime)
            archive.appendLE(dosDate)
            archive.appendLE(crc)
            archive.appendLE(size)                // compressed size
            archive.appendLE(size)                // uncompressed size
            archive.appendLE(UInt16(nameData.count))
            archive.appendLE(UInt16(0))           // extra field length
            archive.append(nameData)
            archive.append(entry.data)

            records.append(EntryRecord(
                nameData: nameData,
                crc32: crc,
                size: size,
                localHeaderOffset: offset
            ))
        }

        let centralDirectoryOffset = UInt32(archive.count)
        for rec in records {
            // Central directory file header (46 bytes + filename)
            archive.appendLE(UInt32(0x02014B50))
            archive.appendLE(UInt16(0x031E))      // version made by (UNIX)
            archive.appendLE(UInt16(20))          // version needed
            archive.appendLE(UInt16(0x0800))      // UTF-8
            archive.appendLE(UInt16(0))           // STORE
            archive.appendLE(dosTime)
            archive.appendLE(dosDate)
            archive.appendLE(rec.crc32)
            archive.appendLE(rec.size)
            archive.appendLE(rec.size)
            archive.appendLE(UInt16(rec.nameData.count))
            archive.appendLE(UInt16(0))           // extra len
            archive.appendLE(UInt16(0))           // comment len
            archive.appendLE(UInt16(0))           // disk number start
            archive.appendLE(UInt16(0))           // internal attrs
            archive.appendLE(UInt32(0))           // external attrs
            archive.appendLE(rec.localHeaderOffset)
            archive.append(rec.nameData)
        }

        let centralDirectorySize = UInt32(archive.count) - centralDirectoryOffset

        // End of central directory record (22 bytes)
        archive.appendLE(UInt32(0x06054B50))
        archive.appendLE(UInt16(0))               // disk number
        archive.appendLE(UInt16(0))               // start disk
        archive.appendLE(UInt16(records.count))
        archive.appendLE(UInt16(records.count))
        archive.appendLE(centralDirectorySize)
        archive.appendLE(centralDirectoryOffset)
        archive.appendLE(UInt16(0))               // comment length

        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try archive.write(to: destinationURL, options: .atomic)
    }

    private static func computeCRC32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { ptr in
            guard let base = ptr.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return 0 }
            let val = zlib.crc32(0, base, uInt(data.count))
            return UInt32(truncatingIfNeeded: val)
        }
    }

    private static func currentDOSTimeAndDate() -> (UInt16, UInt16) {
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        let year = max(1980, c.year ?? 2026) - 1980
        let month = c.month ?? 1
        let day = c.day ?? 1
        let hour = c.hour ?? 0
        let min = c.minute ?? 0
        let sec = (c.second ?? 0) / 2
        let dosTime = UInt16((hour << 11) | (min << 5) | sec)
        let dosDate = UInt16((year << 9) | (month << 5) | day)
        return (dosTime, dosDate)
    }

    private static func buildComicInfoXML(metadata: ComicMetadata, pageCount: Int) -> String {
        func xmlEsc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        return """
        <?xml version="1.0" encoding="utf-8"?>
        <ComicInfo xmlns:xsd="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
          <Series>\(xmlEsc(metadata.series))</Series>
          <Title>\(xmlEsc(metadata.chapter))</Title>
          <Writer>\(xmlEsc(metadata.writer))</Writer>
          <PageCount>\(pageCount)</PageCount>
          <Notes>Scaricato con Yume · Fonte: \(xmlEsc(metadata.sourceName))</Notes>
        </ComicInfo>
        """
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
