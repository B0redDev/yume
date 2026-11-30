import AppKit
import Foundation

/// Thread-safe image fetcher & in-memory cache supporting per-extension HTTP headers (`Referer`, `User-Agent`).
public final class ImageLoaderService: @unchecked Sendable {
    public static let shared = ImageLoaderService()

    private let cache = NSCache<NSString, NSImage>()
    private let session: URLSession
    private let iconsDirectory: URL

    private static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    public init(session: URLSession? = nil) {
        cache.countLimit = 400
        cache.totalCostLimit = 180 * 1024 * 1024

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.iconsDirectory = appSupport
            .appendingPathComponent("Yume", isDirectory: true)
            .appendingPathComponent("Icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.iconsDirectory, withIntermediateDirectories: true)

        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 20
            cfg.httpCookieStorage = HTTPCookieStorage.shared
            self.session = URLSession(configuration: cfg)
        }
    }

    public func cachedImage(for urlString: String) -> NSImage? {
        cache.object(forKey: urlString as NSString)
    }

    public func loadImage(
        from urlString: String,
        headers: [String: String] = [:],
        baseUrl: String? = nil
    ) async -> NSImage? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let resolvedString: String
        if trimmed.hasPrefix("//") {
            resolvedString = "https:" + trimmed
        } else if !trimmed.hasPrefix("http"), let baseUrl, let base = URL(string: baseUrl),
                  let resolved = URL(string: trimmed, relativeTo: base) {
            resolvedString = resolved.absoluteString
        } else {
            resolvedString = trimmed
        }

        if let hit = cache.object(forKey: resolvedString as NSString) {
            return hit
        }

        guard let url = URL(string: resolvedString) else { return nil }
        var req = URLRequest(url: url)
        for (k, v) in headers where !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if req.value(forHTTPHeaderField: "User-Agent") == nil {
            req.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        }
        if req.value(forHTTPHeaderField: "Referer") == nil, let baseUrl, !baseUrl.isEmpty {
            req.setValue(baseUrl, forHTTPHeaderField: "Referer")
        }

        do {
            let (data, response) = try await session.data(for: req)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return nil
            }
            guard let img = NSImage(data: data) else { return nil }
            cache.setObject(img, forKey: resolvedString as NSString, cost: data.count)
            return img
        } catch {
            return nil
        }
    }

    public func cachedExtensionIcon(for cacheKey: String) -> NSImage? {
        let memKey = "ext_icon::\(cacheKey)" as NSString
        if let hit = cache.object(forKey: memKey) {
            return hit
        }
        let diskURL = iconDiskURL(for: cacheKey)
        if let data = try? Data(contentsOf: diskURL), let img = NSImage(data: data) {
            cache.setObject(img, forKey: memKey, cost: data.count)
            return img
        }
        return nil
    }

    public func loadExtensionIcon(
        iconUrl: String?,
        baseUrl: String?,
        cacheKey: String
    ) async -> NSImage? {
        if let cached = cachedExtensionIcon(for: cacheKey) {
            return cached
        }

        var candidates: [String] = []
        if let iconUrl {
            let trimmed = iconUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                candidates.append(trimmed)
            }
        }
        if let baseUrl, let host = URL(string: baseUrl)?.host, !host.isEmpty {
            candidates.append("https://www.google.com/s2/favicons?sz=128&domain=\(host)")
        }

        for candidate in candidates {
            guard let url = URL(string: candidate) else { continue }
            var req = URLRequest(url: url)
            req.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
            do {
                let (data, response) = try await session.data(for: req)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    continue
                }
                guard let img = NSImage(data: data), img.size.width >= 8, img.size.height >= 8 else {
                    continue
                }
                let diskURL = iconDiskURL(for: cacheKey)
                try? data.write(to: diskURL, options: .atomic)
                cache.setObject(img, forKey: "ext_icon::\(cacheKey)" as NSString, cost: data.count)
                return img
            } catch {
                continue
            }
        }
        return nil
    }

    private func iconDiskURL(for cacheKey: String) -> URL {
        let safe = cacheKey.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        return iconsDirectory.appendingPathComponent("\(safe.isEmpty ? "icon" : safe).png")
    }
}
