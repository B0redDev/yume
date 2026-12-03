import Foundation

public enum RepositoryError: LocalizedError, Sendable {
    case invalidURL(String)
    case missingScriptURL(String)
    case httpStatus(Int, String)
    case invalidIndexFormat

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url):
            return L10n.text("Invalid catalog URL: \(url)")
        case .missingScriptURL(let name):
            return L10n.text("The catalog has no script URL for \(name).")
        case .httpStatus(let code, let url):
            return L10n.text("HTTP \(code) from \(url).")
        case .invalidIndexFormat:
            return L10n.text("The index.json file does not contain a valid JSON list.")
        }
    }
}

/// Manages Mangayomi `index.json` repositories and installed `.js` extensions on disk.
public final class ExtensionRepositoryService: @unchecked Sendable {
    public let baseDirectory: URL
    public let extensionsDirectory: URL
    private let repositoriesFile: URL
    private let installedFile: URL
    private let session: URLSession

    private struct RepositorySettings: Codable {
        let repositories: [ExtensionRepository]
    }
    private let fileManager = FileManager.default

    public init(baseDirectory: URL? = nil, session: URLSession? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDirectory = appSupport.appendingPathComponent("Yume", isDirectory: true)
        }
        self.extensionsDirectory = self.baseDirectory.appendingPathComponent("Extensions", isDirectory: true)
        self.repositoriesFile = self.baseDirectory.appendingPathComponent("repositories.json")
        self.installedFile = self.baseDirectory.appendingPathComponent("installed.json")

        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 20
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: cfg)
        }

        try? fileManager.createDirectory(at: self.baseDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: self.extensionsDirectory, withIntermediateDirectories: true)
    }

    // MARK: - Persistence

    public func loadRepositories() -> [ExtensionRepository] {
        guard let data = try? Data(contentsOf: repositoriesFile) else {
            return ExtensionRepository.defaultRepositories
        }
        let decoder = JSONDecoder()
        if let settings = try? decoder.decode(RepositorySettings.self, from: data) {
            return settings.repositories
        }
        guard var legacy = try? decoder.decode([ExtensionRepository].self, from: data), !legacy.isEmpty else {
            return ExtensionRepository.defaultRepositories
        }
        if !legacy.contains(where: { $0.url == ExtensionRepository.yumeLibrary.url }) {
            legacy.insert(.yumeLibrary, at: 0)
        }
        return legacy
    }

    public func saveRepositories(_ repos: [ExtensionRepository]) {
        guard let data = try? JSONEncoder().encode(RepositorySettings(repositories: repos)) else { return }
        try? data.write(to: repositoriesFile, options: .atomic)
    }

    public func loadInstalledExtensions() -> [InstalledExtension] {
        guard let data = try? Data(contentsOf: installedFile),
              let decoded = try? JSONDecoder().decode([InstalledExtension].self, from: data) else {
            return []
        }
        return decoded.filter { ext in
            let scriptURL = extensionsDirectory.appendingPathComponent(ext.localScriptFilename)
            return fileManager.fileExists(atPath: scriptURL.path)
        }
    }

    public func saveInstalledExtensions(_ list: [InstalledExtension]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: installedFile, options: .atomic)
    }

    public func scriptURL(for ext: InstalledExtension) -> URL {
        extensionsDirectory.appendingPathComponent(ext.localScriptFilename)
    }

    public func loadScript(for ext: InstalledExtension) throws -> String {
        let url = scriptURL(for: ext)
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - Remote Sync & Install

    public func fetchRepository(_ repo: ExtensionRepository) async throws -> [RemoteExtensionManifest] {
        guard let url = URL(string: repo.url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw RepositoryError.invalidURL(repo.url)
        }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Yume/1.0 (macOS)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw RepositoryError.httpStatus(http.statusCode, repo.url)
        }

        return try Self.decodeManifestArray(from: data, repoURL: repo.url)
    }

    /// Decodes a Mangayomi `index.json` payload element-by-element so one malformed item never breaks the catalog.
    public static func decodeManifestArray(from data: Data, repoURL: String) throws -> [RemoteExtensionManifest] {
        guard let rawArray = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw RepositoryError.invalidIndexFormat
        }
        let decoder = JSONDecoder()
        var results: [RemoteExtensionManifest] = []
        results.reserveCapacity(rawArray.count)

        for dict in rawArray {
            guard let itemData = try? JSONSerialization.data(withJSONObject: dict),
                  var manifest = try? decoder.decode(RemoteExtensionManifest.self, from: itemData),
                  manifest.isJavaScriptManga else {
                continue
            }
            manifest.repoURL = repoURL
            results.append(manifest)
        }
        return results
    }

    public func installExtension(_ manifest: RemoteExtensionManifest) async throws -> InstalledExtension {
        guard let srcString = manifest.sourceCodeUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              let srcURL = URL(string: srcString) else {
            throw RepositoryError.missingScriptURL(manifest.name)
        }

        var request = URLRequest(url: srcURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Yume/1.0 (macOS)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw RepositoryError.httpStatus(http.statusCode, srcString)
        }
        guard let script = String(data: data, encoding: .utf8) else {
            throw JSExtensionError.evaluationFailed(source: manifest.name, detail: L10n.text("The script is not encoded in UTF-8."))
        }

        let installed = InstalledExtension(manifest: manifest, localScriptFilename: "\(manifest.uniqueKey).js")
        _ = try JSExtensionRuntime(installedExtension: installed, scriptSource: script, session: session)
        try script.write(to: scriptURL(for: installed), atomically: true, encoding: .utf8)

        var list = loadInstalledExtensions()
        list.removeAll { $0.uniqueKey == installed.uniqueKey }
        list.append(installed)
        list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        saveInstalledExtensions(list)
        return installed
    }

    public func removeExtension(uniqueKey: String) {
        var list = loadInstalledExtensions()
        if let existing = list.first(where: { $0.uniqueKey == uniqueKey }) {
            try? fileManager.removeItem(at: scriptURL(for: existing))
        }
        list.removeAll { $0.uniqueKey == uniqueKey }
        saveInstalledExtensions(list)
    }
}
