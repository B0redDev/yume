import Foundation

/// Configured Mangayomi-compatible extension repository (`index.json`).
public struct ExtensionRepository: Codable, Identifiable, Hashable, Sendable {
    public var id: String { url }
    public var name: String
    public var url: String
    public var lastSyncedAt: Date?
    public var extensionCount: Int

    public init(
        name: String,
        url: String,
        lastSyncedAt: Date? = nil,
        extensionCount: Int = 0
    ) {
        self.name = name
        self.url = url
        self.lastSyncedAt = lastSyncedAt
        self.extensionCount = extensionCount
    }

    static let yumeLibrary = ExtensionRepository(
        name: "Yume Library",
        url: "https://raw.githubusercontent.com/B0redDev/yume-sources/main/index.json"
    )

    public static let defaultRepositories: [ExtensionRepository] = [
        yumeLibrary,
        ExtensionRepository(
            name: "m2k3a (Wotaku)",
            url: "https://raw.githubusercontent.com/m2k3a/mangayomi-extensions/main/index.json"
        ),
        ExtensionRepository(
            name: "Swakshan (Wotaku)",
            url: "https://raw.githubusercontent.com/Swakshan/mangayomi-swak-extensions/refs/heads/main/index.json"
        ),
        ExtensionRepository(
            name: "tympanicblock61 (Wotaku)",
            url: "https://raw.githubusercontent.com/tympanicblock61/mangayomi-extensions/main/index.json"
        )
    ]
}

/// Entry decoded from a Mangayomi repository `index.json`.
public struct RemoteExtensionManifest: Codable, Identifiable, Hashable, Sendable {
    public var id: Int64?
    public var name: String
    public var baseUrl: String?
    public var apiUrl: String?
    public var lang: String
    public var version: String
    public var iconUrl: String?
    public var sourceCodeUrl: String?
    public var sourceCodeLanguage: Int?
    public var isNsfw: Bool?
    public var itemType: Int?
    public var isManga: Bool?
    public var dateFormat: String?
    public var dateFormatLocale: String?
    public var typeSource: String?
    public var pkgPath: String?
    public var hasCloudflare: Bool?
    public var repoURL: String?

    public enum CodingKeys: String, CodingKey {
        case id, name, baseUrl, apiUrl, lang, version, iconUrl
        case sourceCodeUrl, sourceCodeLanguage, isNsfw, itemType, isManga
        case dateFormat, dateFormatLocale, typeSource, pkgPath, hasCloudflare, repoURL
    }

    public init(
        id: Int64? = nil,
        name: String,
        baseUrl: String? = nil,
        apiUrl: String? = nil,
        lang: String,
        version: String,
        iconUrl: String? = nil,
        sourceCodeUrl: String? = nil,
        sourceCodeLanguage: Int? = 1,
        isNsfw: Bool? = false,
        itemType: Int? = 0,
        isManga: Bool? = true,
        dateFormat: String? = nil,
        dateFormatLocale: String? = nil,
        typeSource: String? = "single",
        pkgPath: String? = nil,
        hasCloudflare: Bool? = false,
        repoURL: String? = nil
    ) {
        self.id = id
        self.name = name
        self.baseUrl = baseUrl
        self.apiUrl = apiUrl
        self.lang = lang
        self.version = version
        self.iconUrl = iconUrl
        self.sourceCodeUrl = sourceCodeUrl
        self.sourceCodeLanguage = sourceCodeLanguage
        self.isNsfw = isNsfw
        self.itemType = itemType
        self.isManga = isManga
        self.dateFormat = dateFormat
        self.dateFormatLocale = dateFormatLocale
        self.typeSource = typeSource
        self.pkgPath = pkgPath
        self.hasCloudflare = hasCloudflare
        self.repoURL = repoURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let intId = try? c.decodeIfPresent(Int64.self, forKey: .id) {
            self.id = intId
        } else if let strId = try? c.decodeIfPresent(String.self, forKey: .id) {
            self.id = Int64(strId)
        } else {
            self.id = nil
        }
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Unknown"
        self.baseUrl = try c.decodeIfPresent(String.self, forKey: .baseUrl)
        self.apiUrl = try c.decodeIfPresent(String.self, forKey: .apiUrl)
        self.lang = (try c.decodeIfPresent(String.self, forKey: .lang) ?? "all").lowercased()
        self.version = try c.decodeIfPresent(String.self, forKey: .version) ?? "0.0.1"
        self.iconUrl = try c.decodeIfPresent(String.self, forKey: .iconUrl)
        self.sourceCodeUrl = try c.decodeIfPresent(String.self, forKey: .sourceCodeUrl)
        self.sourceCodeLanguage = try c.decodeIfPresent(Int.self, forKey: .sourceCodeLanguage)
        self.isNsfw = try c.decodeIfPresent(Bool.self, forKey: .isNsfw)
        self.itemType = try c.decodeIfPresent(Int.self, forKey: .itemType)
        self.isManga = try c.decodeIfPresent(Bool.self, forKey: .isManga)
        self.dateFormat = try c.decodeIfPresent(String.self, forKey: .dateFormat)
        self.dateFormatLocale = try c.decodeIfPresent(String.self, forKey: .dateFormatLocale)
        self.typeSource = try c.decodeIfPresent(String.self, forKey: .typeSource)
        self.pkgPath = try c.decodeIfPresent(String.self, forKey: .pkgPath)
        self.hasCloudflare = try c.decodeIfPresent(Bool.self, forKey: .hasCloudflare)
        self.repoURL = try c.decodeIfPresent(String.self, forKey: .repoURL)
    }

