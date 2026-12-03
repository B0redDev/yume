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

    @Test func interleavesSourcesByRankInSourceOrder() {
        let a = ["A1", "A2", "A3"].map { Self.manga($0, source: "a") }
        let b = [Self.manga("B1", source: "b")]
        let c = ["C1", "C2"].map { Self.manga($0, source: "c") }

        #expect(MangaMatching.interleavedByRank([a, b, c]).map(\.name) == ["A1", "B1", "C1", "A2", "C2", "A3"])
    }

    @Test func keepsAGroupIdWhenALaterPageAddsAPreferredMember() {
        let english = Self.manga("One Piece", source: "mangadex_en", lang: "EN")
        let italian = Self.manga("One Piece", source: "mangaworld_it", lang: "IT")

        let firstPage = MangaMatching.group([english], preferredLanguage: "it")
        let withSecondPage = MangaMatching.group([english, italian], preferredLanguage: "it")

        #expect(withSecondPage[0].primary.id == italian.id)
        #expect(withSecondPage[0].id == firstPage[0].id)
    }
}
