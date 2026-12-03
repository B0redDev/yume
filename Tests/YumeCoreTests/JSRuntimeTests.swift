import Foundation
import XCTest
@testable import YumeCore

final class JSRuntimeTests: XCTestCase {
    func testDOMBridgeStringHelpersAndMockExtensionExecution() async throws {
        let manifest = RemoteExtensionManifest(
            id: 42,
            name: "MockSource",
            baseUrl: "https://example.org",
            apiUrl: "",
            lang: "it",
            version: "1.0.0",
            sourceCodeUrl: "https://example.org/mock.js",
            sourceCodeLanguage: 1,
            itemType: 0,
            isManga: true
        )
        let installed = InstalledExtension(manifest: manifest, localScriptFilename: "mock_it.js")

        let mockJS = """
        class DefaultExtension extends MProvider {
            getHeaders(url) {
                return { "Referer": this.source.baseUrl + "/" };
            }
            getSourcePreferences() {
                return [
                    {
                        key: "custom_ua",
                        editTextPreference: { value: "YumeTestUA/1.0" }
                    }
                ];
            }
            async getPopular(page) {
                const html = `
                    <div class="grid">
                        <article>
                            <section><a href="/manga/frieren">Frieren [IT]</a></section>
                            <img data-src="/covers/frieren.jpg" />
                        </article>
                        <article>
                            <section><a href="/manga/vagabond">Vagabond</a></section>
                            <img src="/covers/vagabond.webp" />
                        </article>
                    </div>
                `;
                const doc = new Document(html);
                const cards = doc.select("article:has(section)");
                const missing = doc.selectFirst("button.non-existent").text;
                const ua = new SharedPreferences().get("custom_ua");
                const list = cards.map(c => ({
                    name: c.selectFirst("section > a").text.substringBefore(" ["),
                    link: c.selectFirst("section > a").getHref,
                    imageUrl: c.selectFirst("img").getSrc,
                    author: ua + ":" + missing
                }));
                return { list, hasNextPage: page < 2 };
            }
            async getDetail(url) {
                return {
                    name: "Frieren",
                    author: "Kanehito Yamada",
                    status: 0,
                    description: "Viaggio nel Nord",
                    genre: ["Fantasy", "Avventura"],
                    chapters: [
                        { name: "Capitolo 136", url: "/read/136", dateUpload: parseDates(["2024-11-28"], "yyyy-MM-dd", "en_US")[0] }
                    ]
                };
            }
            async getPageList(url) {
                return [
                    { url: "/pages/01.jpg", headers: { "Referer": "https://example.org" } },
                    "/pages/02.jpg"
                ];
            }
        }
        """

        let runtime = try JSExtensionRuntime(installedExtension: installed, scriptSource: mockJS)

        let headers = await runtime.getHeaders()
        XCTAssertEqual(headers["Referer"], "https://example.org/")

        let popular = try await runtime.getPopular(page: 1)
        XCTAssertTrue(popular.hasNextPage)
        XCTAssertEqual(popular.list.count, 2)
        XCTAssertEqual(popular.list[0].name, "Frieren")
        XCTAssertEqual(popular.list[0].link, "/manga/frieren")
        XCTAssertEqual(popular.list[0].imageUrl, "https://example.org/covers/frieren.jpg")
        XCTAssertEqual(popular.list[0].author, "YumeTestUA/1.0:")

        let detail = try await runtime.getDetail(url: "/manga/frieren")
        XCTAssertEqual(detail.author, "Kanehito Yamada")
        XCTAssertEqual(detail.status, .ongoing)
        XCTAssertEqual(detail.chapters.count, 1)
        XCTAssertEqual(detail.chapters[0].chapterNumber, 136)

        let pages = try await runtime.getPageList(url: "/read/136")
        XCTAssertEqual(pages.count, 2)
        XCTAssertEqual(pages[0].url, "https://example.org/pages/01.jpg")
        XCTAssertEqual(pages[0].headers["Referer"], "https://example.org")
        XCTAssertEqual(pages[1].url, "https://example.org/pages/02.jpg")
    }

    func testRenderedRequestsRejectURLsOutsideSourceOrigin() async throws {
        let installed = InstalledExtension(
            manifest: RemoteExtensionManifest(name: "RenderedSource", baseUrl: "https://example.org", lang: "en", version: "1.0.0"),
            localScriptFilename: "renderedsource_en.js"
        )
        let runtime = try JSExtensionRuntime(installedExtension: installed, scriptSource: """
        class DefaultExtension extends MProvider {
            async getPageList(url) { return new Client().getRendered(url); }
        }
        """)

        for url in ["https://other.example/page", "http://example.org/page", "https://example.org:8443/page"] {
            do {
                _ = try await runtime.getPageList(url: url)
                XCTFail("Browser accepted a URL outside the source origin: \(url)")
            } catch JSExtensionError.evaluationFailed(_, let detail) {
                XCTAssertEqual(detail, L10n.text("Rendered requests require valid selectors and an HTTPS URL on the source’s host."))
            }
        }
    }
}
