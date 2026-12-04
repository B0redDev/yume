# Plan 001: La libreria mostra nella sidebar le serie salvate con capitoli nuovi

> **Istruzioni per l'esecutore**: segui il piano passo per passo. Esegui ogni
> comando di verifica e controlla il risultato atteso prima di passare al passo
> successivo. Se si verifica una condizione della sezione "STOP conditions",
> fermati e riferisci: non improvvisare. A lavoro finito aggiorna la riga di
> questo piano in `plans/README.md`, a meno che un revisore ti abbia dispatchato
> dicendo che l'indice lo gestisce lui.
>
> **Drift check (da eseguire per primo)**:
> `git diff --stat ec176c8..HEAD -- Sources/YumeCore/Models/LibraryModels.swift Sources/YumeCore/Store/YumeStore.swift Sources/YumeApp/Views/SidebarView.swift Sources/YumeApp/Views/LibraryView.swift Sources/YumeCore/Resources/it.lproj/Localizable.strings Tests/YumeCoreTests/LibraryStoreTests.swift Tests/YumeCoreTests/LibrarySourceTests.swift README.md AGENTS.md`
> Se un file in scope è cambiato dopo il commit del piano, confronta gli estratti
> di "Current state" con il codice vivo prima di procedere; se non coincidono è
> una STOP condition.

## Status

- **Priority**: P1
- **Effort**: S
- **Risk**: LOW
- **Depends on**: none
- **Category**: direction
- **Planned at**: commit `ec176c8`, 2026-12-04
- **Stato**: TODO

## Why this matters

Yume sa già quali serie salvate hanno capitoli non ancora visti: `LibraryEntry.newChapterCount`
alimenta il badge "N new" sulla copertina. Ma per scoprirli l'utente deve scorrere tutta la griglia
della libreria cercando badge. Una voce "Nuovi capitoli" nella sezione Library della sidebar,
con il numero di serie interessate, risponde alla domanda "c'è qualcosa di nuovo da leggere?"
a colpo d'occhio, riusando conteggi, ricerca, ordinamento e semantica "visto" esistenti.
Nessun polling, nessuna API nuova, nessun nuovo dato persistito: è una vista filtrata di dati che esistono già.

## Decisioni già prese (non rimetterle in discussione senza motivo)