    /// Mangayomi marks JavaScript sources with `sourceCodeLanguage == 1` and manga with `itemType == 0`.
    public var isJavaScriptManga: Bool {
        let isJS = sourceCodeLanguage == 1
        let isMangaType = (itemType == 0 || itemType == nil) && (isManga ?? true)
        let hasScriptURL = !(sourceCodeUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return isJS && isMangaType && hasScriptURL
    }

    public var uniqueKey: String {
        let cleanName = name.lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        return "\(cleanName)_\(lang.lowercased())"
    }

    public var displayLang: String {
        lang.uppercased()
    }

    public var monogram: String {
        Self.makeMonogram(from: name)
    }

    public static func makeMonogram(from name: String) -> String {
        let words = name.split(whereSeparator: { !$0.isLetter }).map(String.init)
        let significantWords = words.filter { !($0.count == 1 && $0.lowercased() == "v") }
        if significantWords.count >= 2,
           let a = significantWords[0].first,
           let b = significantWords[1].first {
            return String([a, b]).uppercased()
        }
        let uppers = name.filter(\.isUppercase)
        if uppers.count >= 2 {
            return String(uppers.prefix(2))
        }
        if name.lowercased() == "mangapill" {
            return "MP"
        }
        let lettersOnly = String(name.filter(\.isLetter))
        return String(lettersOnly.prefix(2)).uppercased()
    }
}

/// Extension persisted locally with its cached JavaScript source file.
public struct InstalledExtension: Codable, Identifiable, Hashable, Sendable {
    public var id: String { uniqueKey }
    public var uniqueKey: String
    public var remoteId: Int64?
    public var name: String
    public var baseUrl: String
    public var apiUrl: String
    public var lang: String
    public var version: String
    public var iconUrl: String?
    public var sourceCodeUrl: String
    public var isNsfw: Bool
    public var dateFormat: String
    public var dateFormatLocale: String
    public var typeSource: String
    public var hasCloudflare: Bool
    public var localScriptFilename: String
    public var installedAt: Date
    public var repoURL: String

    public init(
        manifest: RemoteExtensionManifest,
        localScriptFilename: String,
        installedAt: Date = Date()
    ) {
        self.uniqueKey = manifest.uniqueKey
        self.remoteId = manifest.id
        self.name = manifest.name
        self.baseUrl = manifest.baseUrl ?? ""
        self.apiUrl = manifest.apiUrl ?? ""
        self.lang = manifest.lang.lowercased()
        self.version = manifest.version
        self.iconUrl = manifest.iconUrl
        self.sourceCodeUrl = manifest.sourceCodeUrl ?? ""
        self.isNsfw = manifest.isNsfw ?? false
        self.dateFormat = manifest.dateFormat ?? ""
        self.dateFormatLocale = manifest.dateFormatLocale ?? ""
        self.typeSource = manifest.typeSource ?? "single"
        self.hasCloudflare = manifest.hasCloudflare ?? false
        self.localScriptFilename = localScriptFilename
        self.installedAt = installedAt
        self.repoURL = manifest.repoURL ?? ""
    }

    public var monogram: String {
        RemoteExtensionManifest.makeMonogram(from: name)
    }

    public var displayLang: String {
        lang.uppercased()
    }

    /// JSON dictionary passed to `MProvider.source` inside the JS runtime.
    public var mSourceDictionary: [String: Any] {
        [
            "id": remoteId ?? Int64(abs(uniqueKey.hashValue)),
            "name": name,
            "lang": lang,
            "baseUrl": baseUrl,
            "apiUrl": apiUrl,
            "iconUrl": iconUrl ?? "",
            "typeSource": typeSource,
            "itemType": 0,
            "isManga": true,
            "isNsfw": isNsfw,
            "version": version,
            "dateFormat": dateFormat,
            "dateFormatLocale": dateFormatLocale,
            "hasCloudflare": hasCloudflare
        ]
    }
}

/// Version comparison helper (`1.4.2` > `1.4.1`).
public func compareSemanticVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
    let lParts = lhs.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
    let rParts = rhs.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
    let count = max(lParts.count, rParts.count)
    for idx in 0..<count {
        let l = idx < lParts.count ? lParts[idx] : 0
        let r = idx < rParts.count ? rParts[idx] : 0
        if l < r { return .orderedAscending }
        if l > r { return .orderedDescending }
    }
    return .orderedSame
}
