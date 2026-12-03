import Foundation
import Testing
@testable import YumeCore

@MainActor
struct ExtensionCatalogTests {
    @Test func migratesBuiltInSourceWithoutReplacingItWithCommunityCopies() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let service = ExtensionRepositoryService(baseDirectory: directory, session: session)
        let community = ExtensionRepository(name: "Community", url: "https://community.example/index.json")
        try JSONEncoder().encode([community]).write(to: directory.appendingPathComponent("repositories.json"))

        let old = InstalledExtension(
            manifest: RemoteExtensionManifest(
                name: "MangaWorld", lang: "it", version: "1.0.0",
                sourceCodeUrl: "builtin://mangaworld_it", repoURL: "builtin://yume"
            ),
            localScriptFilename: "mangaworld_it.js"
        )
        try Self.script(title: "Cached").write(to: service.scriptURL(for: old), atomically: true, encoding: .utf8)
        service.saveInstalledExtensions([old])

        let store = YumeStore(
            repositoryService: service,
            downloadManager: DownloadManager(baseDirectory: directory),
            readingProgress: ReadingProgressStore(baseDirectory: directory),
            library: LibraryStore(baseDirectory: directory),
            metadataCache: MetadataDiskCache(directory: directory)
        )
        #expect(store.repositories.map(\.url) == [ExtensionRepository.yumeLibrary.url, community.url])
        let cached = try store.runtime(for: old.uniqueKey)
        #expect(try await cached.getPopular(page: 1).list.map(\.name) == ["Cached"])

        await store.syncRepositories()
        let updated = try #require(service.loadInstalledExtensions().first)
        #expect(updated.uniqueKey == old.uniqueKey)
        #expect(updated.repoURL == ExtensionRepository.yumeLibrary.url)
        #expect(store.remoteCatalog.filter { $0.uniqueKey == old.uniqueKey }.map(\.version) == ["1.0.1"])
        let runtime = try store.runtime(for: old.uniqueKey)
        #expect(try await runtime.getPopular(page: 1).list.map(\.name) == ["Library"])

        var invalid = try #require(store.remoteCatalog.first)
        invalid.sourceCodeUrl = "https://community.example/broken.js"
        await #expect(throws: JSExtensionError.self) { try await service.installExtension(invalid) }
        #expect(try service.loadScript(for: updated) == Self.script(title: "Library"))

        store.removeRepository(ExtensionRepository.yumeLibrary)
        await store.syncRepositories()
        #expect(service.loadRepositories().map(\.url) == [community.url])
        #expect(store.updatesAvailable[old.uniqueKey] == nil)
    }

    nonisolated fileprivate static func script(title: String) -> String {
        """
        class DefaultExtension extends MProvider {
            async getPopular() {
                return { list: [{ name: "\(title)", link: "/manga/1" }], hasNextPage: false };
            }
        }
        """
    }
}

private final class CatalogURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let body: String
        switch url.absoluteString {
        case ExtensionRepository.yumeLibrary.url:
            body = #"[{"name":"MangaWorld","lang":"it","version":"1.0.1","sourceCodeLanguage":1,"sourceCodeUrl":"https://library.example/source.js"}]"#
        case "https://community.example/index.json":
            body = #"[{"name":"MangaWorld","lang":"it","version":"9.0.0","sourceCodeLanguage":1,"sourceCodeUrl":"https://community.example/source.js"}]"#
        case "https://library.example/source.js":
            body = ExtensionCatalogTests.script(title: "Library")
        case "https://community.example/broken.js":
            body = "class DefaultExtension extends"
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
