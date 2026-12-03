import Foundation
import Testing
@testable import YumeCore

struct MangaMatchingTests {
    static func manga(_ name: String, source: String, lang: String = "IT", author: String? = nil) -> MangaSummary {
        MangaSummary(
            sourceKey: source,
            sourceName: source,
            sourceLang: lang,
            name: name,
            link: "https://\(source).example/\(name)",
            author: author
        )
    }

    @Test func groupsTheSameSeriesAcrossSourcesAndLanguages() {
        let groups = MangaMatching.group([
            Self.manga("One Piece", source: "mangadex_en", lang: "EN"),
            Self.manga("Berserk", source: "mangaworld_it"),
            Self.manga("ONE PIECE!", source: "mangaworld_it"),
            Self.manga("Oné Piece", source: "weebcentral_en", lang: "EN")
        ], preferredLanguage: "it")

        #expect(groups.map(\.members.count) == [3, 1])
        #expect(groups[0].members.map(\.sourceKey) == ["mangaworld_it", "mangadex_en", "weebcentral_en"])
        #expect(groups[0].languages == ["IT", "EN"])
    }

    @Test(arguments: [
        ("One Piece", nil, "One Piece Party", nil),
        ("Monster", "Naoki Urasawa", "Monster", "Someone Else")
    ] as [(String, String?, String, String?)])
    func keepsDifferentWorksApart(_ lhsTitle: String, _ lhsAuthor: String?, _ rhsTitle: String, _ rhsAuthor: String?) {
        let groups = MangaMatching.group([
            Self.manga(lhsTitle, source: "a", author: lhsAuthor),
            Self.manga(rhsTitle, source: "b", author: rhsAuthor)
        ], preferredLanguage: nil)
        #expect(groups.count == 2)
    }

    @Test func neverMergesTwoEntriesOfOneSource() {
        let groups = MangaMatching.group([
            Self.manga("One Piece", source: "a"),
            Self.manga("One Piece", source: "a")
        ], preferredLanguage: nil)
        #expect(groups.count == 2)
    }

    @Test(arguments: [
        ("Yamada Kanehito", "Kanehito Yamada, Abe Tsukasa"),
        (nil, "Kanehito Yamada")
    ] as [(String?, String?)])
    func matchesAuthorsSharingAName(_ lhs: String?, _ rhs: String?) {
        #expect(MangaMatching.isSameSeries(
            Self.manga("Frieren", source: "a", author: lhs),
            Self.manga("Frieren", source: "b", author: rhs)
        ))
    }
}
