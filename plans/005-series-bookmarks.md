# Plan 005: Navigare i segnalibri esistenti di una serie dall'ispettore

> **Istruzioni per l'esecutore**: segui il piano passo per passo. Esegui ogni
> comando di verifica e conferma il risultato atteso prima di passare al
> passo successivo. Se si verifica una condizione della sezione "Condizioni di
> STOP", fermati e riferisci: non improvvisare. A lavoro finito aggiorna la riga
> di questo piano in `plans/README.md` (se il file esiste), salvo che un
> revisore ti abbia detto di mantenere lui l'indice.
>
> **Drift check (da eseguire per primo)**:
> `git diff --stat ec176c8..HEAD -- Sources/YumeCore/Models/ReaderModels.swift Sources/YumeCore/Store/YumeStore.swift Sources/YumeApp/Views/Reader/ReaderViewModel.swift Sources/YumeApp/Views/MangaInspectorView.swift Sources/YumeCore/Resources/it.lproj/Localizable.strings Tests/YumeCoreTests`
> Se uno di questi file è cambiato dopo la stesura, confronta gli estratti di
> "Stato attuale" con il codice vivo; in caso di differenza è una condizione di STOP.

## Stato

- **Stato**: TODO
- **Priorità**: P2
- **Sforzo**: M
- **Rischio**: MED (tocca il percorso di apertura del capitolo nel reader, ma dietro un parametro opzionale che di default non cambia nulla)
- **Dipende da**: nessuno
- **Categoria**: direction
- **Stesura**: commit `ec176c8`, 2026-12-04

## Perché conta

I segnalibri (tasto `B` nel reader) oggi si vedono solo come puntini nello
scrubber del capitolo aperto: per ritrovare una pagina segnata bisogna ricordare
in quale capitolo sta, aprirlo e scorrere. Non esiste una vista "tutti i segnalibri
di questa serie". Questo piano aggiunge nell'ispettore (`MangaInspectorView`)
un elenco dei segnalibri **già esistenti** della serie mostrata e un tocco per
aprire il reader esattamente su quella pagina, senza creare un secondo
archivio, senza cambiare il formato di `reading_progress.json` e senza che
aprire un segnalibro sposti "Continua a leggere" o marchi un capitolo come letto.

Il piano è un design bounded: le decisioni D1–D10 qui sotto sono già prese; i
passi le implementano; i test e la QA le verificano.

## Stato attuale

Fatti verificati leggendo i file al commit `ec176c8` (albero pulito).

### I segnalibri vivono dentro il progresso di lettura

`Sources/YumeCore/Models/ReaderModels.swift`:

```swift
222  public struct ChapterReadingProgress: Codable, Hashable, Sendable {
223      public let chapterId: String
224      public let seriesKey: String          // `let`: fissato alla creazione del record
225      public let chapterName: String
226      public var lastPageIndex: Int
227      public var totalPages: Int
228      public var isCompleted: Bool
229      public var bookmarkedPages: [Int]     // 0-based, ordinati
230      public var updatedAt: Date
```

- `ReadingProgressStore.progressByChapterId: [String: ChapterReadingProgress]`
  (riga 256, `public private(set)`, `@Observable`) è l'unica fonte. `toggleBookmark`
  (riga 320) crea il record se manca, usando il `seriesKey` ricevuto in quel momento.
- `saveProgress` (295) conserva `existing?.bookmarkedPages`; `setCompleted(false)`
  (357) elimina il record **solo** se non ha segnalibri; `copyProgress` (385) non
  copia mai i segnalibri ("page numbers differ between scans"). I segnalibri
  restano quindi legati alla fonte in cui sono nati.
- `latestProgress(forSeriesKey:)` (407) = record con `updatedAt` massimo.
  `YumeStore.recommendedChapterToRead` (YumeStore.swift:1062) e
  `LibraryModels.resumeEntries` lo usano come "Continua a leggere": **scrivere
  progresso significa spostare quel punto**.

### Gli ID: il capitolo è stabile, la serie no

| Dove nasce | `chapterId` (= `ReaderChapterEntry.id`, ReaderModels.swift:117) | `seriesKey` |
|---|---|---|
| Sessione remota, `YumeStore.openChapterInReader` (YumeStore.swift:880-909) | `"\(sourceKey)::\(chapterUrl)"` | `manga.id` = `"\(sourceKey)::\(link)"` (MangaModels.swift:23) |
| Sessione locale, `YumeStore.openLocalRecordInReader` (YumeStore.swift:972-1000) | identico: `LocalDownloadRecord.id` = `"\(manga.sourceKey)::\(ch.url)"` (DownloadManager.swift:181, 420) | `"\(record.sourceKey)::\(record.mangaTitle)"` (YumeStore.swift:995); `mangaTitle` = `manga.name` (DownloadManager.swift:198) |

Conseguenza: lo stesso capitolo ha lo stesso `chapterId` letto da remoto o da
download, ma un segnalibro creato in una sessione locale ha un `seriesKey`
diverso da uno creato in una remota. Filtrare solo per `seriesKey == manga.id`
perderebbe i segnalibri nati da una sessione locale. Il record è unico per
`chapterId`, quindi unendo i due criteri non si duplica nulla.

### Apertura del reader

`Sources/YumeApp/Views/Reader/ReaderViewModel.swift`:

