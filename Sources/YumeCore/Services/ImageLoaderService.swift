import AppKit
import CryptoKit
import Foundation

private actor InFlightImageCoordinator {
    private var inFlight: [String: Task<NSImage?, Never>] = [:]
    private var diskWriteCount: Int = 0

    func coalesce(
        key: String,
        operation: @escaping @Sendable () async -> NSImage?
    ) async -> NSImage? {
        if let existing = inFlight[key] {
            return await existing.value
        }
        let task = Task<NSImage?, Never> {
            await operation()
        }
        inFlight[key] = task
        let result = await task.value
        inFlight.removeValue(forKey: key)
        return result
    }

    func recordDiskWriteShouldPrune() -> Bool {
        diskWriteCount += 1
        return diskWriteCount % 25 == 0
    }
}

/// Two-tier (RAM `NSCache` + `.cachesDirectory` disk) image loader with `ImageIO` downsampling and request coalescing.
public final class ImageLoaderService: @unchecked Sendable {
    public static let shared = ImageLoaderService()

    private let cache = NSCache<NSString, NSImage>()
    private let session: URLSession
    private let coversDirectory: URL
    private let iconsDirectory: URL
    private let coordinator = InFlightImageCoordinator()

    private static let diskCacheLimitBytes: Int64 = 150 * 1024 * 1024
    private static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    public init(session: URLSession? = nil, cacheDirectory: URL? = nil) {
        cache.countLimit = 400
        cache.totalCostLimit = 120 * 1024 * 1024

        let fm = FileManager.default
        if let cacheDirectory {
            self.coversDirectory = cacheDirectory.appendingPathComponent("Covers", isDirectory: true)
            self.iconsDirectory = cacheDirectory.appendingPathComponent("Icons", isDirectory: true)
        } else {
            let cachesBase = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? fm.temporaryDirectory
            self.coversDirectory = cachesBase
                .appendingPathComponent("Yume", isDirectory: true)
                .appendingPathComponent("Covers", isDirectory: true)

            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fm.temporaryDirectory
            self.iconsDirectory = appSupport
                .appendingPathComponent("Yume", isDirectory: true)
                .appendingPathComponent("Icons", isDirectory: true)
        }

        try? fm.createDirectory(at: self.coversDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: self.iconsDirectory, withIntermediateDirectories: true)

        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 20
            cfg.httpCookieStorage = HTTPCookieStorage.shared
            self.session = URLSession(configuration: cfg)
        }
    }

    public func cachedImage(for urlString: String, maxPixelSize: CGFloat = 420) -> NSImage? {
        guard let resolved = Self.resolveURLString(urlString, baseUrl: nil) else { return nil }
        let memKey = Self.memoryKey(for: resolved, maxPixelSize: maxPixelSize)
        return cache.object(forKey: memKey as NSString)
    }

    public func loadImage(
        from urlString: String,
        headers: [String: String] = [:],
        baseUrl: String? = nil,
        maxPixelSize: CGFloat = 420
    ) async -> NSImage? {
        guard let resolvedString = Self.resolveURLString(urlString, baseUrl: baseUrl) else {
            return nil
        }

        let memKey = Self.memoryKey(for: resolvedString, maxPixelSize: maxPixelSize)
        if let hit = cache.object(forKey: memKey as NSString) {
            return hit
        }

        return await coordinator.coalesce(key: memKey) { [self] in
            if let hit = cache.object(forKey: memKey as NSString) {
                return hit
            }

            let diskURL = self.coverDiskURL(for: resolvedString)
            if FileManager.default.fileExists(atPath: diskURL.path) {
                let decodedFromDisk = await Task.detached(priority: .userInitiated) { () -> NSImage? in
                    try? FileManager.default.setAttributes(
                        [.modificationDate: Date()],
                        ofItemAtPath: diskURL.path
                    )
                    return ImageDecoder.downsample(url: diskURL, maxPixelSize: maxPixelSize)
                }.value

                if let decodedFromDisk {
                    let cost = ImageDecoder.pixelCost(of: decodedFromDisk)
                    cache.setObject(decodedFromDisk, forKey: memKey as NSString, cost: cost)
                    return decodedFromDisk
                }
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
                guard !data.isEmpty else { return nil }

                let decoded = await Task.detached(priority: .userInitiated) {
                    ImageDecoder.downsample(data: data, maxPixelSize: maxPixelSize)
                }.value

                guard let img = decoded else { return nil }
                let cost = ImageDecoder.pixelCost(of: img)
                cache.setObject(img, forKey: memKey as NSString, cost: cost)

                let shouldPrune = await coordinator.recordDiskWriteShouldPrune()
                let coversDir = self.coversDirectory
                Task.detached(priority: .utility) {
                    try? data.write(to: diskURL, options: .atomic)
                    if shouldPrune {
                        Self.pruneDiskCacheIfNeeded(in: coversDir, maxBytes: Self.diskCacheLimitBytes)
                    }
                }
                return img
            } catch {
                return nil
            }
        }
    }

    /// Memory-only synchronous check so sidebar rows never hit disk on the main thread.
    public func cachedExtensionIcon(for cacheKey: String) -> NSImage? {
        cache.object(forKey: "ext_icon::\(cacheKey)" as NSString)
    }

    public func loadExtensionIcon(
        iconUrl: String?,
        baseUrl: String?,
        cacheKey: String
    ) async -> NSImage? {
        let memKey = "ext_icon::\(cacheKey)"
        if let cached = cache.object(forKey: memKey as NSString) {
            return cached
        }

        return await coordinator.coalesce(key: memKey) { [self] in
            if let cached = cache.object(forKey: memKey as NSString) {
                return cached
            }

            let diskURL = iconDiskURL(for: cacheKey)
            if FileManager.default.fileExists(atPath: diskURL.path) {
                let decoded = await Task.detached(priority: .userInitiated) {
                    ImageDecoder.downsample(url: diskURL, maxPixelSize: 96)
                }.value
                if let decoded {
                    cache.setObject(decoded, forKey: memKey as NSString, cost: ImageDecoder.pixelCost(of: decoded))
                    return decoded
                }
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
                    let img = await Task.detached(priority: .userInitiated) {
                        ImageDecoder.downsample(data: data, maxPixelSize: 96)
                    }.value
                    guard let img, img.size.width >= 8, img.size.height >= 8 else {
                        continue
                    }
                    cache.setObject(img, forKey: memKey as NSString, cost: ImageDecoder.pixelCost(of: img))
                    Task.detached(priority: .utility) {
                        try? data.write(to: diskURL, options: .atomic)
                    }
                    return img
                } catch {
                    continue
                }
            }
            return nil
        }
    }

    private func iconDiskURL(for cacheKey: String) -> URL {
        let safe = cacheKey.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        return iconsDirectory.appendingPathComponent("\(safe.isEmpty ? "icon" : safe).png")
    }

    private func coverDiskURL(for resolvedURL: String) -> URL {
        let digest = SHA256.hash(data: Data(resolvedURL.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return coversDirectory.appendingPathComponent(hex)
    }

    private static func memoryKey(for resolvedURL: String, maxPixelSize: CGFloat) -> String {
        let bucket = max(32, Int(maxPixelSize.rounded(.up)))
        return "\(resolvedURL)#\(bucket)"
    }

    private static func resolveURLString(_ urlString: String, baseUrl: String?) -> String? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("//") {
            return "https:" + trimmed
        } else if !trimmed.hasPrefix("http"),
                  let baseUrl,
                  let base = URL(string: baseUrl),
                  let resolved = URL(string: trimmed, relativeTo: base) {
            return resolved.absoluteString
        }
        return trimmed
    }

    private static func pruneDiskCacheIfNeeded(in directory: URL, maxBytes: Int64) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .contentAccessDateKey]
        guard let files = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var entries: [(url: URL, size: Int64, touchedAt: Date)] = []
        var total: Int64 = 0
        for file in files {
            guard let values = try? file.resourceValues(forKeys: Set(keys)),
                  let fileSize = values.fileSize else {
                continue
            }
            let size = Int64(fileSize)
            let date = values.contentAccessDate ?? values.contentModificationDate ?? .distantPast
            entries.append((file, size, date))
            total += size
        }

        guard total > maxBytes else { return }

        entries.sort { $0.touchedAt < $1.touchedAt }
        let targetBytes = (maxBytes * 8) / 10
        for item in entries {
            guard total > targetBytes else { break }
            try? fm.removeItem(at: item.url)
            total -= item.size
        }
    }
}
