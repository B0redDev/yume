import Foundation

/// The same series offered by several sources; `members[0]` is the one shown first.
public struct MangaGroup: Identifiable, Hashable, Sendable {
    public let members: [MangaSummary]
    /// The member that appeared first in the catalog, so the id survives a later page adding a
    /// member that `members` puts in front.
    public let id: String

    public init(members: [MangaSummary], id: String? = nil) {
        precondition(!members.isEmpty, "a group holds at least one manga")
        self.members = members
        self.id = id ?? members[0].id
    }

    public var primary: MangaSummary { members[0] }
    public var isMerged: Bool { members.count > 1 }

    public func contains(mangaId: String) -> Bool {
        members.contains { $0.id == mangaId }
    }

    /// Distinct source languages in member order, e.g. ["IT", "EN"].
    public var languages: [String] {
        var seen = Set<String>()
        return members.map { $0.sourceLang.uppercased() }.filter { seen.insert($0).inserted }
    }
}

public enum MangaMatching {
    /// Exact match on the folded title; authors, when both sides have one, must share a name.
    /// Deliberately not fuzzy: "One Piece" and "One Piece Party" are different series.
    public static func isSameSeries(_ lhs: MangaSummary, _ rhs: MangaSummary) -> Bool {
        titleKey(lhs.name) == titleKey(rhs.name) && authorsCompatible(lhs.author, rhs.author)
    }

    public static func titleKey(_ title: String) -> String {
        words(title).joined(separator: " ")
    }

    /// Groups in order of first appearance. Two entries of one source never merge: a source
    /// listing the same title twice means two different works or editions.
    public static func group(_ items: [MangaSummary], preferredLanguage: String?) -> [MangaGroup] {
        var buckets: [[MangaSummary]] = []
        var bucketsByTitle: [String: [Int]] = [:]

        for item in items {
            let key = titleKey(item.name)
            let match = bucketsByTitle[key]?.first { index in
                let bucket = buckets[index]
                return !bucket.contains { $0.sourceKey == item.sourceKey }
                    && bucket.allSatisfy { authorsCompatible($0.author, item.author) }
            }
            if let match {
                buckets[match].append(item)
            } else {
                bucketsByTitle[key, default: []].append(buckets.count)
                buckets.append([item])
            }
        }

        return buckets.map { MangaGroup(members: ordered($0, preferredLanguage: preferredLanguage), id: $0[0].id) }
    }

    /// Every source's first title, then every second, and so on, in the given source order:
    /// a mixed ranking that does not depend on which source answered first.
    public static func interleavedByRank(_ lists: [[MangaSummary]]) -> [MangaSummary] {
        let longest = lists.map(\.count).max() ?? 0
        var result: [MangaSummary] = []
        result.reserveCapacity(lists.reduce(0) { $0 + $1.count })
        for rank in 0..<longest {
            for list in lists where rank < list.count {
                result.append(list[rank])
            }
        }
        return result
    }

    /// Stable: members in the preferred language come first, otherwise the catalog order holds.
    public static func ordered(_ members: [MangaSummary], preferredLanguage: String?) -> [MangaSummary] {
        guard let preferredLanguage else { return members }
        let preferred = preferredLanguage.lowercased()
        return members.filter { $0.sourceLang.lowercased() == preferred }
            + members.filter { $0.sourceLang.lowercased() != preferred }
    }

    private static func authorsCompatible(_ lhs: String?, _ rhs: String?) -> Bool {
        let left = Set(words(lhs ?? ""))
        let right = Set(words(rhs ?? ""))
        return left.isEmpty || right.isEmpty || !left.isDisjoint(with: right)
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}
