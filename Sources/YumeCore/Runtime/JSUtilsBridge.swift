import CommonCrypto
import CryptoKit
import Foundation
import JavaScriptCore

/// Registers Mangayomi's global JS utilities (`String` helpers, Base64, `parseDates`, `unpackJs`, AES crypto).
enum JSUtilsBridge {
    static func register(in context: JSContext, logger: (@Sendable (String) -> Void)? = nil) {
        let logFn: @convention(block) (String) -> Void = { msg in
            logger?(msg)
        }

        let btoaFn: @convention(block) (String) -> String = { input in
            Data(input.utf8).base64EncodedString()
        }

        let atobFn: @convention(block) (String) -> String = { input in
            let cleaned = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let data = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters),
                  let decoded = String(data: data, encoding: .utf8) else {
                return ""
            }
            return decoded
        }

        let parseDatesFn: @convention(block) ([Any], String, String) -> [String] = { values, format, localeId in
            values.map { raw in
                let text = String(describing: raw).trimmingCharacters(in: .whitespacesAndNewlines)
                if let ms = parseDateToEpochMillis(text, format: format, localeIdentifier: localeId) {
                    return String(Int64(ms))
                }
                return String(Int64(Date().timeIntervalSince1970 * 1000))
            }
        }

        let decryptAESGCMFn: @convention(block) (String, String, String, String) -> String = { encryptedB64, keyHex, ivHex, tagHex in
            guard let keyData = Data(hexString: keyHex),
                  let ivData = Data(hexString: ivHex),
                  let cipherRaw = Data(base64Encoded: encryptedB64) else {
                return ""
            }
            let tagData = Data(hexString: tagHex) ?? Data()
            var combined = ivData
            combined.append(cipherRaw)
            if !tagData.isEmpty {
                combined.append(tagData)
            }
            guard let sealed = try? AES.GCM.SealedBox(combined: combined),
                  let plain = try? AES.GCM.open(sealed, using: SymmetricKey(data: keyData)),
                  let str = String(data: plain, encoding: .utf8) else {
                return ""
            }
            return str
        }

        let cryptoHandlerFn: @convention(block) (String, String, String, Bool) -> String = { text, ivStr, secretKeyStr, encrypt in
            guard let keyData = secretKeyStr.data(using: .utf8),
                  let ivData = ivStr.data(using: .utf8) else {
                return ""
            }
            var fixedKey = Data(count: kCCKeySizeAES256)
            fixedKey.withUnsafeMutableBytes { dst in
                let copyCount = min(keyData.count, kCCKeySizeAES256)
                _ = keyData.prefix(copyCount).copyBytes(to: dst)
            }
            var fixedIV = Data(count: kCCBlockSizeAES128)
            fixedIV.withUnsafeMutableBytes { dst in
                let copyCount = min(ivData.count, kCCBlockSizeAES128)
                _ = ivData.prefix(copyCount).copyBytes(to: dst)
            }

            if encrypt {
                guard let plain = text.data(using: .utf8),
                      let out = aesCBCCrypt(operation: CCOperation(kCCEncrypt), data: plain, key: fixedKey, iv: fixedIV) else {
                    return ""
                }
                return out.base64EncodedString()
            } else {
                guard let cipher = Data(base64Encoded: text),
                      let out = aesCBCCrypt(operation: CCOperation(kCCDecrypt), data: cipher, key: fixedKey, iv: fixedIV),
                      let str = String(data: out, encoding: .utf8) else {
                    return ""
                }
                return str
            }
        }

        let decryptCryptoJSFn: @convention(block) (String, String) -> String = { encryptedB64, passphrase in
            guard let raw = Data(base64Encoded: encryptedB64),
                  let passData = passphrase.data(using: .utf8) else {
                return ""
            }
            let saltHeader = Data("Salted__".utf8)
            let salt: Data
            let cipherData: Data
            if raw.count > 16, raw.prefix(8) == saltHeader {
                salt = raw.subdata(in: 8..<16)
                cipherData = raw.subdata(in: 16..<raw.count)
            } else {
                salt = Data()
                cipherData = raw
            }
            let (key, iv) = evpBytesToKey(password: passData, salt: salt, keyLen: 32, ivLen: 16)
            guard let out = aesCBCCrypt(operation: CCOperation(kCCDecrypt), data: cipherData, key: key, iv: iv),
                  let str = String(data: out, encoding: .utf8) else {
                return ""
            }
            return str
        }

