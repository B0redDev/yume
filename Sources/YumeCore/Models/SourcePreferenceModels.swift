import Foundation

public enum SourcePreferenceValue: Equatable, Sendable {
    case string(String)
    case strings([String])
    case bool(Bool)

    /// The native value handed to JavaScriptCore (and persisted in `UserDefaults`).
    var scriptValue: Any {
        switch self {
        case .string(let value): return value
        case .strings(let values): return values
        case .bool(let value): return value
        }
    }
}

/// One preference declared by an adapter's `getSourcePreferences()` (Mangayomi format).
public struct SourcePreferenceDescriptor: Identifiable, Equatable, Sendable {
    public enum ToggleStyle: Equatable, Sendable { case `switch`, checkbox }

    public enum Kind: Equatable, Sendable {
        case list(entries: [String], values: [String], defaultIndex: Int)
        case multiSelect(entries: [String], values: [String], defaults: [String])
        case text(defaultValue: String)
        case toggle(defaultValue: Bool, style: ToggleStyle)
    }

    public var id: String { key }
    public let key: String
    public let title: String
    public let summary: String
    public let kind: Kind

    public init(key: String, title: String, summary: String = "", kind: Kind) {
        self.key = key
        self.title = title
        self.summary = summary
        self.kind = kind
    }

    public var defaultValue: SourcePreferenceValue {
        switch kind {
        case .list(_, let values, let index): return .string(values[index])
        case .multiSelect(_, _, let defaults): return .strings(defaults)
        case .text(let value): return .string(value)
        case .toggle(let value, _): return .bool(value)
        }
    }
}

public enum SourcePreferenceIssue: Equatable, Sendable {
    case notAnArray
    case missingKey(index: Int)
    case duplicateKey(String)
    case unknownKind(String)
    case ambiguousKind(String)
    case invalidEntries(String)
}

public struct SourcePreferenceList: Equatable, Sendable {
    public let descriptors: [SourcePreferenceDescriptor]
    public let issues: [SourcePreferenceIssue]

    public static let empty = SourcePreferenceList(descriptors: [], issues: [])

    private static let kindNames = [
        "listPreference", "multiSelectListPreference", "editTextPreference",
        "switchPreferenceCompat", "checkBoxPreference",
    ]