```swift
214  func start() {
215      guard !didStart else { return }
216      didStart = true
217      openChapter(at: session.activeChapterIndex, startAtEnd: false)
218  }
...
239      session.activeChapterIndex = index
240      store.activeReaderSession = session
...
262                  let loaded = try await store.loadReaderPages(for: entry)
...
268                  let initialPage: Int
269                  if startAtEnd {
270                      initialPage = max(0, loaded.count - 1)
271                  } else if let saved = store.readingProgress.progress(for: entry.id),
272                            !saved.isCompleted,
273                            saved.lastPageIndex < loaded.count {
274                      initialPage = max(0, saved.lastPageIndex)
275                  } else {
276                      initialPage = 0
277                  }
278
279                  self.currentPageIndex = initialPage
280                  if self.layoutMode == .webtoon {
281                      self.webtoonScrollTarget = initialPage
282                  }
283
284                  self.ensurePagesLoadedAround(initialPage)
285                  self.persistProgress()
286                  self.resetAutoHideTimer()
```

- Un capitolo completato riparte da 0; uno parziale dalla pagina salvata. Non
  esiste alcun modo di chiedere "apri a pagina N".
- Riga 285: ogni apertura **scrive** il progresso. `saveProgress`
  (ReaderModels.swift:304) imposta `isCompleted = true` se la pagina è l'ultima
  (`reachedEnd`), ed è "sticky".
- `ReaderViewModel` è creato una sola volta dal `@State` di `MangaReaderView`
  (MangaReaderView.swift:12-15); `MainSplitView` lo ricrea solo se cambia
  `session.id` (`.id(session.id)`, MainSplitView.swift:63-66; commento in
  `ReaderHost`, riga 159). La sessione è l'unico veicolo verso il VM.
- `ReaderSession` (ReaderModels.swift:192-220) è `Equatable, Sendable`, con
  `activeChapterIndex` unico "dove parto". Costruita in due soli punti:
  YumeStore.swift:902 e :993. Nessun test la costruisce.
- Non esiste un target di test per `YumeApp` (`Package.swift`: solo
  `YumeCoreTests`). Tutta la logica da testare deve stare in `YumeCore`.

### Ispettore

`Sources/YumeApp/Views/MangaInspectorView.swift`:

- Corpo (righe 24-37): `inspectorHeader` → `Divider` → (se ci sono capitoli)
  `chapterControls` + `Divider` → `chaptersList(for:)`. Larghezza colonna 320–460
  (MainSplitView.swift:30).
- `activeDetail?.chapters` (righe 15-17) è la lista capitoli della fonte
  visualizzata, nell'ordine della fonte (più recente per primo: `displayedChapters`,
  riga 414, rovescia quando `newestFirst == false`).
- Apertura: `store.openChapterInReader(chapter, manga:, allChapters:)` alle righe
  220, 507, 526. Il formato `"\(manga.sourceKey)::\(chapter.url)"` è duplicato in
  `chapterId(_:manga:)` (riga 720).
- Reset dello stato al cambio serie: `.onChange(of: store.selectedManga)`
  (righe 52-63).
- Se l'ispettore non ha ancora il dettaglio (`activeDetail == nil`: skeleton o
  errore) la lista capitoli non c'è.

### Convenzioni da rispettare

- Stringhe UI: `L10n.text("…")` con interpolazioni; l'inglese è la chiave (nessun
  `en.lproj/Localizable.strings`, solo `.stringsdict`); l'italiano va in
  `Sources/YumeCore/Resources/it.lproj/Localizable.strings` (formato
  `"Page %lld of %lld" = "Pagina %lld di %lld";`, righe 151-155).
  Chiavi già presenti e riusabili: `"Chapters"`, `"Available offline"`,
  `"Page %lld of %lld"`, `"Page %lld"`.
- Codable: nessun campo persistito nuovo (AGENTS.md "Codable evolution"); qui
  non se ne aggiunge nessuno.
- Test: `Tests/YumeCoreTests/LibrarySourceTests.swift` (Swift Testing, struct
  `@MainActor`, `makeStore`, riga 89) e `ReaderCoreTests.swift:175`
  (`testReadingProgressStorePersistenceAndBookmarks`: cartella temporanea +
  `UserDefaults(suiteName:)` isolato, rimosso a fine test). Fixture per i download:
  `PerformanceCachingTests.swift:200-237` (scrive `downloads.json` con
  `JSONEncoder().encode([LocalDownloadRecord])`; `DownloadManager.loadLocalRecords`
  scarta i record il cui file non esiste).
- Stile Swift: 4 spazi, `@MainActor @Observable`, nessun formatter/linter.

## Decisioni (già prese)