| # | Decisione | Motivo |
|---|-----------|--------|
| D1 | Nuovo caso `LibraryFilter.newChapters` (non un nuovo caso di `SidebarSelection`) | Tutti gli `switch` su `SidebarSelection` instradano già `.library(_)` a `LibraryView` (`MainSplitView.swift:10,43,87`, `YumeStore.swift:225,432,717`), alla toolbar con il Sort e all'inspector. Un caso nuovo li toccherebbe tutti. Il titolo finestra viene gratis da `currentSourceTitle` (`YumeStore.swift:189-190`). |
| D2 | Appartenenza: `entry.newChapterCount > 0`, **in qualunque categoria** (anche "Finished reading") | L'elenco deve coincidere con le schede che mostrano il badge "N new" (`LibraryView.swift:329-341`, indipendente dalla categoria). Una serie finita che riceve un capitolo è proprio ciò che l'utente vuole vedere. |
| D3 | Il numero nella sidebar conta le **serie**, non i capitoli | Coerente con gli altri conteggi di riga (`count(in:)`, `entries.count`). |
| D4 | Riga sotto "All manga", sempre presente; il numero appare solo se > 0 (l'helper `row` già nasconde 0) | Una riga che compare/scompare farebbe puntare `List(selection:)` a una riga inesistente quando l'ultimo capitolo viene visto mentre la riga è selezionata. |
| D5 | Il numero usa la capsula accent già usata dal conteggio dei download attivi, non il grigio dei conteggi di categoria | È l'unico segnale "richiede attenzione" per gli elementi di libreria; la capsula del Download (`SidebarView.swift:26-31`) viene estratta in un helper condiviso. |
| D6 | **La serie aperta nell'inspector resta in elenco finché resta selezionata**, solo nel filtro `.newChapters` | Aprire una serie la segna vista (`showManga` → `markChaptersSeen`, `YumeStore.swift:634`): senza questa regola la scheda sparirebbe sotto il cursore, l'inspector resterebbe aperto su una serie non più evidenziata e le frecce della tastiera salterebbero alla prima scheda (`GridKeyboardNavigation.swift:51-53`). Nessuna nuova proprietà persistita o di stato: è un parametro di `filteredEntries`. |
| D7 | Ricerca e ordinamento: invariati (`librarySearchQuery`, `LibraryStore.sortOrder`) | Richiesta esplicita: riusare l'esistente. Niente "più nuovi prima". |
| D8 | Freschezza: invariata. I conteggi si aggiornano all'avvio (`startup()` → `refreshLibraryChapterCounts`, `YumeStore.swift:229`) e quando si apre una serie | Richiesta esplicita: niente polling. Limite noto in "Maintenance notes". |
| D9 | Etichetta "New chapters" / IT "Nuovi capitoli", icona `sparkles` | "Updates" esiste già in Settings (aggiornamenti dell'app) e come pallino arancione su Extensions: in un titolo finestra sarebbe ambiguo. |

## Current state

File rilevanti (letti di persona al commit `ec176c8`):

- `Sources/YumeCore/Models/LibraryModels.swift` — `LibraryFilter` (righe 28-61), `LibraryEntry.newChapterCount` (91-94), `LibraryStore.updateMetadata` (262-272), `markChaptersSeen` (274-278), `count(in:)` (280-282), `filteredEntries` (293-330).
- `Sources/YumeCore/Store/YumeStore.swift` — `filteredLibraryEntries` (178-181), `showManga` (632-635), `syncLibraryMetadataIfSaved` (693-709), `refreshLibraryChapterCounts` (793-803), `startup` (204-230).
- `Sources/YumeApp/Views/SidebarView.swift` — sezione Library (9-40), helper `row` (121-135), `countText` (137-141).
- `Sources/YumeApp/Views/LibraryView.swift` — `showsResumeStrip` (15-19), rami vuoti (23-45), `selectedEntryId` (165-168), badge scheda (329-341).
- `Sources/YumeApp/Views/Components/GridKeyboardNavigation.swift` — `move` (50-54).
- `Tests/YumeCoreTests/LibraryStoreTests.swift` (XCTest, 161 righe), `Tests/YumeCoreTests/LibrarySourceTests.swift` (Swift Testing, 102 righe, contiene `newChapterCountTracksWhatTheUserHasSeen` e `makeStore`).

Estratti attuali:

```swift
// LibraryModels.swift:28-34, 53-60
public enum LibraryFilter: String, Hashable, Identifiable, CaseIterable, Sendable {
    case all
    case reading
    case planToRead
    case completed
    ...
    public func matches(_ category: LibraryCategory) -> Bool {
        switch self {
        case .all: return true
        case .reading: return category == .reading
        case .planToRead: return category == .planToRead
        case .completed: return category == .completed
        }
    }
```

```swift
// LibraryModels.swift:86-94 — newChapterCount è già derivato, nessuno storage da aggiungere
/// Chapter count the user last saw; the difference with `knownChapterCount` is what's new.
public var seenChapterCount: Int?
...
public var newChapterCount: Int {
    guard let knownChapterCount, let seenChapterCount else { return 0 }
    return max(0, knownChapterCount - seenChapterCount)
}
```

```swift
// LibraryModels.swift:262-282 — semantica "visto" da riusare, NON modificare
public func updateMetadata(for manga: MangaSummary, chapterCount: Int? = nil, markSeen: Bool = false) {
    guard let idx = indexById[manga.id] else { return }
    entries[idx].manga = manga
    if let chapterCount {
        entries[idx].knownChapterCount = chapterCount
        if markSeen || entries[idx].seenChapterCount == nil {
            entries[idx].seenChapterCount = chapterCount
        }
    }
    persistEntries()
}

public func markChaptersSeen(for mangaId: String) {
    guard let idx = indexById[mangaId], entries[idx].newChapterCount > 0 else { return }
    entries[idx].seenChapterCount = entries[idx].knownChapterCount
    persistEntries()
}

public func count(in category: LibraryCategory) -> Int {
    entries.reduce(0) { $0 + ($1.category == category ? 1 : 0) }
}
```

```swift
// LibraryModels.swift:293-300 — filtro + ricerca + ordinamento da riusare
public func filteredEntries(filter: LibraryFilter, query: String) -> [LibraryEntry] {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

    let filtered = entries.filter { entry in
        guard filter.matches(entry.category) else { return false }
        if !q.isEmpty {
            let m = entry.manga
            return m.name.lowercased().contains(q)
            ...
```

```swift
// YumeStore.swift:178-181
public var filteredLibraryEntries: [LibraryEntry] {
    guard case .library(let filter) = selection else { return [] }
    return library.filteredEntries(filter: filter, query: librarySearchQuery)
}
```

```swift
// YumeStore.swift:632-635 — selezionare una serie la segna vista (stessa cosa fa openChapterInReader, :901)
private func showManga(_ manga: MangaSummary) {
    selectedManga = manga
    library.markChaptersSeen(for: manga.id)
    detailError = nil
```

```swift
// YumeStore.swift:225-229 — l'unico refresh dei conteggi: una volta, all'avvio
        case .library, .downloads, .extensions:
            break
        }

        await refreshLibraryChapterCounts()
```

```swift
// SidebarView.swift:10-17 e 25-31
row(.library(.all), title: L10n.text("All manga"), icon: "books.vertical", count: store.library.entries.count)
ForEach(LibraryCategory.allCases) { category in
    row(
        .library(LibraryFilter(category)),
        ...
if store.downloadManager.activeCount > 0 {
    Text("\(store.downloadManager.activeCount)")
        .font(.caption2.weight(.semibold).monospacedDigit())
        .padding(.horizontal, 6)
        .padding(.vertical, 1.5)
        .background(Color.accentColor, in: Capsule())
        .foregroundStyle(.white)
} else if ...
```

```swift
// SidebarView.swift:121-141
private func row(_ selection: SidebarSelection, title: String, icon: String, count: Int) -> some View {
    NavigationLink(value: selection) {
        Label {
            HStack {
                Text(title)
                Spacer()
                if count > 0 {
                    countText(count)
                }
            }
        } icon: {
            Image(systemName: icon)
        }
    }
}

private func countText(_ count: Int) -> some View { ... }
```

```swift
// LibraryView.swift:15-19 e 34-45 e 165-168
private var showsResumeStrip: Bool {
    store.selection == .library(.all)
        && store.librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && !store.resumeLibraryEntries.isEmpty
}
...
} else if store.filteredLibraryEntries.isEmpty {
    ContentUnavailableView {
        Label(L10n.text("No manga found"), systemImage: "magnifyingglass")
    } description: {
        Text(L10n.text("No titles match the current filters."))
    } actions: {
        Button(L10n.text("Show all")) { store.selection = .library(.all); store.librarySearchQuery = "" }
        .buttonStyle(.bordered)
    }
} else {
...
/// The entry shown in the inspector, also while it shows one of the entry's linked sources.
private var selectedEntryId: String? {
    store.selectedManga.flatMap { store.library.entry(containing: $0.id)?.id }
}
```

```swift
// GridKeyboardNavigation.swift:50-54 — con selectedID assente dalla lista, le frecce saltano alla prima scheda
private func move(_ direction: MoveCommandDirection, proxy: ScrollViewProxy) {
    guard let current = selectedID.flatMap({ ids.firstIndex(of: $0) }) else {
        if let first = ids.first { onSelect(first) }
        return
    }
```

Convenzioni da rispettare (da `AGENTS.md`, già verificate):

- Localizzazione: sempre `L10n.text("English key")`; ogni chiave nuova richiede una riga in `Sources/YumeCore/Resources/it.lproj/Localizable.strings`. Non esiste `en.lproj/Localizable.strings`: l'inglese è la chiave stessa. Non servono plurali per le chiavi di questo piano.
- Test: "Older files use XCTest; extend them in their own framework". `LibraryStoreTests` è XCTest (`makeManga(idSuffix:...)`, temp dir + `UserDefaults(suiteName:)`, vedi `testFilteringAndSorting` righe 67-109 come esemplare); `LibrarySourceTests` è Swift Testing (`@Test`, `#expect`, `makeStore(details:)`).
- Stile: 4 spazi, nessun linter, commenti solo per un "perché" non ovvio. UI: controlli nativi (`ContentUnavailableView`), pattern esistenti.
- Commit (solo se l'operatore lo chiede): imperativo, maiuscola iniziale, senza prefisso, es. "Add a New chapters list to the library sidebar".

## Commands you will need

| Scopo | Comando | Esito atteso |
|-------|---------|--------------|
| Compile check | `swift build --product Yume` | exit 0 |
| Test XCTest mirati | `swift test --filter LibraryStoreTests` | tutti verdi, inclusi 2 nuovi |
| Test Swift Testing mirati | `swift test --filter LibrarySourceTests` | tutti verdi, incluso 1 nuovo |

## Scope

**In scope** (gli unici file da modificare):

- `Sources/YumeCore/Models/LibraryModels.swift`
- `Sources/YumeCore/Store/YumeStore.swift` (solo `filteredLibraryEntries` + nuova `selectedLibraryEntryId`)
- `Sources/YumeApp/Views/SidebarView.swift`
- `Sources/YumeApp/Views/LibraryView.swift`
- `Sources/YumeCore/Resources/it.lproj/Localizable.strings`
- `Tests/YumeCoreTests/LibraryStoreTests.swift`
- `Tests/YumeCoreTests/LibrarySourceTests.swift`
- `README.md`, `AGENTS.md` (una frase ciascuno)

**Out of scope** (non toccare, anche se sembrano collegati):

- `newChapterCount`, `updateMetadata`, `markChaptersSeen`, `showManga`, `syncLibraryMetadataIfSaved`, `refreshLibraryChapterCounts`: la semantica "visto" e il baseline si riusano così come sono. Anche i casi limite esistenti (conteggio che cala e poi risale resta sotto `seenChapterCount`) restano invariati.
- `MainSplitView.swift`, `SidebarSelection`, `handleSelectionChange`: nessun nuovo caso di navigazione.
- Qualsiasi timer, `Task.sleep`, osservatore in background, notifica, badge del Dock, nuovo campo `Codable`, nuova chiave `UserDefaults`, nuovo file di persistenza.
- Azione "segna tutto come visto", nuovo ordinamento "più nuovi prima", conteggio dei capitoli nelle fonti collegate (`linkedSources`): idee separate, da decidere dal maintainer.
- `Sources/YumeCore/Resources/*/Localizable.stringsdict`: nessun plurale nuovo.
- Il repository `../yume-sources` (le estensioni).

## Git workflow

- Branch: `advisor/001-library-updates` (il repo usa `main`).
- **Non** committare né pushare: lascia le modifiche nel working tree per la revisione (preferenza del maintainer). Se l'operatore chiede un commit, messaggio suggerito: `Add a New chapters list to the library sidebar`.

## Steps

### Step 1: Modello — nuovo filtro, conteggio e "serie aperta"

In `LibraryModels.swift`:

1. Aggiungi `case newChapters` a `LibraryFilter` (dopo `completed`) e il ramo in `displayName`: `case .newChapters: return L10n.text("New chapters")`.
2. Sostituisci `matches(_ category: LibraryCategory)` con una versione sull'entry (unico chiamante: `filteredEntries`, riga 297; verifica con `grep -rn "\.matches(" Sources Tests`: gli altri `matches` appartengono a `LanguageFilter`/`extensionLanguageFilter`):

   ```swift
   public func matches(_ entry: LibraryEntry) -> Bool {
       switch self {
       case .all: return true
       case .reading: return entry.category == .reading
       case .planToRead: return entry.category == .planToRead
       case .completed: return entry.category == .completed
       case .newChapters: return entry.newChapterCount > 0
       }
   }
   ```

3. In `LibraryStore`, accanto a `count(in:)`:

   ```swift
   /// Saved series with chapters the user hasn't seen yet.
   public var newChapterEntryCount: Int {
       entries.reduce(0) { $0 + (LibraryFilter.newChapters.matches($1) ? 1 : 0) }
   }
   ```

   Non sovraccaricare `count(in:)` con `LibraryFilter`: `count(in: .reading)` diventerebbe ambiguo (il caso esiste in entrambi gli enum).
4. `filteredEntries` riceve il parametro `keeping` e usa il nuovo `matches`:

   ```swift
   public func filteredEntries(filter: LibraryFilter, query: String, keeping keptId: String? = nil) -> [LibraryEntry] {
       ...
       let filtered = entries.filter { entry in
           // Opening a series marks it seen; it stays listed under the inspector until it is closed.
           guard filter.matches(entry) || (filter == .newChapters && entry.id == keptId) else { return false }
   ```

   Il resto (ricerca, ordinamento) non cambia. Il `keeping` vale **solo** per `.newChapters`: negli altri filtri non deve cambiare nulla (cambiare categoria dal menu contestuale continua a far uscire la scheda, comportamento attuale).

**Verify**: `swift build --product Yume` → exit 0 (la UI compila ancora: `LibraryFilter(category)` e `filter.displayName` non cambiano).

### Step 2: Store — passare la serie aperta

In `YumeStore.swift` sostituisci `filteredLibraryEntries` (righe 178-181) e aggiungi la proprietà sopra di essa:

```swift
/// The library entry shown in the inspector, also while it shows one of the entry's linked sources.
public var selectedLibraryEntryId: String? {
    selectedManga.flatMap { library.entry(containing: $0.id)?.id }
}

public var filteredLibraryEntries: [LibraryEntry] {
    guard case .library(let filter) = selection else { return [] }
    return library.filteredEntries(filter: filter, query: librarySearchQuery, keeping: selectedLibraryEntryId)
}
```

Non aggiungere altro stato a `YumeStore`.

**Verify**: `swift build --product Yume` → exit 0.

### Step 3: Test core

Vedi "Test plan". Aggiungi i 2 test XCTest in `LibraryStoreTests.swift` e il test Swift Testing in `LibrarySourceTests.swift`.

**Verify**: `swift test --filter LibraryStoreTests` → verde (inclusi `testNewChaptersFilterListsSeriesWithUnseenChapters` e `testKeptEntryStaysListedOnlyInTheNewChaptersFilter`); `swift test --filter LibrarySourceTests` → verde (incluso `openingASeriesKeepsItInTheNewChaptersListUntilTheInspectorCloses`).

### Step 4: Sidebar

In `SidebarView.swift`:

1. Estrai la capsula del Download (righe 26-31) in un helper e usalo nel ramo `activeCount > 0` (comportamento identico):

   ```swift
   private func countBadge(_ count: Int) -> some View {
       Text("\(count)")
           .font(.caption2.weight(.semibold).monospacedDigit())
           .padding(.horizontal, 6)
           .padding(.vertical, 1.5)
           .background(Color.accentColor, in: Capsule())
           .foregroundStyle(.white)
   }
   ```

2. `row` guadagna `emphasized: Bool = false`; con `count > 0` mostra `countBadge(count)` se `emphasized`, altrimenti `countText(count)` come oggi.
3. Subito dopo la riga "All manga" (riga 10), prima del `ForEach` delle categorie:

   ```swift
   row(
       .library(.newChapters),
       title: LibraryFilter.newChapters.displayName,
       icon: "sparkles",
       count: store.library.newChapterEntryCount,
       emphasized: true
   )
   ```

**Verify**: `swift build --product Yume` → exit 0; `grep -n "countBadge" Sources/YumeApp/Views/SidebarView.swift` → 3 righe (definizione, riga Download, `row`).

### Step 5: LibraryView

In `LibraryView.swift`:

1. Estrai `private var isSearching: Bool { !store.librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }` e usala in `showsResumeStrip` (`&& !isSearching`, comportamento identico).
2. `selectedEntryId` (righe 165-168) diventa `private var selectedEntryId: String? { store.selectedLibraryEntryId }` (la doc-comment si sposta in `YumeStore`, quindi rimuovila qui). Nessun altro uso cambia.
3. Nel ramo `store.filteredLibraryEntries.isEmpty` (riga 34) distingui il caso "niente di nuovo" dal caso "la ricerca non trova nulla":

   ```swift
   } else if store.filteredLibraryEntries.isEmpty {
       if store.selection == .library(.newChapters) && !isSearching {
           ContentUnavailableView {
               Label(L10n.text("No new chapters"), systemImage: "sparkles")
           } description: {
               Text(L10n.text("New chapters of the series in your library will show up here."))
           }
       } else {
           // ContentUnavailableView "No manga found" esistente, invariato
       }
   } else {
   ```

   Se la ricerca non trova nulla dentro "New chapters" resta il vuoto generico con "Show all" (comportamento accettato).

**Verify**: `swift build --product Yume` → exit 0.

### Step 6: Localizzazione

In `Sources/YumeCore/Resources/it.lproj/Localizable.strings` (il file è ordinato alfabeticamente e mette la chiave più lunga prima del suo prefisso, es. `"Next chapter (])"` prima di `"Next chapter"`):

- Prima di `"Newest first"` (riga 122), nell'ordine: 
  `"New chapters of the series in your library will show up here." = "I nuovi capitoli delle serie in libreria compariranno qui.";`
  `"New chapters" = "Nuovi capitoli";`
- Dopo `"No manga found"` (riga 132): `"No new chapters" = "Nessun nuovo capitolo";`

**Verify**: `grep -nE '^"(New chapters|No new chapters|New chapters of the series in your library will show up here\.)" =' Sources/YumeCore/Resources/it.lproj/Localizable.strings` → 3 righe; `plutil -lint Sources/YumeCore/Resources/it.lproj/Localizable.strings` → `OK`.

### Step 7: Documentazione

- `README.md` riga 9: `- Organize titles in your library, resume reading, and read downloaded chapters offline.` → `- Organize titles in your library, see which saved series have new chapters, resume reading, and read downloaded chapters offline.`
- `AGENTS.md` riga 34 (paragrafo "Navigation is driven by `SidebarSelection`…"): aggiungi in coda una frase: `` `LibraryFilter.newChapters` lists entries with `newChapterCount > 0`; the entry open in the inspector stays listed (`filteredEntries(keeping:)`) because opening a series marks its chapters seen. ``

**Verify**: `git diff --stat -- README.md AGENTS.md` → 2 file, 1 riga cambiata ciascuno.

### Step 8: QA grafica con dati sintetici (nessun dato reale dell'utente)

Regole: **non** copiare né fare `rsync` di `~/Library/Application Support/Yume` (l'opzione "optional" di `AGENTS.md` qui è vietata); **non** usare il menu Sort (scrive `yume.librarySortOrder` in `UserDefaults`, che può essere condiviso con l'app reale: l'ordinamento è coperto dai test unitari); non confermare mai "Move to Trash". Le serie sintetiche usano una fonte inesistente: il refresh all'avvio fallisce in silenzio e i conteggi seminati restano; il pannello dettaglio mostrerà un errore di rete, atteso.

1. In una shell dedicata: `QA=$(mktemp -d "${TMPDIR:-/tmp}/yume-updates.XXXXXX") && YUME_BUILD_DIR="$QA/build" ./scripts/build-app.sh --debug`. Usa la stessa shell nei passi successivi; verifica che il bundle sia sotto `$QA` prima del lancio.
2. Home isolata con libreria sintetica (incolla il blocco così com'è, senza indentazione, altrimenti `EOF` non chiude l'heredoc):

```bash
mkdir -p "$QA/home/Library/Application Support/Yume"
printf '%s\n' '{"repositories":[]}' > "$QA/home/Library/Application Support/Yume/repositories.json"
cat > "$QA/home/Library/Application Support/Yume/library.json" <<'EOF'
[
 {"manga":{"sourceKey":"qa_fake","sourceName":"QA Source","sourceLang":"EN","name":"QA Alpha","link":"/alpha","imageUrl":"","status":0,"genres":[]},"category":"reading","addedAt":"2026-01-01T00:00:00Z","knownChapterCount":15,"seenChapterCount":12,"linkedSources":[]},
 {"manga":{"sourceKey":"qa_fake","sourceName":"QA Source","sourceLang":"EN","name":"QA Bravo","link":"/bravo","imageUrl":"","status":0,"genres":[]},"category":"completed","addedAt":"2026-01-02T00:00:00Z","knownChapterCount":101,"seenChapterCount":100,"linkedSources":[]},
 {"manga":{"sourceKey":"qa_fake","sourceName":"QA Source","sourceLang":"EN","name":"QA Charlie","link":"/charlie","imageUrl":"","status":0,"genres":[]},"category":"planToRead","addedAt":"2026-01-03T00:00:00Z","knownChapterCount":20,"seenChapterCount":20,"linkedSources":[]},
 {"manga":{"sourceKey":"qa_fake","sourceName":"QA Source","sourceLang":"EN","name":"QA Delta","link":"/delta","imageUrl":"","status":0,"genres":[]},"category":"reading","addedAt":"2026-01-04T00:00:00Z","linkedSources":[]},
 {"manga":{"sourceKey":"qa_fake","sourceName":"QA Source","sourceLang":"EN","name":"QA Echo","link":"/echo","imageUrl":"","status":0,"genres":[]},"category":"reading","addedAt":"2026-01-05T00:00:00Z","knownChapterCount":8,"seenChapterCount":5,"linkedSources":[]},
 {"manga":{"sourceKey":"qa_fake","sourceName":"QA Source","sourceLang":"EN","name":"QA Foxtrot","link":"/foxtrot","imageUrl":"","status":0,"genres":[]},"category":"reading","addedAt":"2026-01-06T00:00:00Z","knownChapterCount":40,"seenChapterCount":39,"linkedSources":[]}
]
EOF
```

3. Avvia il binario direttamente (non `open`): `CFFIXED_USER_HOME="$QA/home" "$QA/build/Yume.app/Contents/MacOS/Yume" -yume.didBootstrapStarterExtensions YES` (per l'italiano aggiungi `-AppleLanguages "(it)"`, usando una fixture nuova). Verifica con screenshot a 980×620 e a una finestra larga:
   - Sidebar: "New chapters" sotto "All manga" con capsula accent **4** (Alpha, Bravo, Echo, Foxtrot); "All manga" mostra 6; Delta (mai contata) e Charlie (visto tutto) non contano.
   - Click sulla riga: titolo finestra "New chapters" (IT "Nuovi capitoli"); la griglia mostra esattamente Alpha, Bravo (completata: badge ✓ e "1 new"), Echo, Foxtrot, ciascuna col proprio "N new". Nessuna striscia "Continue reading".
   - Ricerca "alpha" in toolbar → solo Alpha; svuota.
   - Click su Alpha: l'inspector si apre, la scheda **resta in griglia, evidenziata, senza più badge**; la capsula scende a 3. Chiudi l'inspector (Esc): Alpha esce dall'elenco, capsula 3.
   - Frecce da tastiera: selezionando una scheda e premendo →, la selezione passa alla successiva (non salta alla prima).
   - Apri le restanti serie una per una e chiudi l'inspector (l'ultima aperta resta in elenco finché è selezionata): empty state "No new chapters" con `sparkles`, nessun numero sulla riga ("New chapters" resta selezionabile).
4. Dopo aver chiuso esclusivamente il processo di QA, sposta nel Cestino solo la directory `$QA` creata al passo 1.

**Verify**: tutti i punti di 3 osservati; riferisci screenshot/descrizione per ciascuno. Se il reflow della griglia quando l'elemento precedente esce (D6) risulta fastidioso, **non** costruire una variante "set trattenuto": annotalo nel report come decisione per il maintainer.

## Test plan

Modello: `testFilteringAndSorting` (`LibraryStoreTests.swift:67-109`) per struttura XCTest (temp dir, suite `UserDefaults`, `Thread.sleep(0.02)` tra gli `add` per differenziare `addedAt`); `newChapterCountTracksWhatTheUserHasSeen` (`LibrarySourceTests.swift:11-30`) per come si ottiene un `newChapterCount`: primo `updateMetadata(chapterCount:)` = baseline, il secondo più alto = capitoli nuovi.

**`LibraryStoreTests.swift`** (XCTest, in coda alla classe):

```swift
func testNewChaptersFilterListsSeriesWithUnseenChapters() throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("yume_lib_news_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let suiteName = "yume.library.news.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = LibraryStore(baseDirectory: tempDir, userDefaults: defaults)
    let berserk = makeManga(idSuffix: "berserk", name: "Berserk", author: "Kentaro Miura")
    let atelier = makeManga(idSuffix: "atelier", name: "Atelier", author: "Shirahama")
    let monster = makeManga(idSuffix: "monster", name: "Monster", author: "Urasawa")
    let fresh = makeManga(idSuffix: "fresh", name: "Dandadan")

    store.add(berserk, category: .reading)
    Thread.sleep(forTimeInterval: 0.02)
    store.add(atelier, category: .planToRead)
    Thread.sleep(forTimeInterval: 0.02)
    store.add(monster, category: .completed)
    store.add(fresh, category: .reading)  // never counted: no baseline, so nothing is new

    for manga in [berserk, atelier, monster] { store.updateMetadata(for: manga, chapterCount: 10) }
    store.updateMetadata(for: berserk, chapterCount: 12)
    store.updateMetadata(for: monster, chapterCount: 11)

    XCTAssertEqual(store.newChapterEntryCount, 2)
    store.sortOrder = .title
    XCTAssertEqual(store.filteredEntries(filter: .newChapters, query: "").map(\.manga.name), ["Berserk", "Monster"],
                   "every category, but neither the unchanged nor the never-counted series")
    XCTAssertEqual(store.filteredEntries(filter: .newChapters, query: "urasawa").map(\.manga.name), ["Monster"])
    store.sortOrder = .dateAdded
    XCTAssertEqual(store.filteredEntries(filter: .newChapters, query: "").map(\.manga.name), ["Monster", "Berserk"])

    store.markChaptersSeen(for: berserk.id)
    XCTAssertEqual(store.newChapterEntryCount, 1)
    XCTAssertEqual(store.filteredEntries(filter: .newChapters, query: "").map(\.manga.name), ["Monster"])
}

func testKeptEntryStaysListedOnlyInTheNewChaptersFilter() throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("yume_lib_kept_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let suiteName = "yume.library.kept.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = LibraryStore(baseDirectory: tempDir, userDefaults: defaults)
    let berserk = makeManga(idSuffix: "berserk", name: "Berserk")
    let monster = makeManga(idSuffix: "monster", name: "Monster")
    store.add(berserk, category: .reading)
    store.add(monster, category: .completed)
    for manga in [berserk, monster] {
        store.updateMetadata(for: manga, chapterCount: 10)
        store.updateMetadata(for: manga, chapterCount: 12)
    }
    store.sortOrder = .title

    store.markChaptersSeen(for: monster.id)  // what opening the series does
    XCTAssertEqual(store.filteredEntries(filter: .newChapters, query: "").map(\.manga.name), ["Berserk"])
    XCTAssertEqual(store.filteredEntries(filter: .newChapters, query: "", keeping: monster.id).map(\.manga.name), ["Berserk", "Monster"])
    XCTAssertEqual(store.filteredEntries(filter: .reading, query: "", keeping: monster.id).map(\.manga.name), ["Berserk"],
                   "keeping is for the new chapters list only")
}
```

**`LibrarySourceTests.swift`** (Swift Testing, accanto a `newChapterCountTracksWhatTheUserHasSeen`; usa `directory`, `italian` e `makeStore` esistenti, nessuno script di fonte viene eseguito: la `detailTask` creata da `showManga` viene cancellata da `clearSelection()` prima di girare):

```swift
@Test func openingASeriesKeepsItInTheNewChaptersListUntilTheInspectorCloses() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try await makeStore(details: [:])
    store.library.add(italian)
    store.library.updateMetadata(for: italian, chapterCount: 120)
    store.library.updateMetadata(for: italian, chapterCount: 123)
    store.selection = .library(.newChapters)
    #expect(store.filteredLibraryEntries.map(\.id) == [italian.id])

    store.selectLibraryEntry(try #require(store.library.entry(for: italian.id)))
    #expect(store.library.entry(for: italian.id)?.newChapterCount == 0, "opening a series marks it seen")
    #expect(store.filteredLibraryEntries.map(\.id) == [italian.id], "but it stays listed while it is open")

    store.clearSelection()
    #expect(store.filteredLibraryEntries.isEmpty)
}
```

Perché questi casi: il bug plausibile lato utente è (a) includere solo certe categorie, (b) contare serie mai contate o a baseline come "nuove", (c) far sparire la scheda aperta o far trapelare `keeping` negli altri filtri. Non si testano le view (nessun target UI test nel repo).

## Done criteria

Tutti devono valere:

- [ ] `swift build --product Yume` exit 0
- [ ] `swift test --filter LibraryStoreTests` e `swift test --filter LibrarySourceTests` verdi, 3 test nuovi presenti e passanti
- [ ] `grep -rn "matches(entry.category)" Sources` → nessun risultato
- [ ] `grep -n "case newChapters" Sources/YumeCore/Models/LibraryModels.swift` → 1 riga
- [ ] `git diff -- Sources | grep -E '^\+.*(Timer|Task\.sleep|UserDefaults|CodingKeys)'` → nessun risultato (nessun polling, nessun nuovo storage)
- [ ] `plutil -lint Sources/YumeCore/Resources/it.lproj/Localizable.strings` → `OK`, e le 3 chiavi nuove presenti (Step 6)
- [ ] Step 8 eseguito con dati sintetici; ripulita solo la directory temporanea creata per questa prova
- [ ] `git status --short` elenca solo file della lista "In scope" (più eventuali file in `plans/` non tuoi)
- [ ] riga del piano in `plans/README.md` aggiornata

## STOP conditions

Fermati e riferisci (non improvvisare) se:

- Gli estratti di "Current state" non corrispondono al codice vivo (drift).
- `grep -rn "\.matches(" Sources Tests` mostra chiamanti di `LibraryFilter.matches(_:)` fuori da `LibraryModels.swift`, o un `switch` esaustivo su `LibraryFilter` fuori dai file in scope (il compilatore lo segnalerebbe): richiederebbe di toccare file out of scope.
- Ti serve aggiungere stato persistito, un campo `Codable`, un timer/polling, una nuova proprietà osservata su `YumeStore` oltre `selectedLibraryEntryId`, o modificare `newChapterCount`/`markChaptersSeen`/`updateMetadata`: significa che il disegno non regge, il maintainer deve decidere.
- Una verifica fallisce due volte dopo un tentativo ragionevole di correzione.
- In QA la riga "New chapters" non si seleziona con `List(selection:)`, o la scheda aperta sparisce comunque dall'elenco: non aggirare con hack nella view, riferisci.
- Per la QA servirebbero dati reali dell'utente o la rete con account: non farlo, riferisci.

## Maintenance notes

- **Freschezza (limite noto, D8)**: i conteggi si aggiornano solo all'avvio e all'apertura di una serie. Un'app aperta per giorni non vedrà capitoli nuovi. Non basta richiamare `refreshLibraryChapterCounts()`: `detail(for:allowStale:false)` risponde prima dalla `detailCache` in memoria (`YumeStore.swift:608`), che non scade mai, quindi non rifarebbe alcuna richiesta. Un eventuale "Aggiorna ora" richiede di decidere come invalidare quella cache per le serie in libreria (piano separato).
- **Semantica "visto"**: se `showManga` / `openChapterInReader` cambiano il momento in cui chiamano `markChaptersSeen`, rivedere D6 e il test `openingASeriesKeepsItInTheNewChaptersListUntilTheInspectorCloses`.
- **Nuovi casi di `LibraryFilter`**: `matches(_ entry:)` è ora l'unico punto di appartenenza; `newChapterEntryCount` lo riusa, tenerlo così.
- **Reflow** (D6): quando si passa da una serie aperta a un'altra, la precedente (ormai vista) esce dalla griglia e le schede scorrono. Se risultasse fastidioso con i click, l'alternativa è un insieme "trattenuto fino alla chiusura dell'inspector" (più stato, logica di view non testabile): scartata ora, da rivalutare con feedback d'uso.
- **Revisione PR**: controllare che il `keeping` non cambi gli altri filtri, che la capsula del Download sia visivamente identica a prima, e che non compaiano file fuori scope.
- **Rinviato (fuori piano)**: "segna tutto come visto", ordinamento "più nuovi prima", conteggio sulle fonti collegate, aggiornamento on demand.
