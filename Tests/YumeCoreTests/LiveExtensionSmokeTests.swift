import Foundation
import XCTest
@testable import YumeCore

final class LiveExtensionSmokeTests: XCTestCase {
    func testLiveMangaDexJSExtensionCatalogDetailAndPages() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yume_live_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = ExtensionRepositoryService(baseDirectory: tempDir)
        let repo = ExtensionRepository.yumeLibrary

        let manifests: [RemoteExtensionManifest]
        do {
            manifests = try await service.fetchRepository(repo)
        } catch {
            throw XCTSkip("Rete non disponibile per il test live: \(error.localizedDescription)")
        }

        let mangadex = try XCTUnwrap(manifests.first { $0.uniqueKey == "mangadex_en" })

        let installed = try await service.installExtension(mangadex)
        let script = try service.loadScript(for: installed)
        let runtime = try JSExtensionRuntime(installedExtension: installed, scriptSource: script)

        let popular = try await runtime.getPopular(page: 1)
        XCTAssertFalse(popular.list.isEmpty, "MangaDex getPopular(1) dovrebbe restituire almeno un manga")

        // Alcuni titoli DMCA su MangaDex (es. #1 Solo Leveling) hanno feed a 0 capitoli: verifica i primi 5.
        var detailWithChapters: MangaDetail?
        for candidate in popular.list.prefix(5) {
            let detail = try await runtime.getDetail(url: candidate.link)
            if !detail.chapters.isEmpty {
                detailWithChapters = detail
                break
            }
        }

        guard let detail = detailWithChapters, let firstChapter = detail.chapters.first else {
            XCTFail("Nessun capitolo trovato nei primi 5 titoli popolari di MangaDex")
            return
        }

        let pages = try await runtime.getPageList(url: firstChapter.url)
        XCTAssertFalse(pages.isEmpty, "getPageList dovrebbe restituire almeno una pagina per \(firstChapter.name)")
    }

    func testLiveMangapillHTMLDOMExtension() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yume_live_mp_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = ExtensionRepositoryService(baseDirectory: tempDir)
        let repo = try XCTUnwrap(ExtensionRepository.defaultRepositories.first { $0.name == "Swakshan (Wotaku)" })

        let manifests: [RemoteExtensionManifest]
        do {
            manifests = try await service.fetchRepository(repo)
        } catch {
            throw XCTSkip("Rete non disponibile per il test live Mangapill: \(error.localizedDescription)")
        }

        guard let mangapill = manifests.first(where: { $0.uniqueKey == "mangapill_en" }) else {
            XCTFail("Mangapill EN non trovato nel repository Swakshan")
            return
        }

        let installed = try await service.installExtension(mangapill)
        let script = try service.loadScript(for: installed)
        let runtime = try JSExtensionRuntime(installedExtension: installed, scriptSource: script)

        let popular = try await runtime.getPopular(page: 1)
        let first = try XCTUnwrap(popular.list.first, "Mangapill getPopular(1) dovrebbe restituire titoli reali via DOM")

        let detail = try await runtime.getDetail(url: first.link)
        let firstChapter = try XCTUnwrap(detail.chapters.first, "Mangapill getDetail per \(first.name) dovrebbe restituire capitoli")

        let pages = try await runtime.getPageList(url: firstChapter.url)
        XCTAssertFalse(pages.isEmpty, "Mangapill getPageList dovrebbe restituire immagini di pagina")
    }

    func testLiveMangaWorldMeITExtension() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yume_live_mw_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = ExtensionRepositoryService(baseDirectory: tempDir)
        let manifests = try await service.fetchRepository(.yumeLibrary)
        let mangaWorld = try XCTUnwrap(manifests.first { $0.uniqueKey == "mangaworld_it" })
        let installed = try await service.installExtension(mangaWorld)
        let script = try service.loadScript(for: installed)
        let runtime = try JSExtensionRuntime(installedExtension: installed, scriptSource: script)

        let popular = try await runtime.getPopular(page: 1)
        let first = try XCTUnwrap(popular.list.first, "MangaWorld.me getPopular(1) dovrebbe restituire manga italiani")

        let detail = try await runtime.getDetail(url: first.link)
        let firstChapter = try XCTUnwrap(detail.chapters.first, "MangaWorld.me getDetail per \(first.name) dovrebbe restituire capitoli")

        let pages = try await runtime.getPageList(url: firstChapter.url)
        XCTAssertFalse(pages.isEmpty, "MangaWorld.me getPageList dovrebbe restituire immagini da cdn.mangaworld.me")
    }
}