| # | Decisione | Motivo |
|---|---|---|
| D1 | "Serie" = il manga mostrato dall'ispettore, cioè **una fonte**. Con `selectedGroup` si vedono i segnalibri del membro selezionato; cambiando fonte nel `sourcePicker` cambia l'elenco. Nessuna unione tra fonti. | Le pagine differiscono tra scan (`copyProgress` lo dichiara); mostrarle insieme porterebbe a pagine sbagliate. |
| D2 | Appartenenza: `chapterId ∈ capitoli elencati` **oppure** `seriesKey ∈ { manga.id, "\(manga.sourceKey)::\(manga.name)" }`. ID riga: `"\(chapterId)#\(pageIndex)"`. | Il `chapterId` è stabile tra remoto e locale; il `seriesKey` no (due formati). Il secondo criterio tiene i capitoli spariti dalla fonte. `pageIndex` è un `Int`, quindi l'ID è univoco anche se l'URL contiene `#`. |
| D3 | Nessun secondo archivio, nessuna scrittura: proiezione di sola lettura su `progressByChapterId`. `ChapterReadingProgress` e `reading_progress.json` restano identici. Creare/rimuovere segnalibri resta solo nel reader (`B`). | Vincolo del maintainer; zero migrazioni, app vecchia e nuova interoperano. |
| D4 | Capitolo non più elencato (o fonte che non lo ha più): la riga **resta visibile** con il nome salvato nel record e l'etichetta `Chapter no longer listed`. Si può aprire solo se esiste un `LocalDownloadRecord` con `id == chapterId` (etichetta `Available offline`); altrimenti è inerte (disabilitata). Nessuna cancellazione automatica. Finché la lista capitoli è sconosciuta (`activeDetail == nil`) la sezione non si mostra, per non etichettare tutto come "non elencato". | "Stale e missing restano visibili" senza inventare azioni di rimozione. |
| D5 | Target one-shot: `ReaderPageTarget { chapterId, pageIndex }`, portato da `ReaderSession.initialTarget`, copiato dal VM in `pendingTarget` e azzerato nella sessione. Si consuma **solo** quando viene applicato dopo un caricamento riuscito. Un `openChapter` verso un altro capitolo lo scarta; un caricamento fallito + `reloadCurrentChapter()` lo mantiene. Mai persistito. | È legato all'identità del capitolo, non a un indice; non può "tornare" dopo un cambio capitolo. |
| D6 | Precedenza all'apertura: target del capitolo > `startAtEnd` > ripresa (`saved` non completato) > pagina 0. Il target vince anche su un capitolo completato. | Un segnalibro in un capitolo già letto deve portare alla pagina, non a 0. |
| D7 | Pagina oltre il caricato (capitolo ricaricato con meno pagine): clamp all'ultima pagina + toast `That page is no longer in this chapter.` Non è un errore. | Meglio atterrare vicino che fallire. |
| D8 | Con target applicato **non** si chiama `persistProgress()` al termine del caricamento. Il primo spostamento reale dell'utente persiste come oggi. | Salvare qui sposterebbe `latestProgress` (→ "Continua a leggere" e Libreria) su un capitolo vecchio e, se il segnalibro è sull'ultima pagina, marcherebbe il capitolo letto (`reachedEnd`). Limite noto: in layout webtoon il callback di scroll (`goToPage(fromWebtoonScroll:)`) può persistere subito dopo lo scroll programmatico; accettato, è il comportamento già esistente per ogni navigazione. |
| D9 | UI: `Picker` segmentato `Chapters` / `Bookmarks (n)` sopra i controlli, **visibile solo se n ≥ 1**; click singolo apre; ordine righe = ordine della lista capitoli rispettando `newestFirst`, poi i non elencati; il filtro `chapterQuery` non si applica in questa vista (il campo non è mostrato). Reset a `Chapters` al cambio serie. | Colonna stretta: niente sezioni che rubano altezza; per chi non ha segnalibri l'ispettore non cambia. |
| D10 | `openChapterInReader(…, startPage: Int? = nil)` e `openLocalRecordInReader(_:startPage: Int? = nil)`: default `nil` = comportamento attuale; "Continua a leggere", Libreria e Download non cambiano. L'`ReaderPageTarget` usa l'`id` dell'entry effettivamente attiva (non ricomposto a mano). | Un solo punto di verità per il formato ID; nessun chiamante esistente da migrare. |

## Comandi utili

| Scopo | Comando | Esito atteso |
|---|---|---|
| Compilazione rapida | `swift build --product Yume` | exit 0 |
| Test nuovi | `swift test --filter SeriesBookmarkTests` | exit 0, tutti i test `passed`, nessun `failed` |
| Test esistenti toccati | `swift test --filter ReaderCoreTests` | exit 0 |
| Test esistenti toccati | `swift test --filter LibrarySourceTests` | exit 0 |
| Chiavi italiane | `grep -c 'Bookmarks (%lld)\|Chapter no longer listed\|Open %@ at page %lld\|That page is no longer in this chapter\|Chapters or bookmarks' Sources/YumeCore/Resources/it.lproj/Localizable.strings` | `5` |

Non esiste lint né formatter. Non lanciare la suite completa né
`LiveExtensionSmokeTests`: bastano i filtri sopra.

## Ambito

**In ambito** (gli unici file da modificare/creare):

- `Sources/YumeCore/Models/ReaderModels.swift`
- `Sources/YumeCore/Store/YumeStore.swift` (solo `openChapterInReader` e `openLocalRecordInReader`)
- `Sources/YumeApp/Views/Reader/ReaderViewModel.swift` (solo `init`, `openChapter`, proprietà `pendingTarget`)
- `Sources/YumeApp/Views/MangaInspectorView.swift`
- `Sources/YumeCore/Resources/it.lproj/Localizable.strings`
- `Tests/YumeCoreTests/SeriesBookmarkTests.swift` (nuovo)

**Fuori ambito** (non toccare, anche se sembrano correlati):

