import Foundation
import Testing
@testable import YumeCore

@MainActor
struct SourcePreferenceTests {
    private static let preferencesJSON = """
    [
      {"key": "quality", "listPreference": {"title": "Quality", "summary": "Image quality", "valueIndex": 1,
        "entries": ["Original", "Medium", "Low"], "entryValues": ["orig", "512", "256"]}},
      {"key": "langs", "multiSelectListPreference": {"title": "Languages", "summary": "",
        "entries": ["Japanese", "Korean", "Chinese"], "entryValues": ["ja", "ko", "zh"], "values": ["ja"]}},
      {"key": "ua", "editTextPreference": {"title": "User agent", "summary": "", "value": "QA-Agent/1.0"}},
      {"key": "nsfw", "switchPreferenceCompat": {"title": "Mature", "summary": "", "value": false}},
      {"key": "covers", "checkBoxPreference": {"title": "Covers", "summary": "", "value": true}}
    ]
    """

    private static let rowsScript = """
    class DefaultExtension extends MProvider {
        getHeaders(url) { return { "User-Agent": new SharedPreferences().get("ua") }; }
        getSourcePreferences() { return \(preferencesJSON); }
        async getPopular(page) {
            const p = new SharedPreferences();
            const row = k => {
                const v = p.get(k);
                return { name: `${typeof v}:${Array.isArray(v)}:${JSON.stringify(v)}`, link: "/" + k };
            };
            return { list: ["quality", "langs", "ua", "nsfw", "covers"].map(row), hasNextPage: false };
        }
    }
    """

    private final class IsolatedDefaults {
        let suiteName = "yume.sourceprefs.test.\(UUID().uuidString)"
        let defaults: UserDefaults
        init() { defaults = UserDefaults(suiteName: suiteName)! }
        func cleanUp() { defaults.removePersistentDomain(forName: suiteName) }
    }