    /// Parses the JSON-decoded result of `getSourcePreferences()`. Invalid descriptors are dropped and reported; the valid ones survive.
    public static func parse(_ raw: Any?) -> SourcePreferenceList {
        guard let items = raw as? [Any] else {
            return SourcePreferenceList(descriptors: [], issues: [.notAnArray])
        }
        var descriptors: [SourcePreferenceDescriptor] = []
        var issues: [SourcePreferenceIssue] = []
        var seen = Set<String>()

        for (index, element) in items.enumerated() {
            guard let item = element as? [String: Any],
                  let key = item["key"] as? String, !key.isEmpty else {
                issues.append(.missingKey(index: index))
                continue
            }
            guard seen.insert(key).inserted else {
                issues.append(.duplicateKey(key))
                continue
            }
            let present = kindNames.filter { item[$0] is [String: Any] }
            guard let name = present.first else {
                issues.append(.unknownKind(key))
                continue
            }
            guard present.count == 1, let body = item[name] as? [String: Any] else {
                issues.append(.ambiguousKind(key))
                continue
            }
            guard let kind = parseKind(name, body) else {
                issues.append(.invalidEntries(key))
                continue
            }
            let title = (body["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? key
            descriptors.append(SourcePreferenceDescriptor(
                key: key, title: title, summary: body["summary"] as? String ?? "", kind: kind
            ))
        }
        return SourcePreferenceList(descriptors: descriptors, issues: issues)
    }

    /// `nil` means the entries of a list/multi-select are unusable.
    private static func parseKind(_ name: String, _ body: [String: Any]) -> SourcePreferenceDescriptor.Kind? {
        switch name {
        case "listPreference", "multiSelectListPreference":
            guard let entries = body["entries"] as? [String],
                  let values = body["entryValues"] as? [String],
                  !values.isEmpty, entries.count == values.count,
                  Set(values).count == values.count else { return nil }
            if name == "listPreference" {
                let index = body["valueIndex"] as? Int ?? 0
                return .list(entries: entries, values: values, defaultIndex: values.indices.contains(index) ? index : 0)
            }
            let chosen = Set((body["values"] as? [Any] ?? []).compactMap { $0 as? String })
            return .multiSelect(entries: entries, values: values, defaults: values.filter(chosen.contains))
        case "editTextPreference":
            return .text(defaultValue: body["value"] as? String ?? "")
        default:
            return .toggle(
                defaultValue: strictBool(body["value"]) ?? false,
                style: name == "switchPreferenceCompat" ? .switch : .checkbox
            )
        }
    }

    /// JSON numbers 0/1 also bridge to `Bool`; only a real JSON boolean counts here.
    private static func strictBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}

/// Typed, per-source preference storage. Keys are `yume.ext.<uniqueKey>.<key>`; `uniqueKey` never contains a dot, so prefixes cannot collide.
public final class SourcePreferenceStore: @unchecked Sendable {
    private let userDefaults: UserDefaults

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    static func storageKey(source: String, key: String) -> String {
        "yume.ext.\(source).\(key)"
    }

    /// The stored value when it is still valid for the descriptor, otherwise the default.
    public func value(for descriptor: SourcePreferenceDescriptor, source: String) -> SourcePreferenceValue {
        let stored = userDefaults.object(forKey: Self.storageKey(source: source, key: descriptor.key))
        switch descriptor.kind {
        case .list(_, let values, _):
            if let string = stored as? String, values.contains(string) { return .string(string) }
        case .multiSelect(_, let values, _):
            if let array = stored as? [Any] {
                let chosen = Set(array.compactMap { $0 as? String })
                return .strings(values.filter(chosen.contains))
            }
        case .text:
            if let string = stored as? String { return .string(string) }
        case .toggle:
            if let number = stored as? NSNumber, number.doubleValue == 0 || number.doubleValue == 1 {
                return .bool(number.boolValue)
            }
        }
        return descriptor.defaultValue
    }

    /// Validates and normalizes `value` against the descriptor; returns `false` (and writes nothing) when it does not fit.
    @discardableResult
    public func set(_ value: SourcePreferenceValue, for descriptor: SourcePreferenceDescriptor, source: String) -> Bool {
        let normalized: SourcePreferenceValue
        switch (descriptor.kind, value) {
        case (.list(_, let values, _), .string(let string)) where values.contains(string):
            normalized = value
        case (.multiSelect(_, let values, _), .strings(let strings)):
            let chosen = Set(strings)
            normalized = .strings(values.filter(chosen.contains))
        case (.text, .string), (.toggle, .bool):
            normalized = value
        default:
            return false
        }
        userDefaults.set(normalized.scriptValue, forKey: Self.storageKey(source: source, key: descriptor.key))
        return true
    }

    /// Removes only the declared keys, never values an adapter stored privately with `setString`.
    public func reset(_ descriptors: [SourcePreferenceDescriptor], source: String) {
        for descriptor in descriptors {
            userDefaults.removeObject(forKey: Self.storageKey(source: source, key: descriptor.key))
        }
    }

    // MARK: - JavaScript bridge

    func scriptValue(source: String, key: String, descriptor: SourcePreferenceDescriptor?) -> Any? {
        guard let descriptor else { return userDefaults.object(forKey: Self.storageKey(source: source, key: key)) }
        return value(for: descriptor, source: source).scriptValue
    }

    func scriptString(source: String, key: String, descriptor: SourcePreferenceDescriptor?) -> String? {
        guard let descriptor else { return userDefaults.string(forKey: Self.storageKey(source: source, key: key)) }
        if case .string(let string) = value(for: descriptor, source: source) { return string }
        return nil
    }

    func setScriptString(_ value: String, source: String, key: String) {
        userDefaults.set(value, forKey: Self.storageKey(source: source, key: key))
    }
}