- `ChapterReadingProgress` (forma Codable), `saveProgress`, `toggleBookmark`,
  `setCompleted`, `copyProgress`, `migrateLibraryEntry`: nessun cambio di
  semantica dei segnalibri, nessuna migrazione tra fonti.
- `ReaderScrubberView`, popover capitoli in `MangaReaderView`, tasto `B`: nessuna
  lista segnalibri dentro il reader, nessuna azione "rimuovi" nell'ispettore
  (vedi note di manutenzione).
- `DownloadManager`, `DownloadsView`, `LibraryView`, `LibraryStore`.
- `ReaderPreferences` e `UserDefaults`.
- Qualunque altro piano in `plans/`.

## Flusso git

- Branch suggerito: `advisor/005-series-bookmarks`.
- **Non fare commit né push** salvo richiesta esplicita dell'operatore. Se
  richiesto: messaggi in stile del repo (imperativo, frase con maiuscola, senza
  prefissi), p.es. `Add series bookmarks list to the inspector`.

## Passi

### Passo 1: tipi puri in YumeCore (target, risoluzione pagina, sessione)

In `ReaderModels.swift`, subito prima di `ReaderSession` (riga 192):

```swift
/// One-shot request to open `chapterId` on `pageIndex`. Never persisted.
public struct ReaderPageTarget: Hashable, Sendable {
    public let chapterId: String
    public let pageIndex: Int

    public init(chapterId: String, pageIndex: Int) {
        self.chapterId = chapterId
        self.pageIndex = pageIndex
    }
}

/// Which page a chapter opens on. A target for this chapter beats everything, completed chapters
/// included; otherwise the order is the one the reader always had: end, saved page, first page.
public enum ReaderStartPage {
    public struct Resolution: Equatable, Sendable {
        public let pageIndex: Int
        public let targetApplied: Bool
        public let targetWasClamped: Bool
    }

    public static func resolve(
        pageCount: Int,
        chapterId: String,
        startAtEnd: Bool,
        target: ReaderPageTarget?,
        saved: ChapterReadingProgress?
    ) -> Resolution { … }
}
```

Regole di `resolve` (D6, D7), con `last = max(0, pageCount - 1)`:
1. `target?.chapterId == chapterId && pageCount > 0` → pagina `min(max(0, target.pageIndex), last)`,
   `targetApplied: true`, `targetWasClamped: pagina != target.pageIndex`.
2. `startAtEnd` → `last`.
3. `saved` non completato con `saved.lastPageIndex < pageCount` → `max(0, saved.lastPageIndex)`
   (identico al codice alle righe 271-274).
4. altrimenti `0`.
`targetApplied`/`targetWasClamped` sono `false` nei casi 2–4.

In `ReaderSession` aggiungi `public var initialTarget: ReaderPageTarget?` e il
parametro finale `initialTarget: ReaderPageTarget? = nil` nell'`init` (assegnalo).

**Verifica**: `swift build --product Yume` → exit 0 (nessun chiamante cambia: il
parametro ha default).

### Passo 2: proiezione dei segnalibri di una serie

In `ReaderModels.swift`, dopo `ChapterReadingProgress`:

```swift
public struct SeriesBookmark: Identifiable, Hashable, Sendable {
    public let chapterId: String
    public let chapterName: String      // name stored in the record, used when the chapter isn't listed
    public let pageIndex: Int           // 0-based
    public let totalPages: Int          // 0 when unknown
    public let isChapterListed: Bool
    public var id: String { "\(chapterId)#\(pageIndex)" }
}
```

Dentro `ReadingProgressStore`, accanto a `bookmarkedPages(for:)` (riga 403):

```swift
/// Bookmarks of one series as one source shows it. Read-only view over the progress records.
/// A record belongs when its chapter is in `listedChapterIds` (the id is `sourceKey::chapterUrl` for remote and
/// downloaded sessions alike, whereas `seriesKey` differs between them) or when its `seriesKey` is in `seriesKeys`
/// (keeps bookmarks of chapters the source no longer lists).
/// Order: listed chapters as in `listedChapterIds`, then the rest, most recently updated first; pages ascending.
public func bookmarks(inChapters listedChapterIds: [String], seriesKeys: Set<String>) -> [SeriesBookmark]
```

Implementazione: `position = Dictionary(listedChapterIds.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })`
(ID duplicati nella lista della fonte non devono duplicare righe); filtra
`progressByChapterId.values` con `!bookmarkedPages.isEmpty && (position[chapterId] != nil || seriesKeys.contains(seriesKey))`;
ordina: entrambi elencati → per `position`; elencato prima del non elencato;
entrambi non elencati → `updatedAt` decrescente, poi `chapterId` crescente
(spareggio deterministico: ISO 8601 perde i sub-secondi dopo un reload); poi
`flatMap` sulle pagine ordinate. Una sola passata O(record).

**Verifica**: `swift build --product Yume` → exit 0.

### Passo 3: lo store passa il target alla sessione

In `YumeStore.swift` (D10):

- `openChapterInReader(_:manga:allChapters:startPage:)` con `startPage: Int? = nil`.
  Dopo il calcolo di `ordered`:
  ```swift
  let target = startPage.flatMap { page in
      ordered.first { $0.chapterUrl == chapter.url }.map { ReaderPageTarget(chapterId: $0.id, pageIndex: page) }
  }
  ```
  e passalo a `ReaderSession(… initialTarget: target)`. Se `chapter` non è in
  `ordered` (fallback `?? 0` esistente) il target è `nil`: nessun target su un
  capitolo sbagliato.
