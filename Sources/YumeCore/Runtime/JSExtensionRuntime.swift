import Foundation
import JavaScriptCore

public enum JSExtensionError: LocalizedError, Sendable {
    case evaluationFailed(source: String, detail: String)
    case missingResult(source: String, method: String)
    case httpFailed(url: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .evaluationFailed(let source, let detail):
            return L10n.text("Runtime error in \(source): \(detail)")
        case .missingResult(let source, let method):
            return L10n.text("\(source) did not return a valid result for \(method).")
        case .httpFailed(let url, let detail):
            return L10n.text("Request failed (\(url)): \(detail)")
        }
    }
}

/// Executes a single Mangayomi JavaScript (`MProvider`) extension natively inside `JavaScriptCore`.
public final class JSExtensionRuntime: @unchecked Sendable {
    public let installedExtension: InstalledExtension
    private let queue: DispatchQueue
    private let session: URLSession
    private let domBridge = JSDOMBridge()
    private var context: JSContext?
    private var preferenceDefaults: [String: Any] = [:]
    private var requestSeq: Int = 0

    private static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    public init(
        installedExtension: InstalledExtension,
        scriptSource: String,
        session: URLSession? = nil
    ) throws {
        self.installedExtension = installedExtension
        self.queue = DispatchQueue(label: "dev.yume.js.\(installedExtension.uniqueKey)")
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 25
            cfg.timeoutIntervalForResource = 45
            cfg.httpCookieStorage = HTTPCookieStorage.shared
            cfg.httpShouldSetCookies = true
            self.session = URLSession(configuration: cfg)
        }
        try initializeContext(scriptSource: scriptSource)
    }

    private func initializeContext(scriptSource: String) throws {
        var initError: Error?
        queue.sync {
            let ctx = JSContext()!
            var lastException: String?
            ctx.exceptionHandler = { _, val in
                lastException = val?.toString() ?? L10n.text("Unknown JavaScript error")
            }

            domBridge.register(in: ctx)
            JSUtilsBridge.register(in: ctx)
            registerHTTPBridge(in: ctx)
            registerPreferencesBridge(in: ctx)

            let sourceJsonData = (try? JSONSerialization.data(withJSONObject: installedExtension.mSourceDictionary)) ?? Data("{}".utf8)
            let sourceJson = String(data: sourceJsonData, encoding: .utf8) ?? "{}"

            ctx.evaluateScript("""
            class MProvider {
                get source() { return \(sourceJson); }
                get supportsLatest() { throw new Error("supportsLatest not implemented"); }
                getHeaders(url) { throw new Error("getHeaders not implemented"); }
                async getPopular(page) { throw new Error("getPopular not implemented"); }
                async getLatestUpdates(page) { throw new Error("getLatestUpdates not implemented"); }
                async search(query, page, filters) { throw new Error("search not implemented"); }
                async getDetail(url) { throw new Error("getDetail not implemented"); }
                async getPageList(url) { throw new Error("getPageList not implemented"); }
                async getVideoList(url) { throw new Error("getVideoList not implemented"); }
                getFilterList() { throw new Error("getFilterList not implemented"); }
                getSourcePreferences() { throw new Error("getSourcePreferences not implemented"); }
            }

            globalThis.__yumeAsyncResults = {};
            globalThis.__yumeAsyncSeq = 0;

            function __yumeInvokeAsync(callExpr) {
                const token = ++globalThis.__yumeAsyncSeq;
                Promise.resolve().then(() => eval(callExpr)).then(
                    (val) => {
                        globalThis.__yumeAsyncResults[token] = { ok: true, json: JSON.stringify(val ?? null) };
                        __yume_notifyAsyncDone(token);
                    },
                    (err) => {
                        const msg = err && err.message ? err.message : String(err);
                        globalThis.__yumeAsyncResults[token] = { ok: false, error: msg };
                        __yume_notifyAsyncDone(token);
                    }
                );
                return token;
            }
            """)

            lastException = nil
            ctx.evaluateScript("""
            \(scriptSource)
            var extention = new DefaultExtension();
            """)
            if let err = lastException {
                initError = JSExtensionError.evaluationFailed(source: installedExtension.name, detail: err)
                return
            }

            // Cache default preference values declared by `getSourcePreferences()` so `SharedPreferences.get(...)` works automatically.
            lastException = nil
            if let prefsVal = ctx.evaluateScript("""
            (() => {
                try {
                    if (typeof extention.getSourcePreferences === 'function') {
                        return JSON.stringify(extention.getSourcePreferences() || []);
                    }
                } catch (_) {}
                return "[]";
            })()
            """),
               let str = prefsVal.toString(),
               let data = str.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                self.preferenceDefaults = Self.extractPreferenceDefaults(from: arr)
            }
            lastException = nil
            self.context = ctx
        }
        if let initError {
            throw initError
        }
    }

    private static func extractPreferenceDefaults(from prefs: [[String: Any]]) -> [String: Any] {
        var defaults: [String: Any] = [:]
        for item in prefs {
            guard let key = item["key"] as? String else { continue }
            if let listPref = item["listPreference"] as? [String: Any],
               let entries = listPref["entryValues"] as? [Any] {
                let idx = listPref["valueIndex"] as? Int ?? 0
                if idx >= 0 && idx < entries.count {
                    defaults[key] = entries[idx]
                }
            } else if let multi = item["multiSelectListPreference"] as? [String: Any] {
                defaults[key] = multi["values"] as? [Any] ?? []
            } else if let edit = item["editTextPreference"] as? [String: Any] {
                defaults[key] = edit["value"] as? String ?? ""
            } else if let sw = item["switchPreferenceCompat"] as? [String: Any] {
                defaults[key] = sw["value"] as? Bool ?? false
            } else if let cb = item["checkBoxPreference"] as? [String: Any] {
                defaults[key] = cb["value"] as? Bool ?? false
            }
        }
        return defaults
    }

    private func registerPreferencesBridge(in ctx: JSContext) {
        let sourceKey = installedExtension.uniqueKey
        let prefPrefix = "yume.ext.\(sourceKey)."

        let getPref: @convention(block) (String, JSValue?) -> Any = { [weak self] key, fallback in
            if let stored = UserDefaults.standard.object(forKey: prefPrefix + key) {
                return stored
            }
            if let def = self?.preferenceDefaults[key] {
                return def
            }
            if let fallback, !fallback.isUndefined, !fallback.isNull, let obj = fallback.toObject() {
                return obj
            }
            return ""
        }

        let getPrefStr: @convention(block) (String, String) -> String = { [weak self] key, defaultVal in
            if let stored = UserDefaults.standard.string(forKey: prefPrefix + key) {
                return stored
            }
            if let def = self?.preferenceDefaults[key] as? String {
                return def
            }
            return defaultVal
        }

        let setPrefStr: @convention(block) (String, String) -> Void = { key, value in
            UserDefaults.standard.set(value, forKey: prefPrefix + key)
        }

        ctx.setObject(getPref, forKeyedSubscript: "__yume_pref_get" as NSString)
        ctx.setObject(getPrefStr, forKeyedSubscript: "__yume_pref_getString" as NSString)
        ctx.setObject(setPrefStr, forKeyedSubscript: "__yume_pref_setString" as NSString)

        ctx.evaluateScript("""
        class SharedPreferences {
            get(key, defaultValue) { return __yume_pref_get(String(key), defaultValue); }
            getString(key, defaultValue) { return __yume_pref_getString(String(key), String(defaultValue ?? '')); }
            setString(key, value) { __yume_pref_setString(String(key), String(value ?? '')); }
        }
        """)
    }

    private func registerHTTPBridge(in ctx: JSContext) {
        let dispatchHttp: @convention(block) (Int, String, String, String, String, String) -> Void = { [weak self] reqId, method, urlStr, headersJson, bodyJson, renderOptionsJson in
            guard let self else { return }
            self.performHTTPRequest(
                reqId: reqId,
                method: method,
                urlString: urlStr,
                headersJson: headersJson,
                bodyJson: bodyJson,
                renderOptionsJson: renderOptionsJson
            )
        }

        ctx.setObject(dispatchHttp, forKeyedSubscript: "__yume_http_dispatch" as NSString)

        ctx.evaluateScript("""
        globalThis.__yumeHttpPending = {};
        globalThis.__yumeHttpSeq = 0;

        function __yume_resolveHttp(reqId, responseJson) {
            const p = globalThis.__yumeHttpPending[reqId];
            if (!p) return;
            delete globalThis.__yumeHttpPending[reqId];
            try {
                p.resolve(JSON.parse(responseJson));
            } catch (e) {
                p.reject(e);
            }
        }

        function __yume_rejectHttp(reqId, errMsg) {
            const p = globalThis.__yumeHttpPending[reqId];
            if (!p) return;
            delete globalThis.__yumeHttpPending[reqId];
            p.reject(new Error(errMsg || 'Network error'));
        }

        class Client {
            constructor(reqcopyWith) {
                this.reqcopyWith = reqcopyWith || {};
            }
            _send(method, url, headers, body, renderOptions = null) {
                return new Promise((resolve, reject) => {
                    const reqId = ++globalThis.__yumeHttpSeq;
                    globalThis.__yumeHttpPending[reqId] = { resolve, reject };
                    let hJson = "{}";
                    try { hJson = JSON.stringify(headers || {}); } catch (_) {}
                    let bJson = "null";
                    try { bJson = body === undefined ? "null" : JSON.stringify(body); } catch (_) {}
                    __yume_http_dispatch(reqId, method, String(url || ''), hJson, bJson, JSON.stringify(renderOptions));
                });
            }
            head(url, headers) { return this._send('HEAD', url, headers, null); }
            get(url, headers) { return this._send('GET', url, headers, null); }
            getRendered(url, options) { return this._send('GET', url, null, null, options ?? {}); }
            post(url, headers, body) { return this._send('POST', url, headers, body); }
            put(url, headers, body) { return this._send('PUT', url, headers, body); }
            delete(url, headers, body) { return this._send('DELETE', url, headers, body); }
            patch(url, headers, body) { return this._send('PATCH', url, headers, body); }
        }
        """)
    }

    private func performHTTPRequest(
        reqId: Int,
        method: String,
        urlString: String,
        headersJson: String,
        bodyJson: String,
        renderOptionsJson: String
    ) {
        let resolvedURL: URL?
        if let direct = URL(string: urlString), direct.scheme != nil {
            resolvedURL = direct
        } else if let base = URL(string: installedExtension.baseUrl) {
            resolvedURL = URL(string: urlString, relativeTo: base)
        } else {
            resolvedURL = URL(string: urlString)
        }

        guard let url = resolvedURL else {
            resolveJSHTTPRejection(reqId: reqId, message: L10n.text("Invalid URL: \(urlString)"))
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = method

        var appliedHeaders: [String: String] = [:]
        if let hData = headersJson.data(using: .utf8),
           let hObj = try? JSONSerialization.jsonObject(with: hData) as? [String: Any] {
            for (k, v) in hObj {
                let s = String(describing: v).trimmingCharacters(in: .whitespacesAndNewlines)
                // Never forward an empty User-Agent header.
                if k.lowercased() == "user-agent" && s.isEmpty { continue }
                request.setValue(s, forHTTPHeaderField: k)
                appliedHeaders[k] = s
            }
        }

        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
            appliedHeaders["User-Agent"] = Self.defaultUserAgent
        }

        if bodyJson != "null", let bData = bodyJson.data(using: .utf8),
           let bVal = try? JSONSerialization.jsonObject(with: bData, options: [.fragmentsAllowed]) {
            if let str = bVal as? String {
                request.httpBody = str.data(using: .utf8)
            } else if let dict = bVal as? [String: Any] {
                let contentType = request.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
                if contentType.contains("application/json") {
                    request.httpBody = try? JSONSerialization.data(withJSONObject: dict)
                } else {
                    var comps = URLComponents()
                    comps.queryItems = dict.map { URLQueryItem(name: $0.key, value: String(describing: $0.value)) }
                    request.httpBody = comps.percentEncodedQuery?.data(using: .utf8)
                }
            } else {
                request.httpBody = try? JSONSerialization.data(withJSONObject: bVal)
            }
        }

        let complete: @Sendable (Data?, URLResponse?, Error?) -> Void = { [weak self, appliedHeaders] data, response, error in
            guard let self else { return }
            if let error {
                self.resolveJSHTTPRejection(reqId: reqId, message: error.localizedDescription)
                return
            }

            let httpResp = response as? HTTPURLResponse
            let statusCode = httpResp?.statusCode ?? 200
            var respHeaders: [String: String] = [:]
            if let all = httpResp?.allHeaderFields {
                for (k, v) in all {
                    respHeaders[String(describing: k).lowercased()] = String(describing: v)
                }
            }

            let bodyString: String
            if let data {
                bodyString = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1)
                    ?? ""
            } else {
                bodyString = ""
            }

            let payload: [String: Any] = [
                "body": bodyString,
                "headers": respHeaders,
                "isRedirect": (300..<400).contains(statusCode),
                "persistentConnection": true,
                "reasonPhrase": HTTPURLResponse.localizedString(forStatusCode: statusCode),
                "statusCode": statusCode,
                "request": [
                    "headers": appliedHeaders,
                    "method": method,
                    "url": httpResp?.url?.absoluteString ?? urlString
                ]
            ]

            guard let jsonData = try? JSONSerialization.data(withJSONObject: payload),
                  let jsonText = String(data: jsonData, encoding: .utf8) else {
                self.resolveJSHTTPRejection(reqId: reqId, message: L10n.text("Could not encode the HTTP response."))
                return
            }

            self.queue.async { [weak self] in
                guard let ctx = self?.context else { return }
                let fn = ctx.objectForKeyedSubscript("__yume_resolveHttp")
                fn?.call(withArguments: [reqId, jsonText])
            }
        }

        if renderOptionsJson != "null" {
            guard method == "GET", let host = URL(string: installedExtension.baseUrl)?.host,
                  RenderedWebPage.allows(url, host: host),
                  let options = try? JSONDecoder().decode(RenderedWebPage.Selection.self, from: Data(renderOptionsJson.utf8)) else {
                resolveJSHTTPRejection(reqId: reqId, message: L10n.text("Rendered requests require valid selectors and an HTTPS URL on the source’s host."))
                return
            }
            Task { @MainActor [request] in
                do {
                    let (data, response) = try await RenderedWebPage(host: host, selection: options).load(request)
                    complete(data, response, nil)
                } catch {
                    complete(nil, nil, error)
                }
            }
        } else {
            session.dataTask(with: request, completionHandler: complete).resume()
        }
    }

    private func resolveJSHTTPRejection(reqId: Int, message: String) {
        queue.async { [weak self] in
            guard let ctx = self?.context else { return }
            let fn = ctx.objectForKeyedSubscript("__yume_rejectHttp")
            fn?.call(withArguments: [reqId, message])
        }
    }

    // MARK: - Async JS Execution

    private var pendingAsyncContinuations: [Int: CheckedContinuation<String, Error>] = [:]

    private func callAsyncMethodJSON(_ callExpression: String, methodName: String) async throws -> Any {
        let jsonString: String = try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self, let ctx = self.context else {
                    continuation.resume(throwing: JSExtensionError.missingResult(source: "Yume", method: methodName))
                    return
                }

                if self.pendingAsyncContinuations.isEmpty {
                    self.domBridge.reset()
                }

                let notifyBlock: @convention(block) (Int) -> Void = { [weak self] token in
                    guard let self, let ctx = self.context else { return }
                    guard let cont = self.pendingAsyncContinuations.removeValue(forKey: token) else { return }
                    let resultsObj = ctx.objectForKeyedSubscript("__yumeAsyncResults")
                    let entry = resultsObj?.objectForKeyedSubscript(token)
                    resultsObj?.deleteProperty(String(token))

                    let ok = entry?.objectForKeyedSubscript("ok")?.toBool() ?? false
                    if ok {
                        let jsonStr = entry?.objectForKeyedSubscript("json")?.toString() ?? "null"
                        cont.resume(returning: jsonStr)
                    } else {
                        let errMsg = entry?.objectForKeyedSubscript("error")?.toString() ?? L10n.text("Unknown JavaScript error")
                        cont.resume(throwing: JSExtensionError.evaluationFailed(source: self.installedExtension.name, detail: errMsg))
                    }
                }
                ctx.setObject(notifyBlock, forKeyedSubscript: "__yume_notifyAsyncDone" as NSString)

                var syncError: String?
                ctx.exceptionHandler = { _, val in
                    syncError = val?.toString()
                }
                let invoker = ctx.objectForKeyedSubscript("__yumeInvokeAsync")
                guard let tokenVal = invoker?.call(withArguments: [callExpression]) else {
                    continuation.resume(throwing: JSExtensionError.evaluationFailed(source: self.installedExtension.name, detail: syncError ?? L10n.text("Invalid extension call")))
                    return
                }
                if let syncError {
                    continuation.resume(throwing: JSExtensionError.evaluationFailed(source: self.installedExtension.name, detail: syncError))
                    return
                }
                let token = Int(tokenVal.toInt32())
                // Check if Promise already settled synchronously on microtask queue before storing continuation
                let resultsObj = ctx.objectForKeyedSubscript("__yumeAsyncResults")
                if let entry = resultsObj?.objectForKeyedSubscript(token), !entry.isUndefined {
                    resultsObj?.deleteProperty(String(token))
                    let ok = entry.objectForKeyedSubscript("ok")?.toBool() ?? false
                    if ok {
                        continuation.resume(returning: entry.objectForKeyedSubscript("json")?.toString() ?? "null")
                    } else {
                        let errMsg = entry.objectForKeyedSubscript("error")?.toString() ?? L10n.text("Unknown JavaScript error")
                        continuation.resume(throwing: JSExtensionError.evaluationFailed(source: self.installedExtension.name, detail: errMsg))
                    }
                } else {
                    self.pendingAsyncContinuations[token] = continuation
                }
            }
        }

        guard let data = jsonString.data(using: .utf8) else {
            throw JSExtensionError.missingResult(source: installedExtension.name, method: methodName)
        }
        return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    // MARK: - Public MProvider API

    public func getHeaders() async -> [String: String] {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self, let ctx = self.context else {
                    continuation.resume(returning: [:])
                    return
                }
                let baseJson = Self.jsStringLiteral(self.installedExtension.baseUrl)
                let res = ctx.evaluateScript("""
                (() => {
                    try {
                        return JSON.stringify(extention.getHeaders(\(baseJson)) || {});
                    } catch (_) {
                        return "{}";
                    }
                })()
                """)
                guard let str = res?.toString(),
                      let data = str.data(using: .utf8),
                      let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    continuation.resume(returning: [:])
                    return
                }
                var headers: [String: String] = [:]
                for (k, v) in dict {
                    let s = String(describing: v).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !s.isEmpty { headers[k] = s }
                }
                continuation.resume(returning: headers)
            }
        }
    }

    public func getPopular(page: Int) async throws -> MangaPageResult {
        let raw = try await callAsyncMethodJSON("extention.getPopular(\(page))", methodName: "getPopular")
        return parseMangaPageResult(raw)
    }

    public func getLatestUpdates(page: Int) async throws -> MangaPageResult {
        let raw = try await callAsyncMethodJSON("extention.getLatestUpdates(\(page))", methodName: "getLatestUpdates")
        return parseMangaPageResult(raw)
    }

    public func search(query: String, page: Int) async throws -> MangaPageResult {
        let q = Self.jsStringLiteral(query)
        let expr = """
        (() => {
            let filters = [];
            try { filters = extention.getFilterList() || []; } catch (_) { filters = []; }
            return extention.search(\(q), \(page), filters);
        })()
        """
        let raw = try await callAsyncMethodJSON(expr, methodName: "search")
        return parseMangaPageResult(raw)
    }

    public func getDetail(url: String) async throws -> MangaDetail {
        let u = Self.jsStringLiteral(url)
        let raw = try await callAsyncMethodJSON("extention.getDetail(\(u))", methodName: "getDetail")
        guard let dict = raw as? [String: Any] else {
            throw JSExtensionError.missingResult(source: installedExtension.name, method: "getDetail")
        }

        let name = (dict["name"] as? String) ?? (dict["title"] as? String) ?? ""
        let link = (dict["link"] as? String) ?? (dict["url"] as? String) ?? url
        let imageUrl = resolveURLString(dict["imageUrl"] as? String ?? "")
        let author = (dict["author"] as? String) ?? ""
        let artist = (dict["artist"] as? String) ?? ""
        let description = (dict["description"] as? String) ?? ""
        let genres = (dict["genre"] as? [String]) ?? (dict["genres"] as? [String]) ?? []
        let statusRaw = dict["status"] as? Int ?? 5
        let status = MangaStatus(rawValue: statusRaw) ?? .unknown

        var chapters: [ChapterInfo] = []
        if let rawChs = (dict["chapters"] as? [[String: Any]]) ?? (dict["episodes"] as? [[String: Any]]) {
            for ch in rawChs {
                let chName = (ch["name"] as? String) ?? L10n.text("Chapter")
                let chUrl = (ch["url"] as? String) ?? ""
                guard !chUrl.isEmpty else { continue }
                let dateUpload = ch["dateUpload"].map { String(describing: $0) }
                let scanlator = (ch["scanlator"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                chapters.append(
                    ChapterInfo(
                        name: chName,
                        url: chUrl,
                        dateUpload: dateUpload,
                        scanlator: scanlator
                    )
                )
            }
        }

        return MangaDetail(
            name: name,
            link: link,
            imageUrl: imageUrl,
            author: author,
            artist: artist,
            description: description,
            genres: genres,
            status: status,
            chapters: chapters
        )
    }

    public func getPageList(url: String) async throws -> [PageItem] {
        let u = Self.jsStringLiteral(url)
        let raw = try await callAsyncMethodJSON("extention.getPageList(\(u))", methodName: "getPageList")
        guard let arr = raw as? [Any] else {
            throw JSExtensionError.missingResult(source: installedExtension.name, method: "getPageList")
        }

        var pages: [PageItem] = []
        var seen = Set<String>()
        for item in arr {
            if let str = item as? String {
                let resolved = resolveURLString(str.trimmingCharacters(in: .whitespacesAndNewlines))
                if !resolved.isEmpty && seen.insert(resolved).inserted {
                    pages.append(PageItem(index: pages.count, url: resolved))
                }
            } else if let dict = item as? [String: Any], let rawUrl = dict["url"] as? String {
                let resolved = resolveURLString(rawUrl.trimmingCharacters(in: .whitespacesAndNewlines))
                var headers: [String: String] = [:]
                if let rawH = dict["headers"] as? [String: Any] {
                    for (k, v) in rawH {
                        headers[k] = String(describing: v)
                    }
                }
                if !resolved.isEmpty && seen.insert(resolved).inserted {
                    pages.append(PageItem(index: pages.count, url: resolved, headers: headers))
                }
            }
        }
        return pages
    }

    private func parseMangaPageResult(_ raw: Any) -> MangaPageResult {
        guard let dict = raw as? [String: Any] else {
            return MangaPageResult(list: [], hasNextPage: false)
        }
        let hasNextPage = dict["hasNextPage"] as? Bool ?? false
        let rawList = dict["list"] as? [[String: Any]] ?? []
        let list: [MangaSummary] = rawList.compactMap { item in
            let title = ((item["name"] as? String) ?? (item["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let link = ((item["link"] as? String) ?? (item["url"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, !link.isEmpty else { return nil }
            let imageUrl = resolveURLString((item["imageUrl"] as? String) ?? "")
            let author = item["author"] as? String
            let desc = item["description"] as? String
            let statusInt = item["status"] as? Int ?? 5
            let genres = item["genre"] as? [String] ?? []
            return MangaSummary(
                sourceKey: installedExtension.uniqueKey,
                sourceName: installedExtension.name,
                sourceLang: installedExtension.displayLang,
                name: title,
                link: link,
                imageUrl: imageUrl,
                author: author,
                description: desc,
                status: MangaStatus(rawValue: statusInt) ?? .unknown,
                genres: genres
            )
        }
        return MangaPageResult(list: list, hasNextPage: hasNextPage)
    }

    private func resolveURLString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return trimmed
        }
        if trimmed.hasPrefix("//") {
            return "https:" + trimmed
        }
        if let base = URL(string: installedExtension.baseUrl),
           let resolved = URL(string: trimmed, relativeTo: base) {
            return resolved.absoluteString
        }
        return trimmed
    }

    private static func jsStringLiteral(_ str: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [str]),
           let json = String(data: data, encoding: .utf8),
           json.count >= 2 {
            return String(json.dropFirst().dropLast())
        }
        return "\"\""
    }
}
