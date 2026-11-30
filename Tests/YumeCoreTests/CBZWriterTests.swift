import Foundation
import XCTest
@testable import YumeCore

final class CBZWriterTests: XCTestCase {
    func testCBZArchivePassesUnzipIntegrityCheck() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yume_cbz_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cbzURL = tempDir.appendingPathComponent("Cap_001.cbz")
        let page1 = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])
        let page2 = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00])

        try CBZWriter.write(
            pages: [
                DownloadedPagePayload(index: 0, fileExtension: "jpg", data: page1),
                DownloadedPagePayload(index: 1, fileExtension: "png", data: page2)
            ],
            metadata: ComicMetadata(
                series: "Vagabond",
                chapter: "Capitolo 1",
                writer: "Takehiko Inoue",
                sourceName: "MangaDex"
            ),
            to: cbzURL
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: cbzURL.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: cbzURL.path)
        let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertGreaterThan(fileSize, 100)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-t", cbzURL.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        try proc.run()
        proc.waitUntilExit()

        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(proc.terminationStatus, 0, "unzip -t failed: \(out)")
        XCTAssertTrue(out.contains("001.jpg"))
        XCTAssertTrue(out.contains("002.png"))
        XCTAssertTrue(out.contains("ComicInfo.xml"))
    }
}
