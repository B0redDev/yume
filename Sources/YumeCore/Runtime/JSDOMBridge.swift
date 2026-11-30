import Foundation
import JavaScriptCore
import SwiftSoup

/// Bridges Mangayomi's synchronous `Document` and `Element` DOM API onto `SwiftSoup` inside a `JSContext`.
final class JSDOMBridge {
    private var elements: [Int: Element?] = [:]
    private var nextKey: Int = 0

    func reset() {
        elements.removeAll(keepingCapacity: true)
        nextKey = 0
    }

    private func store(_ element: Element?) -> Int {
        nextKey += 1
        elements[nextKey] = element
        return nextKey
    }

    private func get(_ key: Int) -> Element? {
        elements[key] ?? nil
    }

    private func parseDocument(_ html: String) -> Document? {
        try? SwiftSoup.parse(html)
    }

    private func normalizeSelector(_ selector: String) -> String {
        selector.replacingOccurrences(of: ":inot(", with: ":not(")
    }

    private func selectWithTailwindFallback(in root: Element, selector: String) -> [Element] {
        let normalized = normalizeSelector(selector)
        if let found = try? root.select(normalized), !found.isEmpty() {
            return found.array()
        }
        // Mangayomi's Dart `pseudom` engine strips `:...` from Tailwind classes like `lg:grid-cols-5`.
        let pattern = #"\.(sm|md|lg|xl|2xl)(?=[^a-zA-Z0-9_-]|$)"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(normalized.startIndex..., in: normalized)
            let rewritten = regex.stringByReplacingMatches(
                in: normalized,
                range: range,
                withTemplate: #"[class*="$1:"]"#
            )
            if rewritten != normalized, let found = try? root.select(rewritten) {
                return found.array()
            }
        }
        return []
    }

    private func extractAttribute(_ el: Element, candidates: [String]) -> String {
        for key in candidates {
            if let value = try? el.attr(key), !value.isEmpty {
                return value
            }
        }
        return ""
    }

    private func regexFirstCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    private func resolveSrc(_ el: Element?) -> String {
        guard let el else { return "" }
        let direct = extractAttribute(el, candidates: ["data-src", "data-lazy-src", "data-original", "src"])
        if !direct.isEmpty && !direct.hasPrefix("data:image/svg") && !direct.hasPrefix("data:image/gif") {
            return direct
        }
        if let src = try? el.attr("src"), !src.isEmpty {
            return src
        }
        if let img = try? el.select("img").first() {
            let nested = extractAttribute(img, candidates: ["data-src", "data-lazy-src", "data-original", "src"])
            if !nested.isEmpty { return nested }
        }
        if let html = try? el.outerHtml(),
           let found = regexFirstCapture(#"(?:data-src|src)\s*=\s*["']([^"']+)["']"#, in: html) {
            return found
        }
        return ""
    }

    private func resolveImg(_ el: Element?) -> String {
        guard let el else { return "" }
        if let img = try? el.select("img").first() {
            let val = resolveSrc(img)
            if !val.isEmpty { return val }
        }
        return resolveSrc(el)
    }

    private func resolveHref(_ el: Element?) -> String {
        guard let el else { return "" }
        if let href = try? el.attr("href"), !href.isEmpty {
            return href
        }
        if let a = try? el.select("a").first(), let href = try? a.attr("href"), !href.isEmpty {
            return href
        }
        if let html = try? el.outerHtml(),
           let found = regexFirstCapture(#"href\s*=\s*["']([^"']+)["']"#, in: html) {
            return found
        }
        return ""
    }

    private func resolveDataSrc(_ el: Element?) -> String {
        guard let el else { return "" }
        if let ds = try? el.attr("data-src"), !ds.isEmpty {
            return ds
        }
        if let html = try? el.outerHtml(),
           let found = regexFirstCapture(#"data-src\s*=\s*["']([^"']+)["']"#, in: html) {
            return found
        }
        return ""
    }

    private func evalXPath(html: String, xpath: String) -> [String] {
        guard let xml = try? XMLDocument(xmlString: html, options: [.documentTidyHTML]),
              let nodes = try? xml.nodes(forXPath: xpath) else {
            return []
        }
        return nodes.compactMap { node in
            if let s = node.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                return s
            }
            return nil
        }
    }

    func register(in context: JSContext) {
        let docGetElement: @convention(block) (String, String) -> Int = { [weak self] html, type in
            guard let self else { return 0 }
            let doc = self.parseDocument(html)
            let el: Element?
            switch type {
            case "body": el = doc?.body()
            case "head": el = doc?.head()
            case "documentElement": el = doc
            default: el = doc?.parent()
            }
            return self.store(el)
        }

        let docGetString: @convention(block) (String, String) -> String = { [weak self] html, type in
            guard let self, let doc = self.parseDocument(html) else { return "" }
            switch type {
            case "text": return (try? doc.text()) ?? ""
            default: return (try? doc.outerHtml()) ?? ""
            }
        }

        let docSelectFirst: @convention(block) (String, String) -> Int = { [weak self] html, selector in
            guard let self else { return 0 }
            let el = self.parseDocument(html).flatMap { self.selectWithTailwindFallback(in: $0, selector: selector).first }
            return self.store(el)
        }

        let docSelect: @convention(block) (String, String) -> [Int] = { [weak self] html, selector in
            guard let self, let doc = self.parseDocument(html) else {
                return []
            }
            return self.selectWithTailwindFallback(in: doc, selector: selector).map { self.store($0) }
        }

        let docGetElementsBy: @convention(block) (String, String, String) -> [Int] = { [weak self] html, type, name in
            guard let self, let doc = self.parseDocument(html) else { return [] }
            let found: Elements?
            switch type {
            case "children": found = doc.children()
            case "getElementsByTagName": found = try? doc.getElementsByTag(name)
            default: found = try? doc.getElementsByClass(name)
            }
            return (found?.array() ?? []).map { self.store($0) }
        }

        let docGetElementById: @convention(block) (String, String) -> Int = { [weak self] html, id in
            guard let self else { return 0 }
            let doc = self.parseDocument(html)
            let el = try? doc?.getElementById(id)
            return self.store(el)
        }

        let docAttr: @convention(block) (String, String) -> String = { [weak self] html, attr in
            guard let self, let doc = self.parseDocument(html) else { return "" }
            return (try? doc.attr(attr)) ?? ""
        }

        let docHasAttr: @convention(block) (String, String) -> Bool = { [weak self] html, attr in
            guard let self, let doc = self.parseDocument(html) else { return false }
            return doc.hasAttr(attr)
        }

        let docXPathFirst: @convention(block) (String, String) -> String = { [weak self] html, xpath in
            guard let self else { return "" }
            return self.evalXPath(html: html, xpath: xpath).first ?? ""
        }

        let docXPath: @convention(block) (String, String) -> [String] = { [weak self] html, xpath in
            guard let self else { return [] }
            return self.evalXPath(html: html, xpath: xpath)
        }

        let eleGetString: @convention(block) (String, Int) -> String = { [weak self] type, key in
            guard let self, let el = self.get(key) else { return "" }
            switch type {
            case "text": return (try? el.text()) ?? ""
            case "innerHtml": return (try? el.html()) ?? ""
            case "outerHtml": return (try? el.outerHtml()) ?? ""
            case "className": return (try? el.className()) ?? ""
            case "localName": return el.tagName()
            case "namespaceUri": return ""
            case "getSrc": return self.resolveSrc(el)
            case "getImg": return self.resolveImg(el)
            case "getHref": return self.resolveHref(el)
            case "getDataSrc": return self.resolveDataSrc(el)
            default: return self.resolveDataSrc(el)
            }
        }

        let eleSelectFirst: @convention(block) (String, Int) -> Int = { [weak self] selector, key in
            guard let self else { return 0 }
            let match = self.get(key).flatMap { self.selectWithTailwindFallback(in: $0, selector: selector).first }
            return self.store(match)
        }

        let eleSelect: @convention(block) (String, Int) -> [Int] = { [weak self] selector, key in
            guard let self, let el = self.get(key) else {
                return []
            }
            return self.selectWithTailwindFallback(in: el, selector: selector).map { self.store($0) }
        }

        let eleSibling: @convention(block) (String, Int) -> Int = { [weak self] type, key in
            guard let self else { return 0 }
            let el = self.get(key)
            let sib: Element?
            if type == "nextElementSibling" {
                sib = try? el?.nextElementSibling()
            } else {
                sib = try? el?.previousElementSibling()
            }
            return self.store(sib)
        }

        let eleGetElementsBy: @convention(block) (String, String, Int) -> [Int] = { [weak self] type, name, key in
            guard let self, let el = self.get(key) else { return [] }
            let found: Elements?
            switch type {
            case "children": found = el.children()
            case "getElementsByTagName": found = try? el.getElementsByTag(name)
            default: found = try? el.getElementsByClass(name)
            }
            return (found?.array() ?? []).map { self.store($0) }
        }

        let eleAttr: @convention(block) (String, Int) -> String = { [weak self] attr, key in
            guard let self, let el = self.get(key) else { return "" }
            return (try? el.attr(attr)) ?? ""
        }

        let eleHasAttr: @convention(block) (String, Int) -> Bool = { [weak self] attr, key in
            guard let self, let el = self.get(key) else { return false }
            return el.hasAttr(attr)
        }

        let eleXPathFirst: @convention(block) (String, Int) -> String = { [weak self] xpath, key in
            guard let self, let el = self.get(key), let html = try? el.outerHtml() else { return "" }
            return self.evalXPath(html: html, xpath: xpath).first ?? ""
        }

        let eleXPath: @convention(block) (String, Int) -> [String] = { [weak self] xpath, key in
            guard let self, let el = self.get(key), let html = try? el.outerHtml() else { return [] }
            return self.evalXPath(html: html, xpath: xpath)
        }

        context.setObject(docGetElement, forKeyedSubscript: "__yume_doc_getElement" as NSString)
        context.setObject(docGetString, forKeyedSubscript: "__yume_doc_getString" as NSString)
        context.setObject(docSelectFirst, forKeyedSubscript: "__yume_doc_selectFirst" as NSString)
        context.setObject(docSelect, forKeyedSubscript: "__yume_doc_select" as NSString)
        context.setObject(docGetElementsBy, forKeyedSubscript: "__yume_doc_getElementsBy" as NSString)
        context.setObject(docGetElementById, forKeyedSubscript: "__yume_doc_getElementById" as NSString)
        context.setObject(docAttr, forKeyedSubscript: "__yume_doc_attr" as NSString)
        context.setObject(docHasAttr, forKeyedSubscript: "__yume_doc_hasAttr" as NSString)
        context.setObject(docXPathFirst, forKeyedSubscript: "__yume_doc_xpathFirst" as NSString)
        context.setObject(docXPath, forKeyedSubscript: "__yume_doc_xpath" as NSString)

        context.setObject(eleGetString, forKeyedSubscript: "__yume_ele_getString" as NSString)
        context.setObject(eleSelectFirst, forKeyedSubscript: "__yume_ele_selectFirst" as NSString)
        context.setObject(eleSelect, forKeyedSubscript: "__yume_ele_select" as NSString)
        context.setObject(eleSibling, forKeyedSubscript: "__yume_ele_sibling" as NSString)
        context.setObject(eleGetElementsBy, forKeyedSubscript: "__yume_ele_getElementsBy" as NSString)
        context.setObject(eleAttr, forKeyedSubscript: "__yume_ele_attr" as NSString)
        context.setObject(eleHasAttr, forKeyedSubscript: "__yume_ele_hasAttr" as NSString)
        context.setObject(eleXPathFirst, forKeyedSubscript: "__yume_ele_xpathFirst" as NSString)
        context.setObject(eleXPath, forKeyedSubscript: "__yume_ele_xpath" as NSString)

        context.evaluateScript("""
        class Document {
            constructor(html) {
                this.html = typeof html === 'string' ? html : '';
            }
            get body() { return new Element(__yume_doc_getElement(this.html, 'body')); }
            get documentElement() { return new Element(__yume_doc_getElement(this.html, 'documentElement')); }
            get head() { return new Element(__yume_doc_getElement(this.html, 'head')); }
            get parent() { return new Element(__yume_doc_getElement(this.html, 'parent')); }
            get text() { return __yume_doc_getString(this.html, 'text'); }
            get outerHtml() { return __yume_doc_getString(this.html, 'outerHtml'); }
            selectFirst(selector) {
                return new Element(__yume_doc_selectFirst(this.html, String(selector || '')));
            }
            select(selector) {
                return (__yume_doc_select(this.html, String(selector || '')) || []).map(k => new Element(k));
            }
            get children() {
                return (__yume_doc_getElementsBy(this.html, 'children', '') || []).map(k => new Element(k));
            }
            getElementsByTagName(name) {
                return (__yume_doc_getElementsBy(this.html, 'getElementsByTagName', String(name || '')) || []).map(k => new Element(k));
            }
            getElementsByClassName(name) {
                return (__yume_doc_getElementsBy(this.html, 'getElementsByClassName', String(name || '')) || []).map(k => new Element(k));
            }
            getElementById(id) {
                return new Element(__yume_doc_getElementById(this.html, String(id || '')));
            }
            attr(name) { return __yume_doc_attr(this.html, String(name || '')); }
            hasAttr(name) { return Boolean(__yume_doc_hasAttr(this.html, String(name || ''))); }
            xpathFirst(xp) { return __yume_doc_xpathFirst(this.html, String(xp || '')); }
            xpath(xp) { return __yume_doc_xpath(this.html, String(xp || '')) || []; }
        }

        class Element {
            constructor(key) { this.key = key || 0; }
            get text() { return __yume_ele_getString('text', this.key); }
            get outerHtml() { return __yume_ele_getString('outerHtml', this.key); }
            get innerHtml() { return __yume_ele_getString('innerHtml', this.key); }
            get className() { return __yume_ele_getString('className', this.key); }
            get localName() { return __yume_ele_getString('localName', this.key); }
            get namespaceUri() { return ''; }
            get getSrc() { return __yume_ele_getString('getSrc', this.key); }
            get getImg() { return __yume_ele_getString('getImg', this.key); }
            get getHref() { return __yume_ele_getString('getHref', this.key); }
            get getDataSrc() { return __yume_ele_getString('getDataSrc', this.key); }
            get previousElementSibling() { return new Element(__yume_ele_sibling('previousElementSibling', this.key)); }
            get nextElementSibling() { return new Element(__yume_ele_sibling('nextElementSibling', this.key)); }
            get children() {
                return (__yume_ele_getElementsBy('children', '', this.key) || []).map(k => new Element(k));
            }
            getElementsByTagName(name) {
                return (__yume_ele_getElementsBy('getElementsByTagName', String(name || ''), this.key) || []).map(k => new Element(k));
            }
            getElementsByClassName(name) {
                return (__yume_ele_getElementsBy('getElementsByClassName', String(name || ''), this.key) || []).map(k => new Element(k));
            }
            selectFirst(selector) {
                return new Element(__yume_ele_selectFirst(String(selector || ''), this.key));
            }
            select(selector) {
                return (__yume_ele_select(String(selector || ''), this.key) || []).map(k => new Element(k));
            }
            attr(name) { return __yume_ele_attr(String(name || ''), this.key); }
            hasAttr(name) { return Boolean(__yume_ele_hasAttr(String(name || ''), this.key)); }
            xpathFirst(xp) { return __yume_ele_xpathFirst(String(xp || ''), this.key); }
            xpath(xp) { return __yume_ele_xpath(String(xp || ''), this.key) || []; }
        }

        function parseHtml(html) {
            return new Document(html);
        }
        """)
    }
}