- `openLocalRecordInReader(_:startPage:)` con `startPage: Int? = nil`:
  `let found = sorted.firstIndex { $0.id == record.id }`, `activeIndex = found ?? 0`,
  target solo se `found != nil`, con `chapterId: entries[found].id`.
- Non cambiare altro (`markReadActivity`/`markChaptersSeen` restano: l'utente ha
  davvero aperto il reader).

**Verifica**: `swift build --product Yume` → exit 0. I tre chiamanti
dell'ispettore e gli altri in `YumeStore`/`DownloadsView` compilano senza modifiche.

### Passo 4: test di YumeCore (prima del lato UI)

Crea `Tests/YumeCoreTests/SeriesBookmarkTests.swift` come descritto in "Piano dei
test". Lancia `swift test --filter SeriesBookmarkTests`.

**Verifica**: exit 0, tutti i test `passed`. Se un test fallisce due volte dopo un
tentativo ragionevole di correzione → condizione di STOP.

### Passo 5: il `ReaderViewModel` applica il target una sola volta

In `ReaderViewModel.swift` (D5, D6, D7, D8):

1. `private var pendingTarget: ReaderPageTarget?`. Nell'`init`:
   ```swift
   self.store = store
   self.pendingTarget = session.initialTarget
   var cleared = session
   cleared.initialTarget = nil     // the session in `store.activeReaderSession` must not replay it
   self.session = cleared
   ```
2. In `openChapter(at:startAtEnd:)`, dopo il `guard` iniziale e prima di
   `session.activeChapterIndex = index`:
   ```swift
   if pendingTarget?.chapterId != session.chapters[index].id { pendingTarget = nil }
   ```
3. Sostituisci le righe 268–286 con `ReaderStartPage.resolve(pageCount: loaded.count,
   chapterId: entry.id, startAtEnd: startAtEnd, target: pendingTarget,
   saved: store.readingProgress.progress(for: entry.id))`, poi:
   ```swift
   if resolution.targetApplied { self.pendingTarget = nil }
   self.currentPageIndex = resolution.pageIndex
   if self.layoutMode == .webtoon { self.webtoonScrollTarget = resolution.pageIndex }
   self.ensurePagesLoadedAround(resolution.pageIndex)
   // Opening a bookmark is a visit: saving here would move "Continue reading" and could mark the chapter read.
   if !resolution.targetApplied { self.persistProgress() }
   self.resetAutoHideTimer()
   if resolution.targetWasClamped { showToast(L10n.text("That page is no longer in this chapter.")) }
   ```
   Il `catch` resta com'è: su errore `pendingTarget` non viene toccato (D5, retry).
4. `reloadCurrentChapter()`, `goToNextChapter()`, popover capitoli e
   `goPrevious` continuano a chiamare `openChapter` senza target: nessuna modifica.

**Verifica**: `swift build --product Yume` → exit 0.

### Passo 6: elenco nell'ispettore

In `MangaInspectorView.swift`:

1. `private enum ListMode { case chapters, bookmarks }` e
   `@State private var listMode: ListMode = .chapters`. Nel blocco
   `if newValue.id != cachedManga?.id` di `.onChange(of: store.selectedManga)`
   aggiungi `listMode = .chapters`.
2. `private func seriesBookmarks(for manga: MangaSummary) -> [SeriesBookmark]`:
   `guard let chapters = activeDetail?.chapters else { return [] }` (D4), poi
   ```swift
   let ordered = newestFirst ? chapters : Array(chapters.reversed())
   return store.readingProgress.bookmarks(
       inChapters: ordered.map { chapterId($0, manga: manga) },
       seriesKeys: [manga.id, "\(manga.sourceKey)::\(manga.name)"]
   )
   ```
   Chiamala **una sola volta** per valutazione del corpo (nel ramo `if let manga`
   del `body`) e passa il risultato ai figli: non dentro le righe.
3. Corpo: dopo il primo `Divider()`, se `!bookmarks.isEmpty` mostra
   `listModePicker(count:)` (+ `Divider()`); poi
   ```swift
   if listMode == .bookmarks && !bookmarks.isEmpty {
       bookmarksList(bookmarks, for: manga)
   } else {
       if activeDetail?.chapters.isEmpty == false { chapterControls; Divider() }   // as today
       chaptersList(for: manga)                                                    // as today
   }
   ```
   Le condizioni esistenti non cambiano: con lista capitoli vuota si vede il
   solito `ContentUnavailableView` e il picker permette comunque di raggiungere i
   segnalibri (tutti "non elencati").
4. `listModePicker`: `Picker(L10n.text("Chapters or bookmarks"), selection: $listMode)`
   con `Text(L10n.text("Chapters")).tag(ListMode.chapters)` e
   `Text(L10n.text("Bookmarks (\(count))")).tag(ListMode.bookmarks)`,
   `.pickerStyle(.segmented)`, `.labelsHidden()`, `.controlSize(.small)`,
   padding come `chapterControls` (16 / 8).