        let encryptCryptoJSFn: @convention(block) (String, String) -> String = { plainText, passphrase in
            guard let plainData = plainText.data(using: .utf8),
                  let passData = passphrase.data(using: .utf8) else {
                return ""
            }
            var salt = Data(count: 8)
            _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 8, $0.baseAddress!) }
            let (key, iv) = evpBytesToKey(password: passData, salt: salt, keyLen: 32, ivLen: 16)
            guard let cipher = aesCBCCrypt(operation: CCOperation(kCCEncrypt), data: plainData, key: key, iv: iv) else {
                return ""
            }
            var output = Data("Salted__".utf8)
            output.append(salt)
            output.append(cipher)
            return output.base64EncodedString()
        }

        context.setObject(logFn, forKeyedSubscript: "__yume_log" as NSString)
        context.setObject(btoaFn, forKeyedSubscript: "btoa" as NSString)
        context.setObject(atobFn, forKeyedSubscript: "atob" as NSString)
        context.setObject(parseDatesFn, forKeyedSubscript: "__yume_parseDates" as NSString)
        context.setObject(decryptAESGCMFn, forKeyedSubscript: "__yume_decryptAESGCM" as NSString)
        context.setObject(cryptoHandlerFn, forKeyedSubscript: "__yume_cryptoHandler" as NSString)
        context.setObject(decryptCryptoJSFn, forKeyedSubscript: "__yume_decryptAESCryptoJS" as NSString)
        context.setObject(encryptCryptoJSFn, forKeyedSubscript: "__yume_encryptAESCryptoJS" as NSString)

        context.evaluateScript("""
        var console = {
            log: function(m) { __yume_log(typeof m === 'object' ? JSON.stringify(m) : String(m)); },
            warn: function(m) { __yume_log(typeof m === 'object' ? JSON.stringify(m) : String(m)); },
            error: function(m) { __yume_log(typeof m === 'object' ? JSON.stringify(m) : String(m)); }
        };

        String.prototype.substringAfter = function(pattern) {
            const idx = this.indexOf(pattern);
            if (idx === -1) return this.substring(0);
            return this.substring(idx + pattern.length);
        };
        String.prototype.substringAfterLast = function(pattern) {
            return this.split(pattern).pop();
        };
        String.prototype.substringBefore = function(pattern) {
            const idx = this.indexOf(pattern);
            if (idx === -1) return this.substring(0);
            return this.substring(0, idx);
        };
        String.prototype.substringBeforeLast = function(pattern) {
            const idx = this.lastIndexOf(pattern);
            if (idx === -1) return this.substring(0);
            return this.substring(0, idx);
        };
        String.prototype.substringBetween = function(left, right) {
            const idx = this.indexOf(left, 0);
            if (idx === -1) return "";
            const lIdx = idx + left.length;
            const rIdx = this.indexOf(right, lIdx);
            if (rIdx === -1) return "";
            return this.substring(lIdx, rIdx);
        };

        function parseDates(value, dateFormat, dateFormatLocale) {
            const arr = Array.isArray(value) ? value : [value];
            return __yume_parseDates(arr, String(dateFormat || ''), String(dateFormatLocale || ''));
        }
        function cryptoHandler(text, iv, secretKeyString, encrypt) {
            return __yume_cryptoHandler(String(text || ''), String(iv || ''), String(secretKeyString || ''), Boolean(encrypt));
        }
        function encryptAESCryptoJS(plainText, passphrase) {
            return __yume_encryptAESCryptoJS(String(plainText || ''), String(passphrase || ''));
        }
        function decryptAESCryptoJS(encrypted, passphrase) {
            return __yume_decryptAESCryptoJS(String(encrypted || ''), String(passphrase || ''));
        }
        function decryptAESGCM(encrypted, keyHex, ivHex, tagHex = "") {
            return __yume_decryptAESGCM(String(encrypted || ''), String(keyHex || ''), String(ivHex || ''), String(tagHex || ''));
        }
        function deobfuscateJsPassword(inputString) {
            return String(inputString || '');
        }
        function unpackJs(packedJS) {
            try {
                const match = /eval\\(function\\(p,a,c,k,e,[rd]\\)[\\s\\S]+?return p\\}\\((.*)\\)\\)/.exec(String(packedJS || ''));
                if (!match) return String(packedJS || '');
                return Function('return (function(p,a,c,k,e,d){while(c--)if(k[c])p=p.replace(new RegExp("\\\\b"+c.toString(a)+"\\\\b","g"),k[c]);return p}(' + match[1] + '))')();
            } catch (_) {
                return String(packedJS || '');
            }
        }
        function unpackJsAndCombine(scriptBlock) {
            return unpackJs(scriptBlock);
        }
        async function evaluateJavascriptViaWebview(url, headers, scripts, time = 30) {
            return "";
        }
        async function createHlsProxyUrl(url, headers = {}) {
            return String(url || '');
        }
        """)
    }

    static func parseDateToEpochMillis(_ raw: String, format: String, localeIdentifier: String) -> Double? {
        let lower = raw.lowercased()
        let now = Date()
        if lower == "today" || lower == "oggi" || lower.contains("just now") || lower.contains("adesso") {
            return now.timeIntervalSince1970 * 1000
        }
        if lower == "yesterday" || lower == "ieri" {
            return now.addingTimeInterval(-86400).timeIntervalSince1970 * 1000
        }

        // Relative expressions ("2 days ago", "3 ore fa")
        if let regex = try? NSRegularExpression(pattern: #"(\d+)\s*(second|min|hour|day|week|month|year|secondo|secondi|minuto|minuti|ora|ore|giorno|giorni|settimana|settimane|mese|mesi|anno|anni)"#),
           let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           let nRange = Range(match.range(at: 1), in: lower),
           let uRange = Range(match.range(at: 2), in: lower),
           let amount = Double(lower[nRange]) {
            let unit = String(lower[uRange])
            let multiplier: Double
            if unit.hasPrefix("second") { multiplier = 1 }
            else if unit.hasPrefix("min") { multiplier = 60 }
            else if unit.hasPrefix("hour") || unit.hasPrefix("or") { multiplier = 3600 }
            else if unit.hasPrefix("day") || unit.hasPrefix("giorn") { multiplier = 86400 }
            else if unit.hasPrefix("week") || unit.hasPrefix("settiman") { multiplier = 604800 }
            else if unit.hasPrefix("month") || unit.hasPrefix("mes") { multiplier = 2592000 }
            else { multiplier = 31536000 }
            return now.addingTimeInterval(-amount * multiplier).timeIntervalSince1970 * 1000
        }

        if !format.isEmpty {
            let df = DateFormatter()
            df.dateFormat = format
            if !localeIdentifier.isEmpty {
                df.locale = Locale(identifier: localeIdentifier)
            } else {
                df.locale = Locale(identifier: "en_US_POSIX")
            }
            if let date = df.date(from: raw) {
                return date.timeIntervalSince1970 * 1000
            }
        }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: raw) { return d.timeIntervalSince1970 * 1000 }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: raw) { return d.timeIntervalSince1970 * 1000 }

        return nil
    }

    private static func aesCBCCrypt(operation: CCOperation, data: Data, key: Data, iv: Data) -> Data? {
        let outLength = data.count + kCCBlockSizeAES128
        var outData = Data(count: outLength)
        var numBytesEncrypted: size_t = 0

        let status = outData.withUnsafeMutableBytes { outBytes in
            data.withUnsafeBytes { dataBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            operation,
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            dataBytes.baseAddress,
                            data.count,
                            outBytes.baseAddress,
                            outLength,
                            &numBytesEncrypted
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        outData.removeSubrange(numBytesEncrypted..<outData.count)
        return outData
    }

    private static func evpBytesToKey(password: Data, salt: Data, keyLen: Int, ivLen: Int) -> (Data, Data) {
        var derived = Data()
        var block = Data()
        while derived.count < (keyLen + ivLen) {
            var input = Data()
            input.append(block)
            input.append(password)
            input.append(salt)
            let digest = Insecure.MD5.hash(data: input)
            block = Data(digest)
            derived.append(block)
        }
        return (derived.prefix(keyLen), derived.subdata(in: keyLen..<(keyLen + ivLen)))
    }
}

private extension Data {
    init?(hexString: String) {
        let cleaned = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count % 2 == 0 else { return nil }
        var data = Data(capacity: cleaned.count / 2)
        var idx = cleaned.startIndex
        while idx < cleaned.endIndex {
            let next = cleaned.index(idx, offsetBy: 2)
            guard let byte = UInt8(cleaned[idx..<next], radix: 16) else { return nil }
            data.append(byte)
            idx = next
        }
        self = data
    }
}
