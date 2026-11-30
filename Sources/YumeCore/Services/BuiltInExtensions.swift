import Foundation

/// Curated, maintained JavaScript extensions bundled directly with Yume
/// so broken upstream community scripts (e.g. site domain/HTML changes) work out of the box.
public enum BuiltInExtensions {
    public struct Entry: Sendable {
        public let manifest: RemoteExtensionManifest
        public let script: String
    }

    public static let all: [Entry] = [
        mangaWorldIT,
        makeMangaDex(lang: "it", id: 127887438),
        makeMangaDex(lang: "en", id: 810342358)
    ]

    public static func entry(forUniqueKey key: String) -> Entry? {
        all.first { $0.manifest.uniqueKey == key }
    }

    public static func script(forUniqueKey key: String) -> String? {
        entry(forUniqueKey: key)?.script
    }

    private static let mangaWorldIT = Entry(
        manifest: RemoteExtensionManifest(
            id: 410085129,
            name: "MangaWorld",
            baseUrl: "https://www.mangaworld.me",
            apiUrl: "",
            lang: "it",
            version: "1.0.0",
            iconUrl: "https://www.mangaworld.me/public/assets/images/MangaWorldSquareLogo.png",
            sourceCodeUrl: "builtin://mangaworld_it",
            sourceCodeLanguage: 1,
            isNsfw: false,
            itemType: 0,
            isManga: true,
            dateFormat: "dd MMMM yyyy",
            dateFormatLocale: "it_IT",
            typeSource: "single",
            hasCloudflare: false,
            repoURL: "builtin://yume"
        ),
        script: #"""
        const mangayomiSources = [{
            "name": "MangaWorld",
            "lang": "it",
            "baseUrl": "https://www.mangaworld.me",
            "apiUrl": "",
            "iconUrl": "https://www.mangaworld.me/public/assets/images/MangaWorldSquareLogo.png",
            "typeSource": "single",
            "isManga": true,
            "version": "1.0.0",
            "dateFormat": "dd MMMM yyyy",
            "dateFormatLocale": "it_IT",
            "pkgPath": "builtin://mangaworld_it"
        }];

        class DefaultExtension extends MProvider {
            constructor() {
                super();
                this.client = new Client();
            }

            getHeaders(url) {
                return {
                    "Referer": this.source.baseUrl + "/"
                };
            }

            parseStatus(statusText) {
                const s = String(statusText || "").trim().toLowerCase();
                if (s.includes("corso")) return 0;
                if (s.includes("finito") || s.includes("complet")) return 1;
                if (s.includes("pausa")) return 2;
                if (s.includes("dropp") || s.includes("cancell")) return 3;
                return 5;
            }

            async parseArchive(url, page) {
                const res = await this.client.get(url, this.getHeaders());
                const doc = new Document(res.body);
                const cards = doc.select("article.archive-card");
                const list = [];

                for (const card of cards) {
                    const titleEl = card.selectFirst("h3.card-title a");
                    const coverLink = card.selectFirst("a.card-cover");
                    const imgEl = card.selectFirst("a.card-cover img");
                    const name = (titleEl.text || coverLink.attr("title") || "").trim();
                    const link = coverLink.getHref || titleEl.getHref;
                    const imageUrl = imgEl.getSrc;
                    const author = card.selectFirst("dl.fact-list dd a").text.trim();
                    const status = this.parseStatus(card.selectFirst("a.status").text);
                    if (name && link) {
                        list.push({ name, imageUrl, link, author, status });
                    }
                }

                const nextPage = (parseInt(page, 10) || 1) + 1;
                const hasNextPage = doc.select(`a.pg[href*='page=${nextPage}']`).length > 0;
                return { list, hasNextPage };
            }

            async getPopular(page) {
                const p = parseInt(page, 10) || 1;
                return await this.parseArchive(`${this.source.baseUrl}/archive?sort=most_read&page=${p}`, p);
            }

            async getLatestUpdates(page) {
                const p = parseInt(page, 10) || 1;
                return await this.parseArchive(`${this.source.baseUrl}/archive?sort=newest&page=${p}`, p);
            }

            async search(query, page, filters) {
                const p = parseInt(page, 10) || 1;
                const q = encodeURIComponent(String(query || "").trim());
                return await this.parseArchive(`${this.source.baseUrl}/archive?keyword=${q}&page=${p}`, p);
            }

            async getDetail(url) {
                const target = String(url || "").startsWith("http")
                    ? url
                    : `${this.source.baseUrl}${url}`;
                const res = await this.client.get(target, this.getHeaders());
                const doc = new Document(res.body);

                const name = doc.selectFirst("h1.manga-title").text.trim();
                const imageUrl = doc.selectFirst("meta[property='og:image']").attr("content")
                    || doc.selectFirst(".manga-cover img, .thumb img").getSrc;
                const description = doc.selectFirst("p.manga-plot").text.trim();

                let author = "";
                let artist = "";
                let status = 5;

                for (const row of doc.select("dl.manga-facts > div")) {
                    const dt = row.selectFirst("dt").text.toLowerCase();
                    const dd = row.selectFirst("dd").text.trim();
                    if (dt.includes("autore")) author = dd;
                    else if (dt.includes("artista")) artist = dd;
                    else if (dt.includes("stato")) status = this.parseStatus(dd);
                }

                const genre = doc.select("a[href*='archive?genre=']").map(a => a.text.trim()).filter(Boolean);

                const chapters = [];
                const seen = new Set();
                for (const a of doc.select("li.ch-row a.ch")) {
                    const chUrl = a.getHref;
                    if (!chUrl || seen.has(chUrl)) continue;
                    seen.add(chUrl);
                    const chName = (a.selectFirst("span.ch-name").text || a.text || "").trim();
                    const dateText = a.selectFirst("span.ch-date").text.trim();
                    let dateUpload = "";
                    if (dateText) {
                        const parsed = parseDates([dateText], "dd MMMM yyyy", "it_IT");
                        if (parsed && parsed.length > 0) dateUpload = String(parsed[0]);
                    }
                    chapters.push({
                        name: chName || "Capitolo",
                        url: chUrl,
                        dateUpload
                    });
                }

                return {
                    name,
                    link: target,
                    imageUrl,
                    author,
                    artist,
                    description,
                    genre,
                    status,
                    chapters
                };
            }

            async getPageList(url) {
                const baseTarget = String(url || "").startsWith("http")
                    ? url
                    : `${this.source.baseUrl}${url}`;
                const listUrl = baseTarget.includes("style=list")
                    ? baseTarget
                    : `${baseTarget}${baseTarget.includes("?") ? "&" : "?"}style=list`;

                const res = await this.client.get(listUrl, this.getHeaders());
                const doc = new Document(res.body);
                const pages = [];

                for (const img of doc.select("img.reader-page")) {
                    const src = img.getSrc;
                    if (src) {
                        pages.push({
                            url: src,
                            headers: { "Referer": this.source.baseUrl + "/" }
                        });
                    }
                }
                return pages;
            }
        }
        """#
    )

    private static func makeMangaDex(lang: String, id: Int64) -> Entry {
        let manifest = RemoteExtensionManifest(
            id: id,
            name: "MangaDex",
            baseUrl: "https://mangadex.org",
            apiUrl: "https://api.mangadex.org",
            lang: lang,
            version: "1.0.0",
            iconUrl: "https://raw.githubusercontent.com/m2k3a/mangayomi-extensions/main/javascript/icon/all.mangadex.png",
            sourceCodeUrl: "builtin://mangadex_\(lang)",
            sourceCodeLanguage: 1,
            isNsfw: false,
            itemType: 0,
            isManga: true,
            dateFormat: "",
            dateFormatLocale: "",
            typeSource: "single",
            hasCloudflare: false,
            repoURL: "builtin://yume"
        )

        let script = #"""
        const mangayomiSources = [{
            "name": "MangaDex",
            "lang": "\#(lang)",
            "id": \#(id),
            "baseUrl": "https://mangadex.org",
            "apiUrl": "https://api.mangadex.org",
            "typeSource": "single",
            "itemType": 0,
            "isManga": true,
            "version": "1.0.0",
            "pkgPath": "builtin://mangadex_\#(lang)"
        }];

        class DefaultExtension extends MProvider {
            constructor() {
                super();
                this.client = new Client();
            }
            getHeaders(url) {
                return {
                    "user-agent": this.getPreference("custom_user_agent")
                };
            }
            async getPopular(page) {
                const offset = 20 * (page - 1);
                const url = `${this.source.apiUrl}/manga?limit=20&offset=${offset}&hasAvailableChapters=true&availableTranslatedLanguage[]=${this.source.lang}&includes[]=cover_art&contentRating[]=safe&contentRating[]=suggestive${this.preferenceOriginalLanguages()}&order[followedCount]=desc`;
                const response = await this.client.get(url, this.getHeaders());
                return this.mangaRes(response.body);
            }
            async getLatestUpdates(page) {
                const offset = 20 * (page - 1);
                const url = `${this.source.apiUrl}/chapter?limit=20&offset=${offset}&translatedLanguage[]=${this.source.lang}&includeFutureUpdates=0&order[publishAt]=desc&includeFuturePublishAt=0&includeEmptyPages=0&includeExternalUrl=0`;
                const response = await this.client.get(url, this.getHeaders());
                const mangaIds = Array.from(
                    new Set(
                        (JSON.parse(response.body).data || [])
                            .flatMap(item => item.relationships || [])
                            .filter(rel => rel.type === "manga")
                            .map(rel => rel.id)
                    )
                );
                if (mangaIds.length === 0) {
                    return { list: [], hasNextPage: false };
                }
                const mangaIdss = mangaIds.map(id => `&ids[]=${id}`).join("");
                const newUrl = `${this.source.apiUrl}/manga?includes[]=cover_art&limit=${mangaIds.length}&contentRating[]=safe&contentRating[]=suggestive${this.preferenceOriginalLanguages()}${mangaIdss}`;
                const newResponse = await this.client.get(newUrl, this.getHeaders());
                return this.mangaRes(newResponse.body);
            }
            async search(query, page, filters) {
                const offset = 20 * (page - 1);
                const q = encodeURIComponent(String(query || "").trim());
                let url = `${this.source.apiUrl}/manga?includes[]=cover_art&offset=${offset}&limit=20&title=${q}`;

                (filters || []).forEach(filter => {
                    if (filter.type === "HasAvailableChaptersFilter") {
                        if (filter.state) {
                            url += `${this.ll(url)}hasAvailableChapters=true`;
                            url += `${this.ll(url)}availableTranslatedLanguage[]=${this.source.lang}`;
                        }
                    } else if (filter.type === "OriginalLanguageList" || filter.type === "ContentRatingList" || filter.type === "DemographicList" || filter.type === "StatusList") {
                        (filter.state || []).filter(e => e.state).forEach(val => {
                            url += `${this.ll(url)}${val.value}`;
                        });
                    } else if (filter.type === "SortFilter") {
                        const value = filter.state.ascending ? "asc" : "desc";
                        url += `${this.ll(url)}order[${filter.values[filter.state.index].value}]=${value}`;
                    } else if (filter.type === "TagsFilter") {
                        (filter.state || []).forEach(tag => {
                            url += `${this.ll(url)}${tag.values[tag.state].value}`;
                        });
                    } else if (filter.type === "FormatFilter" || filter.type === "GenreFilter" || filter.type === "ThemeFilter") {
                        (filter.state || []).filter(e => e.state === 1).forEach(val => {
                            url += `${this.ll(url)}includedTags[]=${val.value}`;
                        });
                        (filter.state || []).filter(e => e.state === 2).forEach(val => {
                            url += `${this.ll(url)}excludedTags[]=${val.value}`;
                        });
                    }
                });

                const response = await this.client.get(url, this.getHeaders());
                return this.mangaRes(response.body);
            }
            async getDetail(url) {
                const detailUrl = `${this.source.apiUrl}${url}?includes[]=cover_art&includes[]=author&includes[]=artist`;
                const response = await this.client.get(detailUrl, this.getHeaders());
                const data = JSON.parse(response.body).data;
                const manga = {};
                const coverRel = (data.relationships || []).find(rel => rel.type === "cover_art");
                if (coverRel && coverRel.attributes && coverRel.attributes.fileName) {
                    manga.imageUrl = `https://uploads.mangadex.org/covers/${data.id}/${coverRel.attributes.fileName}`;
                }
                const authors = (data.relationships || [])
                    .filter(rel => rel.type === "author")
                    .map(rel => rel.attributes.name);
                manga.author = authors.join(", ");
                manga.description = (data.attributes.description && (data.attributes.description[this.source.lang] || data.attributes.description.en)) || "";
                manga.genre = (data.attributes.tags || []).map(tag => tag.attributes.name.en);
                if (data.attributes.contentRating && data.attributes.contentRating !== "safe") {
                    manga.genre.push(data.attributes.contentRating);
                }
                if (data.attributes.publicationDemographic && data.attributes.publicationDemographic !== "null") {
                    manga.genre.push(data.attributes.publicationDemographic);
                }
                manga.status = ({ "ongoing": 0, "completed": 1, "hiatus": 2, "cancelled": 3 }[data.attributes.status]) ?? 5;
                const mangaId = url.split("/").pop();
                manga.chapters = await this.fetchPaginatedChapters(mangaId, this.source.lang);
                return manga;
            }
            async fetchPaginatedChapters(mangaId, lang) {
                const chapters = [];
                let offset = 0;
                let hasMoreResults = true;

                while (hasMoreResults) {
                    const url = `${this.source.apiUrl}/manga/${mangaId}/feed?limit=500&offset=${offset}&includes[]=user&includes[]=scanlation_group&order[volume]=desc&order[chapter]=desc&translatedLanguage[]=${lang}&includeFuturePublishAt=0&includeEmptyPages=0&includeExternalUrl=0&contentRating[]=safe&contentRating[]=suggestive`;
                    const res = await this.client.get(url, this.getHeaders());
                    const paginatedData = JSON.parse(res.body);
                    const limit = paginatedData?.limit ?? 0;
                    const total = paginatedData?.total ?? 0;
                    chapters.push(...this.extractChapters(paginatedData));
                    offset += limit;
                    hasMoreResults = limit > 0 && offset < total;
                }
                return chapters;
            }
            extractChapters(paginatedData) {
                const chaptersList = [];
                const dataList = paginatedData.data ?? [];
                for (const res of dataList) {
                    let scan = "";
                    const groups = (res?.relationships ?? []).filter(
                        rel => rel.id !== "00e03853-1b96-4f41-9542-c71b8692033b"
                    );
                    for (const group of groups) {
                        const groupData = group?.attributes ?? {};
                        if (groupData?.name) scan += groupData.name;
                        if (scan === "" && groupData?.username) scan += `Uploaded by ${groupData.username}`;
                    }
                    if (scan === "") scan = "No Group";
                    const attributes = res?.attributes ?? {};
                    const volume = attributes?.volume;
                    const chapter = attributes?.chapter;
                    let title = attributes?.title ?? "";
                    if (volume === null && chapter === null && title === "") title = "Oneshot";
                    const chapName = `${volume ? `Vol.${volume} ` : ""}${chapter ? `Ch.${chapter} ` : ""}${title}`.trim();
                    chaptersList.push({
                        name: chapName,
                        url: res?.id ?? "",
                        scanlator: scan,
                        dateUpload: new Date(attributes?.publishAt).valueOf().toString()
                    });
                }
                return chaptersList;
            }
            async getPageList(url) {
                const pageUrl = `${this.source.apiUrl}/at-home/server/${url}`;
                const response = await this.client.get(pageUrl, this.getHeaders());
                const bodyJson = JSON.parse(response.body);
                const host = bodyJson.baseUrl;
                const chapter = bodyJson.chapter;
                if (!host || !chapter) return [];
                const hash = chapter.hash;
                const useFull = Array.isArray(chapter.data) && chapter.data.length > 0;
                const files = useFull ? chapter.data : (chapter.dataSaver || []);
                const folder = useFull ? "data" : "data-saver";
                return files.map(file => `${host}/${folder}/${hash}/${file}`);
            }
            getFilterList() {
                return [
                    {
                        type_name: "CheckBox",
                        type: "HasAvailableChaptersFilter",
                        name: "Has available chapters",
                        state: true,
                        value: ""
                    }
                ];
            }
            mangaRes(res) {
                const parsed = JSON.parse(res);
                const data = parsed.data || [];
                const total = parsed.total ?? 0;
                const offset = parsed.offset ?? 0;
                const limit = parsed.limit ?? data.length;
                return {
                    list: data.map(e => ({
                        name: this.findTitle(e, this.source.lang),
                        imageUrl: this.getCover(e),
                        link: `/manga/${e.id}`
                    })),
                    hasNextPage: offset + limit < total
                };
            }
            findTitle(data, lang) {
                const titles = data.attributes.title || {};
                const altTitles = data.attributes.altTitles || [];
                if (titles[lang]) return titles[lang];
                if (titles.en) return titles.en;
                const altInLang = altTitles.find(t => t[lang]);
                if (altInLang) return altInLang[lang];
                const altInEn = altTitles.find(t => t.en);
                if (altInEn) return altInEn.en;
                const firstKey = Object.keys(titles)[0];
                return firstKey ? titles[firstKey] : "";
            }
            getCover(data) {
                const coverArt = (data.relationships || []).find(r => r.type === "cover_art");
                return coverArt && coverArt.attributes?.fileName
                    ? `https://uploads.mangadex.org/covers/${data.id}/${coverArt.attributes.fileName}`
                    : "";
            }
            preferenceOriginalLanguages() {
                const originalLanguages = this.getPreference("original_languages", []);
                return Array.isArray(originalLanguages) && originalLanguages.length ? `&${originalLanguages.join("&")}` : "";
            }
            getPreference(key, defaultValue) {
                const preferences = new SharedPreferences();
                return preferences.get(key, defaultValue);
            }
            ll(url) {
                return url.includes("?") ? "&" : "?";
            }
            getSourcePreferences() {
                return [
                    {
                        "key": "cover_quality",
                        "listPreference": {
                            "title": "Cover quality",
                            "summary": "Select the quality of the covers to load",
                            "valueIndex": 0,
                            "entries": ["Original", "Medium", "Low"],
                            "entryValues": ["", ".512.jpg", ".256.jpg"]
                        }
                    },
                    {
                        "key": "original_languages",
                        "multiSelectListPreference": {
                            "title": "Filter original languages",
                            "summary": "",
                            "entries": ["Japanese", "Chinese", "Korean"],
                            "entryValues": [
                                "originalLanguage[]=ja",
                                "originalLanguage[]=zh&originalLanguage[]=zh-hk",
                                "originalLanguage[]=ko"
                            ],
                            "values": []
                        }
                    },
                    {
                        "key": "custom_user_agent",
                        "editTextPreference": {
                            "title": "Set custom User-Agent",
                            "summary": "",
                            "value": "Dalvik/2.1.0 (Linux; U; Android 14; 22081212UG Build/UKQ1.230917.001)",
                            "dialogTitle": "Set custom User-Agent",
                            "dialogMessage": ""
                        }
                    }
                ];
            }
        }
        """#

        return Entry(manifest: manifest, script: script)
    }
}