5. `bookmarksList`: `List(bookmarks) { … }.listStyle(.plain)` come la lista
   capitoli (nessuna `selection`). Una sola volta prima della lista:
   `let byId = Dictionary(chapters.map { (chapterId($0, manga: manga), $0) }, uniquingKeysWith: { first, _ in first })`.
   Riga = `Button` `.buttonStyle(.plain)` con `.contentShape(Rectangle())`:
   - icona `bookmark.fill` arancione (come il reader, MangaReaderView.swift:272-282);
   - titolo: nome del capitolo vivo (`byId[bookmark.chapterId]?.name`) altrimenti `bookmark.chapterName`;
   - sottotitolo `caption2`: `Page \(n) of \(total)` se `totalPages > 0`, altrimenti
     `Page \(n)` (n = `pageIndex + 1`); poi, se non elencato: `Available offline`
     (record presente) oppure `Chapter no longer listed`;
   - azione:
     ```swift
     if let chapter = byId[bookmark.chapterId] {
         store.openChapterInReader(chapter, manga: manga, allChapters: chapters, startPage: bookmark.pageIndex)
     } else if let record = store.downloadManager.localRecords.first(where: { $0.id == bookmark.chapterId }) {
         store.openLocalRecordInReader(record, startPage: bookmark.pageIndex)
     }
     ```
   - riga non elencata e senza record: `.disabled(true)`, testo `.secondary`;
   - `.help(L10n.text("Open \(name) at page \(n)"))` sulle righe apribili.
   `localRecords.first(where:)` è valutato solo per righe non elencate (poche).

**Verifica**: `swift build --product Yume` → exit 0.

### Passo 7: stringhe italiane

In `it.lproj/Localizable.strings` (file in ordine alfabetico: inserisci ciascuna
chiave al posto giusto):

```
"Bookmarks (%lld)" = "Segnalibri (%lld)";
"Chapter no longer listed" = "Capitolo non più in elenco";
"Chapters or bookmarks" = "Capitoli o segnalibri";
"Open %@ at page %lld" = "Apri %@ a pagina %lld";
"That page is no longer in this chapter." = "Quella pagina non è più in questo capitolo.";
```

**Verifica**: il `grep -c` della tabella comandi → `5`; `swift build --product Yume` → exit 0.

### Passo 8: QA GUI isolata

Esegui la checklist di "QA manuale" sotto. Se non puoi aprire la serie fixture
nell'ispettore senza una fonte reale → STOP (vedi condizioni).

## Piano dei test

Nuovo file `Tests/YumeCoreTests/SeriesBookmarkTests.swift`, Swift Testing, struct
`@MainActor SeriesBookmarkTests` (modello: `LibrarySourceTests.swift:5-9`).
Ogni test usa cartella temporanea e `UserDefaults(suiteName: "yume.bookmarks.test.\(UUID())")`
rimossa con `removePersistentDomain` (modello: `ReaderCoreTests.swift:175-190`);
**mai** `UserDefaults.standard` né dati reali.

Proiezione (`bookmarks(inChapters:seriesKeys:)`):