    private static func parse(_ json: String) -> SourcePreferenceList {
        SourcePreferenceList.parse(try? JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed]))
    }

    private static func fixture() -> [String: SourcePreferenceDescriptor] {
        Dictionary(uniqueKeysWithValues: parse(preferencesJSON).descriptors.map { ($0.key, $0) })
    }

    private static func installed(_ name: String = "Pref Demo", lang: String = "en") -> InstalledExtension {
        InstalledExtension(
            manifest: RemoteExtensionManifest(name: name, baseUrl: "https://example.org", lang: lang, version: "1.0.0"),
            localScriptFilename: "\(name.lowercased().replacingOccurrences(of: " ", with: "_"))_\(lang).js"
        )
    }

    private static func key(_ source: String, _ key: String) -> String { "yume.ext.\(source).\(key)" }

    // MARK: - Parser

    @Test func parsesTheFiveDeclaredKinds() throws {
        let list = Self.parse(Self.preferencesJSON)
        #expect(list.issues.isEmpty)
        #expect(list.descriptors.map(\.key) == ["quality", "langs", "ua", "nsfw", "covers"])
        let byKey = Self.fixture()
        #expect(byKey["quality"]?.kind == .list(entries: ["Original", "Medium", "Low"], values: ["orig", "512", "256"], defaultIndex: 1))
        #expect(byKey["quality"]?.summary == "Image quality")
        #expect(byKey["quality"]?.defaultValue == .string("512"))
        #expect(byKey["langs"]?.kind == .multiSelect(entries: ["Japanese", "Korean", "Chinese"], values: ["ja", "ko", "zh"], defaults: ["ja"]))
        #expect(byKey["ua"]?.defaultValue == .string("QA-Agent/1.0"))
        #expect(byKey["nsfw"]?.kind == .toggle(defaultValue: false, style: .switch))
        #expect(byKey["covers"]?.kind == .toggle(defaultValue: true, style: .checkbox))
    }

    private nonisolated static let invalidDescriptors: [(String, SourcePreferenceIssue)] = [
        (#"{"editTextPreference": {}}"#, .missingKey(index: 1)),
        (#"{"key": "", "editTextPreference": {}}"#, .missingKey(index: 1)),
        (#"{"key": 7, "editTextPreference": {}}"#, .missingKey(index: 1)),
        (#"{"key": "ok", "editTextPreference": {}}"#, .duplicateKey("ok")),
        (#"{"key": "bad"}"#, .unknownKind("bad")),
        (#"{"key": "bad", "editTextPreference": {}, "switchPreferenceCompat": {}}"#, .ambiguousKind("bad")),
        (#"{"key": "bad", "listPreference": {"entries": ["a", "b"], "entryValues": ["a"]}}"#, .invalidEntries("bad")),
        (#"{"key": "bad", "listPreference": {"entries": [], "entryValues": []}}"#, .invalidEntries("bad")),
        (#"{"key": "bad", "listPreference": {"entries": ["a"], "entryValues": [1]}}"#, .invalidEntries("bad")),
        (#"{"key": "bad", "listPreference": {"entries": ["a", "b"], "entryValues": ["x", "x"]}}"#, .invalidEntries("bad")),
        (#"{"key": "bad", "multiSelectListPreference": {"entries": ["a"]}}"#, .invalidEntries("bad")),
    ]

    @Test(arguments: invalidDescriptors)
    func dropsInvalidDescriptorsAndKeepsTheValidOnes(descriptor: String, issue: SourcePreferenceIssue) {
        let list = Self.parse(#"[{"key": "ok", "editTextPreference": {}}, \#(descriptor)]"#)
        #expect(list.issues == [issue])
        #expect(list.descriptors.map(\.key) == ["ok"])
    }

    @Test func rejectsAResultThatIsNotAnArray() {
        #expect(Self.parse("{}").issues == [.notAnArray])
        #expect(Self.parse("null").descriptors.isEmpty)
        #expect(SourcePreferenceList.parse(nil).issues == [.notAnArray])
    }

    @Test func normalizesDefaults() {
        let list = Self.parse("""
        [
          {"key": "a", "listPreference": {"valueIndex": 9, "entries": ["A", "B"], "entryValues": ["a", "b"]}},
          {"key": "b", "multiSelectListPreference": {"entries": ["A", "B"], "entryValues": ["a", "b"], "values": ["b", "zz", "a"]}},
          {"key": "m", "multiSelectListPreference": {"entries": ["A", "B", "C"], "entryValues": ["a", "b", "c"], "values": ["c", 1, null, {"x": 1}, "a"]}},
          {"key": "n", "multiSelectListPreference": {"entries": ["A"], "entryValues": ["a"], "values": "a"}},
          {"key": "c", "switchPreferenceCompat": {"value": 1}},
          {"key": "d", "editTextPreference": {"value": 3}}
        ]
        """)
        #expect(list.issues.isEmpty)
        #expect(list.descriptors.map(\.title) == ["a", "b", "m", "n", "c", "d"])
        #expect(list.descriptors.map(\.defaultValue) == [
            .string("a"), .strings(["a", "b"]), .strings(["a", "c"]), .strings([]), .bool(false), .string(""),
        ])
    }

    @Test func acceptsTheLegacyMockDescriptor() {
        let list = Self.parse(#"[{"key": "custom_ua", "editTextPreference": {"value": "YumeTestUA/1.0"}}]"#)
        #expect(list.issues.isEmpty)
        #expect(list.descriptors == [
            SourcePreferenceDescriptor(key: "custom_ua", title: "custom_ua", kind: .text(defaultValue: "YumeTestUA/1.0")),
        ])
    }

    // MARK: - Store

    @Test func storesEachKindWithItsNativeType() throws {
        let iso = IsolatedDefaults()
        defer { iso.cleanUp() }
        let store = SourcePreferenceStore(userDefaults: iso.defaults)
        let byKey = Self.fixture()

        #expect(store.set(.string("256"), for: byKey["quality"]!, source: "demo_en"))
        #expect(store.set(.strings(["ko", "ja", "ko"]), for: byKey["langs"]!, source: "demo_en"))
        #expect(store.set(.string("Custom/2"), for: byKey["ua"]!, source: "demo_en"))
        #expect(store.set(.bool(true), for: byKey["nsfw"]!, source: "demo_en"))
        #expect(store.set(.bool(false), for: byKey["covers"]!, source: "demo_en"))

        #expect(iso.defaults.object(forKey: Self.key("demo_en", "quality")) as? String == "256")
        #expect(iso.defaults.object(forKey: Self.key("demo_en", "langs")) as? [String] == ["ja", "ko"])
        #expect(iso.defaults.object(forKey: Self.key("demo_en", "ua")) as? String == "Custom/2")
        for (key, expected) in [("nsfw", true), ("covers", false)] {
            let object = try #require(iso.defaults.object(forKey: Self.key("demo_en", key)) as AnyObject?)
            #expect(CFGetTypeID(object) == CFBooleanGetTypeID())
            #expect(object.boolValue == expected)
        }

        #expect(!store.set(.string("nope"), for: byKey["quality"]!, source: "demo_en"))
        #expect(!store.set(.bool(true), for: byKey["ua"]!, source: "demo_en"))
        #expect(iso.defaults.object(forKey: Self.key("demo_en", "quality")) as? String == "256")
    }

    @Test func ignoresStoredValuesThatNoLongerMatchTheDescriptor() {
        let iso = IsolatedDefaults()
        defer { iso.cleanUp() }
        let store = SourcePreferenceStore(userDefaults: iso.defaults)
        let byKey = Self.fixture()

        iso.defaults.set("gone", forKey: Self.key("demo_en", "quality"))
        iso.defaults.set("yes", forKey: Self.key("demo_en", "nsfw"))
        iso.defaults.set(["ja", "xx"], forKey: Self.key("demo_en", "langs"))
        #expect(store.value(for: byKey["quality"]!, source: "demo_en") == .string("512"))
        #expect(store.value(for: byKey["nsfw"]!, source: "demo_en") == .bool(false))
        #expect(store.value(for: byKey["langs"]!, source: "demo_en") == .strings(["ja"]))

        iso.defaults.set(["zh", 7, "xx", "ja"] as [Any], forKey: Self.key("demo_en", "langs"))
        #expect(store.value(for: byKey["langs"]!, source: "demo_en") == .strings(["ja", "zh"]))
        iso.defaults.set("ja", forKey: Self.key("demo_en", "langs"))
        #expect(store.value(for: byKey["langs"]!, source: "demo_en") == .strings(["ja"]))

        iso.defaults.set([String](), forKey: Self.key("demo_en", "langs"))
        #expect(store.value(for: byKey["langs"]!, source: "demo_en") == .strings([]))

        iso.defaults.set("raw", forKey: Self.key("demo_en", "undeclared"))
        #expect(store.scriptValue(source: "demo_en", key: "undeclared", descriptor: nil) as? String == "raw")
    }

    @Test func sourcesDoNotShareValues() {
        let iso = IsolatedDefaults()
        defer { iso.cleanUp() }
        let store = SourcePreferenceStore(userDefaults: iso.defaults)
        let all = Array(Self.fixture().values)
        let quality = Self.fixture()["quality"]!

        store.set(.string("256"), for: quality, source: "mangadex_it")
        #expect(store.value(for: quality, source: "mangadex_en") == quality.defaultValue)
        store.set(.string("256"), for: quality, source: "mangadex_en")

        iso.defaults.set("x", forKey: Self.key("mangadex_it_x", "quality"))
        iso.defaults.set("private", forKey: Self.key("mangadex_it", "scratch"))
        iso.defaults.set("zip", forKey: "yume.exportFormat")
        store.reset(all, source: "mangadex_it")

        #expect(iso.defaults.object(forKey: Self.key("mangadex_it", "quality")) == nil)
        #expect(iso.defaults.string(forKey: Self.key("mangadex_en", "quality")) == "256")
        #expect(iso.defaults.string(forKey: Self.key("mangadex_it_x", "quality")) == "x")
        #expect(iso.defaults.string(forKey: Self.key("mangadex_it", "scratch")) == "private")
        #expect(iso.defaults.string(forKey: "yume.exportFormat") == "zip")
    }

    @Test func restoreReturnsToDefaults() {
        let iso = IsolatedDefaults()
        defer { iso.cleanUp() }
        let store = SourcePreferenceStore(userDefaults: iso.defaults)
        let all = Array(Self.fixture().values)
        store.set(.string("256"), for: Self.fixture()["quality"]!, source: "demo_en")
        store.set(.bool(true), for: Self.fixture()["nsfw"]!, source: "demo_en")
        store.set(.strings([]), for: Self.fixture()["langs"]!, source: "demo_en")

        store.reset(all, source: "demo_en")
        for descriptor in all {
            #expect(iso.defaults.object(forKey: Self.key("demo_en", descriptor.key)) == nil)
            #expect(store.value(for: descriptor, source: "demo_en") == descriptor.defaultValue)
        }
    }

    // MARK: - Runtime

    @Test func scriptSeesTypedDefaultsAndValues() async throws {
        let iso = IsolatedDefaults()
        defer { iso.cleanUp() }
        let store = SourcePreferenceStore(userDefaults: iso.defaults)
        let runtime = try JSExtensionRuntime(installedExtension: Self.installed(), scriptSource: Self.rowsScript, preferences: store)
        let byKey = Self.fixture()

        #expect(try await runtime.getPopular(page: 1).list.map(\.name) == [
            #"string:false:"512""#, #"object:true:["ja"]"#, #"string:false:"QA-Agent/1.0""#, "boolean:false:false", "boolean:false:true",
        ])

        store.set(.string("256"), for: byKey["quality"]!, source: "pref_demo_en")
        store.set(.strings([]), for: byKey["langs"]!, source: "pref_demo_en")
        store.set(.bool(true), for: byKey["nsfw"]!, source: "pref_demo_en")
        store.set(.bool(false), for: byKey["covers"]!, source: "pref_demo_en")
        #expect(try await runtime.getPopular(page: 1).list.map(\.name) == [
            #"string:false:"256""#, "object:true:[]", #"string:false:"QA-Agent/1.0""#, "boolean:false:true", "boolean:false:false",
        ])
    }

    @Test func preferenceWritesApplyToTheNextRequestOnTheSameRuntime() async throws {
        let iso = IsolatedDefaults()
        defer { iso.cleanUp() }
        let store = SourcePreferenceStore(userDefaults: iso.defaults)
        let runtime = try JSExtensionRuntime(installedExtension: Self.installed(), scriptSource: Self.rowsScript, preferences: store)
        let ua = Self.fixture()["ua"]!

        #expect(await runtime.getHeaders()["User-Agent"] == "QA-Agent/1.0")
        store.set(.string("Custom/2"), for: ua, source: "pref_demo_en")
        #expect(await runtime.getHeaders()["User-Agent"] == "Custom/2")
        #expect(try await runtime.getPopular(page: 1).list[2].name == #"string:false:"Custom/2""#)
    }

    @Test func getStringFollowsTheDeclaredType() async throws {
        let iso = IsolatedDefaults()
        defer { iso.cleanUp() }
        let store = SourcePreferenceStore(userDefaults: iso.defaults)
        let script = """
        class DefaultExtension extends MProvider {
            getSourcePreferences() { return \(Self.preferencesJSON); }
            async getPopular(page) {
                const p = new SharedPreferences();
                p.setString("scratch", "a");
                const names = [p.getString("nsfw", "fb"), p.getString("langs", "fb"), p.getString("ua", "fb"),
                               p.getString("quality", "fb"), String(p.get("scratch"))];
                return { list: names.map((name, i) => ({ name, link: "/" + i })), hasNextPage: false };
            }
        }
        """
        let runtime = try JSExtensionRuntime(installedExtension: Self.installed(), scriptSource: script, preferences: store)
        #expect(try await runtime.getPopular(page: 1).list.map(\.name) == ["fb", "fb", "QA-Agent/1.0", "512", "a"])
        #expect(iso.defaults.string(forKey: Self.key("pref_demo_en", "scratch")) == "a")

        let other = """
        class DefaultExtension extends MProvider {
            async getPopular(page) {
                return { list: [{ name: String(new SharedPreferences().get("scratch", "none")), link: "/0" }], hasNextPage: false };
            }
        }
        """
        let second = try JSExtensionRuntime(installedExtension: Self.installed("Other"), scriptSource: other, preferences: store)
        #expect(try await second.getPopular(page: 1).list.map(\.name) == ["none"])
    }

    @Test func invalidDescriptorDoesNotBreakTheRuntime() async throws {
        let iso = IsolatedDefaults()
        defer { iso.cleanUp() }
        let script = """
        class DefaultExtension extends MProvider {
            getSourcePreferences() {
                return [
                    { key: "broken", listPreference: { title: "Broken", entries: ["a"] } },
                    { key: "ua", editTextPreference: { title: "User agent", value: "QA-Agent/1.0" } }
                ];
            }
            async getPopular(page) {
                return { list: [{ name: new SharedPreferences().get("ua"), link: "/0" }], hasNextPage: false };
            }
        }
        """
        let runtime = try JSExtensionRuntime(
            installedExtension: Self.installed(), scriptSource: script, preferences: SourcePreferenceStore(userDefaults: iso.defaults)
        )
        #expect(runtime.preferenceList.descriptors.map(\.key) == ["ua"])
        #expect(runtime.preferenceList.issues == [.invalidEntries("broken")])
        #expect(try await runtime.getPopular(page: 1).list.map(\.name) == ["QA-Agent/1.0"])
    }

    // MARK: - YumeStore

    private static func makeStore(script: String, defaults: UserDefaults, directory: URL) throws -> (YumeStore, String) {
        let service = ExtensionRepositoryService(baseDirectory: directory)
        let ext = installed()
        try script.write(to: service.scriptURL(for: ext), atomically: true, encoding: .utf8)
        service.saveInstalledExtensions([ext])
        let store = YumeStore(
            repositoryService: service,
            downloadManager: DownloadManager(baseDirectory: directory),
            readingProgress: ReadingProgressStore(baseDirectory: directory, userDefaults: defaults),
            library: LibraryStore(baseDirectory: directory, userDefaults: defaults),
            metadataCache: MetadataDiskCache(directory: directory),
            sourcePreferences: SourcePreferenceStore(userDefaults: defaults)
        )
        return (store, ext.uniqueKey)
    }

    @Test func changingAPreferenceRefreshesHeadersAndRuntime() async throws {
        let iso = IsolatedDefaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            iso.cleanUp()
            try? FileManager.default.removeItem(at: directory)
        }
        let (store, key) = try Self.makeStore(script: Self.rowsScript, defaults: iso.defaults, directory: directory)
        let ua = try #require(store.sourcePreferenceList(for: key).descriptors.first { $0.key == "ua" })
        let runtimeBefore = try store.runtime(for: key)

        #expect(await store.cachedHeaders(for: key).headers["User-Agent"] == "QA-Agent/1.0")
        store.setSourcePreference(.string("Custom/2"), for: ua, source: key)
        #expect(await store.cachedHeaders(for: key).headers["User-Agent"] == "Custom/2")
        #expect(try store.runtime(for: key) !== runtimeBefore)

        let runtimeAfter = try store.runtime(for: key)
        store.resetSourcePreferences([ua], source: key)
        #expect(await store.cachedHeaders(for: key).headers["User-Agent"] == "QA-Agent/1.0")
        #expect(try store.runtime(for: key) !== runtimeAfter)
    }

    @Test func headersFetchedBeforeAPreferenceChangeAreNotCached() async throws {
        let iso = IsolatedDefaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            iso.cleanUp()
            try? FileManager.default.removeItem(at: directory)
        }
        // getHeaders reads the preference, then stays busy so the change lands while the call is in flight.
        let script = """
        class DefaultExtension extends MProvider {
            getHeaders(url) {
                const ua = new SharedPreferences().get("ua");
                const end = Date.now() + 500;
                while (Date.now() < end) {}
                return { "User-Agent": ua };
            }
            getSourcePreferences() { return \(Self.preferencesJSON); }
        }
        """
        let (store, key) = try Self.makeStore(script: script, defaults: iso.defaults, directory: directory)
        let ua = try #require(store.sourcePreferenceList(for: key).descriptors.first { $0.key == "ua" })

        let inFlight = Task { await store.cachedHeaders(for: key).headers["User-Agent"] }
        try await Task.sleep(for: .milliseconds(150))
        store.setSourcePreference(.string("Custom/2"), for: ua, source: key)

        #expect(await inFlight.value == "QA-Agent/1.0")
        #expect(await store.cachedHeaders(for: key).headers["User-Agent"] == "Custom/2")
    }

    @Test func sourceWithoutPreferencesHasAnEmptyList() async throws {
        let iso = IsolatedDefaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            iso.cleanUp()
            try? FileManager.default.removeItem(at: directory)
        }
        let script = """
        class DefaultExtension extends MProvider {
            getHeaders(url) { return { "X-Call": String(globalThis.calls = (globalThis.calls || 0) + 1) }; }
        }
        """
        let (store, key) = try Self.makeStore(script: script, defaults: iso.defaults, directory: directory)

        #expect(try store.sourcePreferenceList(for: key) == .empty)
        let runtimeBefore = try store.runtime(for: key)
        #expect(await store.cachedHeaders(for: key).headers["X-Call"] == "1")

        let text = SourcePreferenceDescriptor(key: "ua", title: "ua", kind: .text(defaultValue: ""))
        store.setSourcePreference(.bool(true), for: text, source: key)
        #expect(await store.cachedHeaders(for: key).headers["X-Call"] == "1")
        #expect(try store.runtime(for: key) === runtimeBefore)
    }
}