1. `listedChaptersKeepTheDisplayedOrder`: capitoli `["s::c3","s::c2","s::c1"]`; segnalibri c1 pagine 4 e 1, c3 pagina 2 → ID in ordine `s::c3#2, s::c1#1, s::c1#4`, tutti `isChapterListed`.
2. `downloadedSessionBookmarksMatchByChapterId`: record con `seriesKey` locale `"s::Title"` su capitolo elencato; si passa solo il `seriesKey` remoto → la riga c'è (criterio `chapterId`).
3. `unlistedChaptersStayVisibleAfterListedOnes`: un record con `seriesKey` remoto e uno con `seriesKey` locale, capitoli assenti dalla lista → entrambi presenti, `isChapterListed == false`, dopo le righe elencate, con `chapterName` del record. (Non si asserisce l'ordine reciproco dei due: dipende da `Date()`.)
4. `otherSeriesAndSourcesAreExcluded`: capitolo `"other::c1"` con `seriesKey` di un'altra fonte e `"s::zzz"` con `seriesKey` `"s::Other"` → esclusi.
5. `recordsWithoutBookmarksAddNoRows`: `setCompleted(true, …)` senza segnalibri → nessuna riga.
6. `duplicateListedIdsDoNotDuplicateRows`: lista con lo stesso ID due volte → una sola riga per pagina.
7. `idsAreUniqueAndSurviveReload`: chapterId con `#` nell'URL (`"s::c#1"`) e `"s::c"`; `Set(ids).count == ids.count`; dopo `flushSync()` e nuovo `ReadingProgressStore` sulla stessa cartella gli ID sono identici.

Risoluzione pagina (`ReaderStartPage.resolve`):

8. `resumesASavedPartialChapter`: nessun target, `saved` non completato a pagina 7 di 20 → 7, `targetApplied == false`.
9. `completedChapterRestartsAtZeroWithoutTarget`: `saved.isCompleted` → 0.
10. `targetBeatsCompletedAndSavedPage`: stesso `saved` completato e uno parziale, target pagina 3 → 3, `targetApplied == true`, `targetWasClamped == false`.
11. `targetBeyondThePagesIsClamped`: 20 pagine, target 31 → 19, `targetWasClamped == true`.
12. `targetForAnotherChapterIsIgnored`: `chapterId` diverso → regole normali, `targetApplied == false`.
13. `startAtEndStillWorksAndTargetWinsOverIt`: senza target → ultima pagina; con target del capitolo → il target.

Store (`YumeStore`, costruito come `LibrarySourceTests.makeStore` ma con `ReadingProgressStore` a defaults isolati):

14. `startPageTargetsTheOpenedChapterOnly`: `openChapterInReader(it-2, startPage: 6)` su `[it-1, it-2, it-3]` → `activeReaderSession?.activeChapter?.id == "mangaworld_it::it-2"` e `initialTarget == ReaderPageTarget(chapterId: "mangaworld_it::it-2", pageIndex: 6)`; senza `startPage` → `initialTarget == nil`.
15. `localSessionTargetsTheRecordChapter`: `downloads.json` con un record (file di esempio reale in cartella temporanea, come `PerformanceCachingTests.swift:207-225`), `openLocalRecordInReader(record, startPage: 2)` → `initialTarget` con `chapterId == record.id`.

Non si testano `ReaderViewModel` e le viste (nessun target di test per `YumeApp`): la
logica decisionale sta in `ReaderStartPage` (test 8–13); il non-persistere con
target e il consumo one-shot sono coperti dalla QA e dalla revisione del diff.

## QA manuale (GUI, solo dati sintetici)

Regole: mai la libreria reale, mai fonti reali, mai rete. Non toccare le
preferenze del reader né le Impostazioni (i `UserDefaults` possono essere
condivisi con l'app reale, vedi AGENTS.md). Non confermare "Sposta nel Cestino".
Riserva i percorsi indicati con `mkdir /tmp/yume-ui && mkdir /tmp/yume-home` prima di qualsiasi build o seed. Se esistono già, **STOP**: non riutilizzare, sovrascrivere o cestinare dati preesistenti.
Pulizia finale: sposta `/tmp/yume-home` e la build QA in `~/.Trash`, niente `rm`.

1. Build: `YUME_BUILD_DIR=/tmp/yume-ui ./scripts/build-app.sh --debug`.
2. Fixture in `/tmp/yume-home/Library/…` (usando `CFFIXED_USER_HOME=/tmp/yume-home`), generata
   da un test/script **temporaneo fuori dal repo o rimosso dopo l'uso**, mai committato:
   - serie `QA Series`, fonte inventata `qa_src`, capitoli URL `qa-1`…`qa-4`;
   - `MetadataDiskCache(directory: …/Library/Caches/Yume/Metadata).saveDetail(…)` per
     `manga.id` (fresca: soft TTL 15 min, rilanciare se scaduta) e una voce in
     `library.json` via `LibraryStore.add(...)` + `flushSync()`;
   - capitoli scaricati in formato cartella (PNG a tinta unita, numerati
     sulla pagina): `qa-1` 10 pagine (completato), `qa-2` 6 pagine, `qa-3` 10
     pagine, `qa-4` 10 pagine (progresso parziale a pagina 6), più `qa-gone` (10
     pagine, scaricato ma **non** nella lista capitoli); `downloads.json` coi relativi
     `LocalDownloadRecord` (modello: `PerformanceCachingTests.swift:210-223`);
   - `reading_progress.json` via `ReadingProgressStore(baseDirectory:userDefaults:)` con `UserDefaults`
     di una suite isolata (mai `.standard`) e `flushSync()`. Gli indici di pagina sono 0-based
     (la UI mostra +1). Segnalibri: `qa-1` indici 2 e 9 (`seriesKey` = `manga.id`, capitolo
     completato); `qa-2` indice 8 (oltre le 6 pagine → clamp); `qa-3` indice 0 con `seriesKey`
     `"qa_src::QA Series"` (formato locale, capitolo elencato); `qa-gone` indice 3 con `seriesKey`
     `"qa_src::QA Series"` (scaricato, non elencato: appartiene solo per `seriesKey`); `qa-missing`
     indice 1 con `seriesKey` = `manga.id` (non scaricato, non elencato). Scrivi **per ultimo**
     il progresso parziale di `qa-4` (`saveProgress`, indice 5) così che sia il record con
     `updatedAt` massimo, cioè il "Continua a leggere" iniziale.
3. Nella stessa home sintetica salva `{"repositories":[]}` come `Library/Application Support/Yume/repositories.json` (il catalogo non deve andare in rete). Avvio: `CFFIXED_USER_HOME=/tmp/yume-home /tmp/yume-ui/Yume.app/Contents/MacOS/Yume -yume.didBootstrapStarterExtensions YES`
   (binario diretto, non `open`). Libreria → `QA Series`.

Checklist (ognuna osservata, non assunta):

- [ ] Compare il picker `Bookmarks (n)` con n = 6; una serie senza segnalibri non mostra il picker e l'ispettore è identico a prima.
- [ ] Ordine: prima i capitoli elencati (nell'ordine della lista, invertito con il pulsante ordinamento), poi i due non elencati (`qa-gone` e `qa-missing`, il più recentemente aggiornato per primo).
- [ ] `qa-missing` è visibile, attenuata, con `Chapter no longer listed`, e non reagisce al click.
- [ ] `qa-gone` mostra `Available offline` e si apre a pagina 4.
- [ ] Click su `qa-1` pagina 3 (capitolo **completato**) → il reader apre a pagina 3, non a 1.
- [ ] Chiuso il reader: `reading_progress.json` di `qa-1` ha ancora `isCompleted: true` e `updatedAt` invariato; "Continua a leggere" nomina lo stesso capitolo di prima (`qa-4`).
- [ ] Click su `qa-2` pagina 9 → atterra sull'ultima pagina (6) con il toast `Quella pagina non è più in questo capitolo.`; progresso di `qa-2` invariato.
- [ ] La riga `qa-3` (segnalibro con `seriesKey` locale) è presente e si apre a pagina 1.
- [ ] Aperto un segnalibro, cambia capitolo dal popover e torna indietro: il capitolo originale riprende con le regole normali (ripresa/0), il target non si ripete.
- [ ] Nel reader premi `B` su una pagina, chiudi: il contatore del picker cresce di 1 senza rilancio dell'app.
- [ ] Il picker è raggiungibile da tastiera e le righe sono pulsanti annunciati da VoiceOver con titolo e pagina.

Layout webtoon non verificabile in GUI senza cambiare preferenze condivise: resta
coperto dalla revisione (stesso `webtoonScrollTarget = resolution.pageIndex`) e va
dichiarato come non verificato.

## Criteri di completamento

Tutti devono valere:

- [ ] `swift build --product Yume` esce con 0.
- [ ] `swift test --filter SeriesBookmarkTests` esce con 0, 15 test `passed`.
- [ ] `swift test --filter ReaderCoreTests` e `swift test --filter LibrarySourceTests` escono con 0.
- [ ] `grep -c` delle chiavi italiane (tabella comandi) restituisce `5`.
- [ ] `git diff -U0 -- Sources/YumeCore/Models/ReaderModels.swift` non mostra modifiche dentro `struct ChapterReadingProgress` né ai suoi `CodingKeys`/campi (nessuna modifica di schema).
- [ ] `grep -rn "initialTarget" Sources` mostra solo `ReaderModels.swift`, `YumeStore.swift` e `ReaderViewModel.swift`.
- [ ] La checklist QA è tutta spuntata, oppure i punti non eseguibili sono dichiarati esplicitamente come non verificati con il motivo.
- [ ] Nessun file fuori dall'elenco "In ambito" è modificato (`git status`), nessun file scratch rimasto nel repo.
- [ ] `plans/README.md` aggiornato (se esiste).

## Condizioni di STOP

Fermati e riferisci (non improvvisare) se:

- Il codice nei punti citati non corrisponde agli estratti (drift dal commit `ec176c8`).
- `ReaderSession` risulta costruita altrove con argomenti posizionali, o esiste già un concetto di "pagina iniziale" nel reader.
- `chapterId` locale e remoto non coincidono per lo stesso capitolo in un caso reale (ipotesi chiave di D2; per record legacy con `id` diverso da `sourceKey::chapterUrl`).
- Un test del passo 4 fallisce due volte dopo un tentativo ragionevole.
- Per il target serve modificare `saveProgress`/`toggleBookmark`/`ChapterReadingProgress` o aggiungere un campo persistito (viola D3).
- Il maintainer vuole rimuovere/modificare segnalibri dall'ispettore o mostrarli tra fonti diverse: è un'altra decisione (D1/D3), non estendere questo piano.
- La serie fixture non si apre nell'ispettore senza installare una fonte reale o toccare dati reali.

## Note di manutenzione

- **Formato ID duplicato**: `"\(sourceKey)::\(chapterUrl)"` esiste già in
  `ReaderChapterEntry.id`, `DownloadManager`, `YumeStore` e `chapterId(_:manga:)`
  dell'ispettore; questo piano non lo centralizza (refactor a parte). Se cambia,
  cambia anche il criterio D2 e i test 2 e 7.
- **Bookmark orfani**: restano visibili e inerti finché il capitolo non torna in
  elenco; la rimozione oggi si fa solo nel reader. Se i capitoli non più elencati
  si accumulano, la scelta di prodotto è un'azione "Rimuovi" nel menu contestuale
  (richiederebbe un metodo di rimozione in `ReadingProgressStore`): deliberatamente
  rimandata, non necessaria al requisito "solo segnalibri esistenti".
- **Offline senza cache**: senza dettaglio capitoli (`activeDetail == nil`) la
  sezione non compare (D4); i segnalibri dei capitoli scaricati restano raggiungibili
  da Download → reader → scrubber. Rivalutare se si aggiunge una vista offline della serie.
- **Persistenza e Continua a leggere** (D8): se in futuro la ripresa smette di
  usare `latestProgress(forSeriesKey:)` o `saveProgress` cambia significato
  (es. una pagina "ultima vista" separata), rivedere perché il target non persiste.
- **Revisione del PR**: controllare che `pendingTarget` sia azzerato solo quando
  applicato (non in `catch`), che `init` svuoti `session.initialTarget`, che
  `bookmarks(inChapters:seriesKeys:)` sia chiamato una volta per valutazione del
  corpo e che nessun hunk tocchi `ChapterReadingProgress`.
- **Scala**: la proiezione scorre tutti i record di progresso a ogni
  valutazione del corpo (anche ai tick dei download); è O(record) e trascurabile
  per migliaia di record. Se `progressByChapterId` crescesse di ordini di grandezza,
  indicizzare per `seriesKey` dentro lo store.
