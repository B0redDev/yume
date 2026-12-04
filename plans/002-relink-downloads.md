# Plan 002: Conservare i download con file mancante e ricollegarli a mano

> **Executor instructions**: Segui il piano passo per passo. Esegui ogni comando di
> verifica e controlla il risultato atteso prima di passare al passo successivo.
> Se si verifica una qualsiasi condizione della sezione "STOP conditions", fermati e
> riferisci: non improvvisare. Al termine aggiorna la riga di questo piano in
> `plans/README.md`, a meno che un revisore ti abbia dispatchato dicendo che
> l'indice lo gestisce lui.
>
> **Drift check (da eseguire per primo)**:
> `git diff --stat ec176c8..HEAD -- Sources/YumeCore/Services/DownloadManager.swift Sources/YumeCore/Models/DownloadModels.swift Sources/YumeCore/Models/ReaderModels.swift Sources/YumeCore/Store/YumeStore.swift Sources/YumeCore/Resources Sources/YumeApp/YumeApp.swift Sources/YumeApp/Views/DownloadsView.swift Sources/YumeApp/Views/MangaInspectorView.swift Sources/YumeApp/Views/MainSplitView.swift Sources/YumeApp/Views/Reader Tests/YumeCoreTests`
> Se uno di questi file è cambiato dopo la stesura, confronta gli estratti di "Current
> state" con il codice vivo prima di procedere; se non coincidono è una STOP condition.
> Un altro piano potrebbe aver toccato `YumeStore.swift` o `DownloadsView.swift`:
> in quel caso rilancia il controllo sui numeri di riga, non sulla logica.

## Status

- **Stato**: TODO
- **Priority**: P1 (oggi un file mancante cancella per sempre il record al successivo avvio o alla chiusura)
- **Effort**: M
- **Risk**: MED (cambia la semantica di `downloads.json` e di sei punti che lo leggono)
- **Depends on**: none
- **Category**: direction (con un difetto di perdita dati incluso)
- **Planned at**: commit `ec176c8`, 2026-12-04

## Why this matters

`DownloadManager.loadLocalRecords()` scarta all'avvio ogni record il cui file non esiste
(`DownloadManager.swift:584`). Poiché `flushSync()` alla chiusura riscrive `downloads.json`
partendo da `localRecords` già filtrato, basta avviare l'app con un disco esterno
smontato (o con un file spostato) e chiuderla: il record sparisce **dal disco**, senza
alcuna azione dell'utente. Il capitolo smette di risultare scaricato, il lavoro di
organizzazione è perso e l'unico rimedio è riscaricarlo. Il progresso di lettura invece
sopravvive (è indicizzato per `"\(sourceKey)::\(chapterUrl)"`, non per percorso), quindi
resta orfano. Dopo questo piano un record con file mancante resta nell'elenco e nel file
JSON, è dichiarato "non disponibile" ovunque, e l'utente può indicare a mano il nuovo
file o la nuova cartella senza cambiare id del capitolo né progresso.

## Current state

Repo: SwiftPM macOS 14, due target (`YumeCore` senza SwiftUI, `YumeApp` solo viste). Stato
condiviso in `YumeStore` (`@MainActor @Observable`). Persistenza JSON in
`~/Library/Application Support/Yume/`, scritta su una `ioQueue` in background e svuotata
con `flushSync()` in `willTerminateNotification`.

File rilevanti:

- `Sources/YumeCore/Services/DownloadManager.swift` — coda, record locali, persistenza (600 righe).
- `Sources/YumeCore/Models/DownloadModels.swift` — `LocalDownloadRecord` (tutti i campi `let`, righe 128–173).
- `Sources/YumeCore/Models/ReaderModels.swift` — `ReaderChapterEntry.isDownloaded` (riga 127).
- `Sources/YumeCore/Store/YumeStore.swift` — flussi reader/download.
- `Sources/YumeApp/Views/DownloadsView.swift` — tab "Downloaded".
- `Sources/YumeApp/Views/MangaInspectorView.swift` — righe capitolo e menu contestuale.
- `Sources/YumeApp/Views/Reader/{MangaReaderView,ReaderScrubberView,ReaderViewModel}.swift`.
- `Sources/YumeApp/YumeApp.swift` — flush alla chiusura.

**1. Il record viene scartato al caricamento** (`DownloadManager.swift:579-586`):

```swift
private func loadLocalRecords() {
    guard let data = try? Data(contentsOf: recordsFile),
          let decoded = try? JSONDecoder().decode([LocalDownloadRecord].self, from: data) else {
        return
    }
    localRecords = decoded.filter { FileManager.default.fileExists(atPath: $0.outputPath) }
    rebuildRecordsIndex()
}
```

`flushSync()` (righe 571–577) e `saveLocalRecords()` (588–594) scrivono `localRecords` così com'è.
`writeRecords` usa `JSONEncoder()` di default: `downloadedAt` è un numero (secondi dal 2001),
non ISO 8601, e `LocalDownloadRecord` non ha chiavi custom.

**2. Gli indici trattano ogni record come disponibile** (`DownloadManager.swift:139-166`):

```swift
public func recordForChapter(sourceKey: String, chapterUrl: String) -> LocalDownloadRecord? {
    recordsById["\(sourceKey)::\(chapterUrl)"]
}
public func downloadedCount(sourceKey: String, mangaTitle: String) -> Int {
    downloadedCountByMangaKey["\(sourceKey)::\(mangaTitle)"] ?? 0
}
private func rebuildRecordsIndex() {
    var byId: [String: LocalDownloadRecord] = [:]
    var counts: [String: Int] = [:]
    byId.reserveCapacity(localRecords.count)
    for rec in localRecords {
        byId[rec.id] = rec
        counts["\(rec.sourceKey)::\(rec.mangaTitle)", default: 0] += 1
    }
    recordsById = byId
    downloadedCountByMangaKey = counts
}
```

`localRecords` è `public private(set)` con `didSet { rebuildRecordsIndex() }` (righe 10–12): solo
`DownloadManager.swift` può mutarlo. Il completamento di un download rimpiazza il record
con lo stesso id (righe 434–436: `removeAll { $0.id == record.id }` + `insert(record, at: 0)`).
`removeLocalRecord(id:trashFile:)` (275–281) usa `trashItem` con `try?`.
`fileSizeBytes(at:)` è un metodo d'istanza `private` (riga 480), usato solo alla riga 419.

**3. Chiamanti che oggi assumono "record = file leggibile"** (la tabella guida i passi):

| Chiamante | Dove | Oggi |
|---|---|---|
| Reader: entry con record | `YumeStore.swift:895` `localRecord: downloadManager.recordForChapter(...)` | allega il record anche se il file è sparito a runtime → il reader mostra "Chapter file not found" invece di leggere online |
| Ripresa offline | `YumeStore.swift:952-956` | filtra con `FileManager.default.fileExists(atPath: $0.outputPath)` ad hoc |
| Apri record locale | `YumeStore.swift:973-976` | `fileExists(...) \|\| $0.id == record.id` ad hoc |
| Caricamento pagine | `YumeStore.swift:1010-1014` | lancia `ChapterReaderError.fileNotFound` ma non lo comunica a nessuno |
| Badge reader | `MangaReaderView.swift:129`, `:382`, `ReaderScrubberView.swift:97` | `entry.isDownloaded` = `localRecord != nil` (`ReaderModels.swift:127`) |
| Inspector | `MangaInspectorView.swift:236, 528-532, 542, 584, 625, 686-688, 728-731` | `isDownloaded`, "Show in Finder", badge verde, filtro "Download N chapters" |
| Badge copertine | `LibraryView.swift:178`, `CatalogGridView.swift:177` → `downloadedCount` | contano anche i record senza file |
| Tab Downloaded | `DownloadsView.swift:109-110, 258-260, 273, 299, 334, 347-355, 362-375, 390-406, 453-463` | conteggi/dimensioni, "Read now", "Open with default app", "Show in Finder", "Move to Trash…" su record qualsiasi |
| Sidebar | `SidebarView.swift:32-33` | `localRecords.count` (decisione: invariato, vedi sotto) |
| Coda (task) | `DownloadsView.swift:211-215` | bottone Finder su task completati (fuori scope, vedi sotto) |

**Convenzioni da rispettare** (da `AGENTS.md`, già verificate):

- 4 spazi, closure finali, un tipo per responsabilità. Commenti solo per un *perché* non ovvio.
- Errori di dominio come enum (`SourceMigrationError` in `LibraryModels.swift:407`, `ChapterReaderError`):
  `Error, Equatable, LocalizedError`, `errorDescription` via `L10n.text("…")`. Qui usa `throws` semplice
  (come `ChapterReaderError`), non `throws(...)` tipizzato: `Task` in Swift 6.0 non propaga l'errore tipizzato.
- Fallimenti visibili all'utente → stringa sullo store (`extensionActionError`, `catalogError`), le viste non
  tengono stato di business.
- Localizzazione: `L10n.text("English key \(value)")`; ogni chiave nuova va in `it.lproj/Localizable.strings`;
  i plurali in `Localizable.stringsdict` di `it.lproj` **e** `en.lproj`; `Int` → `%lld`, `String` → `%@`.
- Test: Swift Testing per i file nuovi, struct `@MainActor` con directory temporanea rimossa in `defer`,
  come `Tests/YumeCoreTests/LibrarySourceTests.swift`. Fixture CBZ con `CBZWriter.write(pages:metadata:to:)`
  (vedi `CBZWriterTests.swift`).
- App **non sandboxed** (`scripts/build-app.sh` firma ad-hoc, nessun entitlement): bastano i percorsi come
  stringa, niente security-scoped bookmark.
- Esemplare per il pannello di scelta: `DownloadFolderButton.chooseFolder()` (`DownloadsView.swift:122-133`).

Nessun `CONTEXT.md`, ADR o `DESIGN.md` nel repo.

## Decisioni già prese (non rimetterle in discussione)

1. **La disponibilità è stato derivato, mai persistito.** `downloads.json` non cambia formato: un record
   non disponibile è un record normale il cui `outputPath` non esiste. Se il disco torna, torna disponibile da solo.
   Niente campo `isMissing`, niente migrazione Codable.
2. **Lo stato vive in `DownloadManager.unavailableRecordIds: Set<String>`**, non è un `fileExists` a ogni lettura
   (una `stat` per riga su main thread, potenzialmente su volume di rete). Si calcola: sincrono in `init`
   (stesso costo di oggi), asincrono in `refreshAvailability()`, e si corregge da solo con `markUnavailable`
   quando il reader non trova il file.
3. **`recordForChapter` restituisce solo record disponibili** (firma invariata): ogni chiamante, presente e futuro,
   è onesto per default. Per mostrare "file mancante" c'è il nuovo `unavailableRecordForChapter`.
4. **`downloadedCount` conta solo i disponibili** (il badge dice "N scaricati"). Sidebar e tab Downloaded continuano
   a elencare *tutti* i record (sono la lista da cui si ricollega); il sottotitolo del tab separa i non disponibili.
5. **Il ricollegamento è solo una riscrittura del record**: stesso `id`, stessi `downloadedAt`/`coverUrl`, nuovi
   `outputPath`, `format`, `fileSizeBytes`, `pageCount` ricavati dal bersaglio. Non copia, non sposta, non cancella,
   non crea nulla sul disco. Il progresso (`ReadingProgressStore`, per `chapterId`) non si tocca: resta valido
   perché l'id non cambia.
6. **Validazione del bersaglio** (in un `Task.detached`, mai su main): esiste; cartella → `FolderChapterReader`
   (`.folder`); `.cbz`/`.zip` → `CBZReader.listImageEntries` (`.cbz`); `.pdf` → `PDFChapterReader.pageCount` (`.pdf`);
   altro → `unsupportedItem`; zero pagine o errore di parsing → `unreadable`; percorso già usato da **un altro**
   record → `alreadyLinked`. Nessun avviso se `pageCount` differisce dal vecchio: scansioni diverse hanno pagine
   diverse e l'utente ha scelto esplicitamente.
7. **Un solo punto d'ingresso UI** (`RelinkAction.run`), con l'errore su `YumeStore.downloadRelinkError` mostrato da
   un unico `.alert` in `MainSplitView`.
8. **Trigger di aggiornamento della disponibilità**: avvio, `didBecomeActive`, mount/unmount di volumi,
   comparsa del tab Downloaded, fallimento del reader. Niente timer.

## Commands you will need

| Purpose | Command | Expected on success |
|---|---|---|
| Compile check | `swift build --product Yume` | exit 0 |
| Nuovi test | `swift test --filter DownloadRelinkTests` | tutti verdi |
| Test esistente sui download | `swift test --filter PerformanceCachingTests/testDownloadManagerO1CountersAndLookup` | verde |
| Altre suite toccate | `swift test --filter LibrarySourceTests` e `swift test --filter ReaderCoreTests` | verdi |
| Lint file di localizzazione | `plutil -lint Sources/YumeCore/Resources/it.lproj/Localizable.strings Sources/YumeCore/Resources/it.lproj/Localizable.stringsdict Sources/YumeCore/Resources/en.lproj/Localizable.stringsdict` | tre `OK` |

Non esiste linter né formatter. Non lanciare mai `LiveExtensionSmokeTests` (toccano siti reali).

## Suggested executor toolkit

- `tdd`: i test del passo 3 nascono prima del cablaggio dei chiamanti (passi 4–6).
- `write-swift`: per isolamento `@MainActor`/`nonisolated static` e `Task.detached` con valori `Sendable`.

## Scope

**In scope** (gli unici file da modificare):

- `Sources/YumeCore/Models/DownloadModels.swift` (aggiungere `LocalDownloadRecord.relinked(to:)`)
- `Sources/YumeCore/Models/ReaderModels.swift` (rimuovere `ReaderChapterEntry.isDownloaded`, resta senza usi)
- `Sources/YumeCore/Services/DownloadManager.swift`
- `Sources/YumeCore/Services/DownloadRelink.swift` (**nuovo**)
- `Sources/YumeCore/Store/YumeStore.swift`
- `Sources/YumeCore/Resources/it.lproj/Localizable.strings`, `it.lproj/Localizable.stringsdict`, `en.lproj/Localizable.stringsdict`
- `Sources/YumeApp/Views/Components/RelinkAction.swift` (**nuovo**)
- `Sources/YumeApp/Views/DownloadsView.swift`
- `Sources/YumeApp/Views/MangaInspectorView.swift`
- `Sources/YumeApp/Views/MainSplitView.swift` (solo l'`.alert`)
- `Sources/YumeApp/Views/Reader/ReaderViewModel.swift`, `MangaReaderView.swift`, `ReaderScrubberView.swift` (solo helper + 3 siti)
- `Sources/YumeApp/YumeApp.swift` (solo i trigger di refresh)
- `Tests/YumeCoreTests/DownloadRelinkTests.swift` (**nuovo**)
- `AGENTS.md` (una frase nel flusso **Download**)
- `plans/README.md` (riga di stato)

**Out of scope** (non toccare, anche se sembrano collegati):

- `LibraryView.swift`, `CatalogGridView.swift`, `SidebarView.swift`: diventano onesti da soli tramite `downloadedCount`
  (sidebar volutamente invariata, decisione 4).
- `DownloadTaskRow` (`DownloadsView.swift:136-250`, bottone Finder dei task completati): i task sono in memoria, non
  record persistenti, e Finder gestisce con grazia un percorso assente.
- `ReadingProgressStore` e `ReaderModels.swift` oltre la rimozione di `isDownloaded`: il progresso non cambia.
- `LocalChapterReader.swift`, `CBZWriter.swift`, `PDFWriter.swift`: si riusano così come sono.
- Import in blocco, scansione del disco, "cerca i file spostati", ricollegamento di cartelle intere: fuori dal
  piano (ricollegamento solo per singolo capitolo, scelto dall'utente).
- Spostare, copiare, rinominare o cancellare i file dell'utente; scrivere qualsiasi cosa fuori da `downloads.json`.
- Auto-scadenza o pulizia automatica dei record non disponibili: li rimuove solo l'utente ("Remove from list").
- Ricollegamento dall'overlay di errore del reader (richiede di mutare `ReaderSession`): rimandato.
- Gestione di un `downloads.json` corrotto: oggi `loadLocalRecords` ritorna silenziosamente e il primo salvataggio
  successivo lo sovrascrive vuoto. È un difetto distinto, da segnalare, non da risolvere qui.
- Qualsiasi cambio al formato di `downloads.json` o a `LocalDownloadRecord` oltre il metodo `relinked(to:)`.

## Git workflow

- Branch: `advisor/002-relink-downloads`.
- **Non fare commit né push** a meno che l'operatore lo chieda (il maintainer committa da sé). Se ti viene chiesto:
  messaggi imperativi, frase iniziale maiuscola, senza prefisso, come in `git log`
  (es. "Keep downloads whose file is missing and let the user relink them").

## Steps

### Step 0: Drift check e baseline

Esegui il drift check in testa al file, poi
`swift test --filter PerformanceCachingTests/testDownloadManagerO1CountersAndLookup`.

**Verify**: il test passa **prima** di qualsiasi modifica. Se è rosso già alla baseline → STOP (riporta l'output).

### Step 1: Tipi del ricollegamento (nessun comportamento cambia ancora)

1. In `DownloadManager.swift` trasforma `private func fileSizeBytes(at:)` (riga 480) in
   `nonisolated static func fileSizeBytes(at url: URL) -> Int64` (stesso corpo; precedente nel file:
   `nonisolated private static func writeRecords`) e aggiorna l'unico chiamante (riga 419) in `Self.fileSizeBytes(at: outputURL)`.
2. In `DownloadModels.swift` aggiungi a `LocalDownloadRecord`:

```swift
/// Same chapter (same id, so reading progress carries over), new location.
func relinked(to candidate: DownloadRelinkCandidate) -> LocalDownloadRecord {
    LocalDownloadRecord(
        id: id, sourceKey: sourceKey, sourceName: sourceName, mangaTitle: mangaTitle,
        chapterName: chapterName, chapterUrl: chapterUrl,
        format: candidate.format, outputPath: candidate.url.path,
        fileSizeBytes: candidate.fileSizeBytes, pageCount: candidate.pageCount,
        downloadedAt: downloadedAt, coverUrl: coverUrl
    )
}
```

3. Crea `Sources/YumeCore/Services/DownloadRelink.swift` con (forma obiettivo):

```swift
import Foundation

public enum DownloadRelinkError: Error, Equatable, LocalizedError {
    case recordNotFound
    case targetNotFound(path: String)
    case unsupportedItem(name: String)
    case unreadable(name: String, reason: String)
    case alreadyLinked(chapterName: String)

    public var errorDescription: String? {
        switch self {
        case .recordNotFound: L10n.text("This chapter is no longer in the downloads list.")
        case .targetNotFound(let path): L10n.text("Nothing found at \(path).")
        case .unsupportedItem(let name): L10n.text("\(name) isn't a CBZ, a PDF, or a folder of images.")
        case .unreadable(let name, let reason): L10n.text("Couldn't read \(name): \(reason)")
        case .alreadyLinked(let chapterName): L10n.text("This file is already linked to \(chapterName).")
        }
    }
}

/// A file or folder the user picked, already checked and measured.
public struct DownloadRelinkCandidate: Sendable, Equatable {
    public let url: URL
    public let format: ExportFormat
    public let pageCount: Int
    public let fileSizeBytes: Int64
}

enum DownloadRelinkInspector {
    /// Only I/O, no manager state: runs in a detached task.
    static func inspect(_ url: URL) throws -> DownloadRelinkCandidate {
        // standardizedFileURL; exists? (isDirectory) else throw .targetNotFound
        // directory  -> .folder, FolderChapterReader.listImageURLs(at:).count
        // cbz / zip  -> .cbz,    CBZReader.listImageEntries(at:).count
        // pdf        -> .pdf,    PDFChapterReader.pageCount(at:)
        // other ext  -> throw DownloadRelinkError.unsupportedItem(name:)
        // reader errors -> .unreadable(name:, reason: error.localizedDescription)
        // pageCount == 0 -> .unreadable(name:, reason: ChapterReaderError.noReadablePages.localizedDescription)
        // size: DownloadManager.fileSizeBytes(at: url)
    }
}
```

Nota: `throw` con enum nello stile `throw DownloadRelinkError.unsupportedItem(name:)` (con `throws` semplice
non vale `throw .caso`). Estensione `pathExtension.lowercased()`.

**Verify**: `swift build --product Yume` → exit 0 (le chiavi L10n mancano ancora: ok, ricadono sulla chiave inglese).

### Step 2: Stato di disponibilità in `DownloadManager`

Tutte le modifiche in `DownloadManager.swift`:

1. Dichiara `public private(set) var unavailableRecordIds: Set<String> = []` accanto a `localRecords`.
   **Senza `didSet`**: la ricostruzione degli indici è esplicita (evita ricorsione).
2. `public func isAvailable(_ record: LocalDownloadRecord) -> Bool { !unavailableRecordIds.contains(record.id) }`.
3. `recordForChapter` → restituisce `nil` se l'id è in `unavailableRecordIds`. Aggiungi
   `unavailableRecordForChapter(sourceKey:chapterUrl:)` (solo se l'id **è** in `unavailableRecordIds`).
   Commento di una riga sul perché: i chiamanti non devono poter trattare un file mancante come leggibile.
4. `rebuildRecordsIndex()` (156–166): `counts` incrementa solo se `!unavailableRecordIds.contains(rec.id)`; in coda,
   se `!unavailableRecordIds.isSubset(of: byId.keys)` riassegna `unavailableRecordIds` all'intersezione
   (id rimossi da `removeLocalRecord` non devono restare nel set; la guardia evita notifiche `@Observable` inutili).
5. `loadLocalRecords()` (579–586): **non filtrare più**. Prima calcola
   `unavailableRecordIds = Set(decoded.filter { !FileManager.default.fileExists(atPath: $0.outputPath) }.map(\.id))`,
   poi `localRecords = decoded` (così l'indice vede già il set). Mantieni il ritorno anticipato sul decode fallito
   com'è (fuori scope).
6. `executeDownload`, completamento (434–436): prima di `localRecords.removeAll`/`insert` aggiungi
   `unavailableRecordIds.remove(record.id)` (un re-download di un capitolo con record mancante lo rende di nuovo disponibile,
   stesso id, il vecchio record viene rimpiazzato come oggi).
7. Aggiungi:

```swift
public func markUnavailable(recordId: String) {
    guard recordsById[recordId] != nil, !unavailableRecordIds.contains(recordId) else { return }
    unavailableRecordIds.insert(recordId)
    rebuildRecordsIndex()
}

/// Off the main actor the stat calls; applies only ids whose path did not change meanwhile
/// (a relink or a re-download during the scan wins).
public func refreshAvailability() async {
    let snapshot = localRecords.map { ($0.id, $0.outputPath) }
    let missing = await Task.detached(priority: .utility) {
        snapshot.filter { !FileManager.default.fileExists(atPath: $0.1) }
    }.value
    let stillMissing = Set(missing.compactMap { recordsById[$0.0]?.outputPath == $0.1 ? $0.0 : nil })
    guard stillMissing != unavailableRecordIds else { return }
    unavailableRecordIds = stillMissing
    rebuildRecordsIndex()
}

public func relink(recordId: String, to url: URL) async throws {
    guard recordsById[recordId] != nil else { throw DownloadRelinkError.recordNotFound }
    let candidate = try await Task.detached(priority: .userInitiated) {
        try DownloadRelinkInspector.inspect(url)
    }.value
    // The list may have changed while the file was being read.
    guard let index = localRecords.firstIndex(where: { $0.id == recordId }) else { throw DownloadRelinkError.recordNotFound }
    let target = candidate.url.standardizedFileURL.path
    // shortcut: compares standardized paths only, so two symlink aliases of one file are not detected; upgrade if aliases ever matter.
    if let other = localRecords.first(where: { $0.id != recordId && URL(fileURLWithPath: $0.outputPath).standardizedFileURL.path == target }) {
        throw DownloadRelinkError.alreadyLinked(chapterName: other.chapterName)
    }
    unavailableRecordIds.remove(recordId)
    localRecords[index] = localRecords[index].relinked(to: candidate)
    saveLocalRecords()
}
```

(`localRecords[index] = …` scatta `didSet` → `rebuildRecordsIndex()`. L'`unavailableRecordIds.remove` va **prima**.)
`removeLocalRecord` non cambia (il set si ripulisce nel punto 4). Non toccare il `trashItem` con `try?`.

**Verify**: `swift build --product Yume` → exit 0; poi
`swift test --filter PerformanceCachingTests/testDownloadManagerO1CountersAndLookup` → verde (il file di prova esiste, quindi disponibile).

### Step 3: Test del nucleo (scrivili ora, devono diventare verdi qui)

Crea `Tests/YumeCoreTests/DownloadRelinkTests.swift` (vedi "Test plan"). Fai girare solo i test 1–4 (i test 5 attendono il passo 4).

**Verify**: `swift test --filter DownloadRelinkTests` → i test 1–4 passano. Controlla anche che il test 1
**fallirebbe** sul vecchio `loadLocalRecords` (rimetti temporaneamente il `filter` e osserva il rosso, poi ripristina).

### Step 4: Chiamanti nel core e nel reader

1. `YumeStore.swift:952-956` e `:973-976`: sostituisci `FileManager.default.fileExists(atPath: $0.outputPath)`
   con `downloadManager.isAvailable($0)` (lascia il `|| $0.id == record.id`).
2. `YumeStore.swift:1010-1014`: nel ramo `guard … else` chiama
   `downloadManager.markUnavailable(recordId: record.id)` **prima** del `throw ChapterReaderError.fileNotFound`.
3. `YumeStore.swift`, dopo `enqueueChapters` (riga ~766):

```swift
public var downloadRelinkError: String?   // vicino a extensionActionError (riga 71)

public func relinkDownload(_ record: LocalDownloadRecord, to url: URL) async {
    do {
        try await downloadManager.relink(recordId: record.id, to: url)
        downloadRelinkError = nil
    } catch {
        downloadRelinkError = error.localizedDescription
    }
}
```

4. `ReaderViewModel.swift`: helper
   `func isAvailableOffline(_ entry: ReaderChapterEntry) -> Bool { entry.localRecord.map(store.downloadManager.isAvailable) ?? false }`.
   Usalo in `MangaReaderView.swift:129` (`viewModel.currentChapter.map(viewModel.isAvailableOffline) == true`),
   `:382` (`viewModel.isAvailableOffline(entry)`), `ReaderScrubberView.swift:97` (come la 129).
   Poi rimuovi `ReaderChapterEntry.isDownloaded` (`ReaderModels.swift:127`): non ha più usi.

**Verify**: `swift build --product Yume` → exit 0; `grep -rn "\.isDownloaded" Sources` → nessun risultato;
`grep -rn 'fileExists(atPath: \$0.outputPath)' Sources` → nessun risultato;
`swift test --filter DownloadRelinkTests` → tutti e 5 i test verdi.

### Step 5: UI — azione condivisa, alert, tab Downloaded

1. **`Sources/YumeApp/Views/Components/RelinkAction.swift`** (nuovo): `@MainActor enum RelinkAction { static func run(_ record: LocalDownloadRecord, store: YumeStore) }`.
   Costruisce un `NSOpenPanel` come `DownloadFolderButton.chooseFolder()`: `canChooseFiles = true`,
   `canChooseDirectories = true`, `allowsMultipleSelection = false`, `canCreateDirectories = false`,
   `prompt = L10n.text("Relink")`, `message = L10n.text("Choose the file or folder for \(record.chapterName)")`,
   `directoryURL` = cartella contenitore del vecchio `outputPath` se esiste, altrimenti `store.downloadManager.destinationURL`.
   Nessun `allowedContentTypes` (la validazione dà l'errore giusto). Se `runModal() == .OK` →
   `Task { await store.relinkDownload(record, to: url) }`.
2. **`MainSplitView.swift`**: sul `ZStack` radice, dopo gli `.onChange`, un unico
   `.alert(L10n.text("Couldn't relink the chapter"), isPresented: Binding(get: { store.downloadRelinkError != nil }, set: { if !$0 { store.downloadRelinkError = nil } })) { } message: { Text(store.downloadRelinkError ?? "") }`
   (azioni vuote = bottone OK di sistema).
3. **`DownloadsView.swift`**:
   - `.task { await dm.refreshAvailability() }` sul `body` di `DownloadsView` (si rilancia a ogni comparsa del tab).
   - `subtitle` (108–111): `.downloaded` mostra capitoli e byte dei soli **disponibili**
     (`dm.localRecords.filter(dm.isAvailable)`), e se `dm.unavailableRecordIds.count > 0` aggiunge `· \(n) unavailable`
     (chiave plurale, vedi passo 7).
   - `DownloadedSeries` (252–261): sostituisci `formattedSize` calcolato con due campi memorizzati, `availableBytes: Int64`
     e `unavailableCount: Int`, valorizzati in `series` (272–276); `formattedSize` usa `availableBytes`.
   - `seriesCard` (317–341): se `item.unavailableCount > 0`, overlay in alto a destra sulla copertina con
     `CoverBadge(systemImage: "exclamationmark.triangle.fill", tint: .orange, label: L10n.text("\(item.unavailableCount) unavailable"))`
     (stesso uso di `LibraryView.swift:345-352`).
   - `fileActions` (361–375): "Show in Finder" e "Move to Trash…" operano solo sui record disponibili
     (`records.filter(dm.isAvailable)`; `.disabled` se vuoto; `pendingTrash` riceve solo i disponibili). "Remove from list"
     resta su tutti.
   - Menu contestuale del capitolo (346–355): se non disponibile → `Button(L10n.text("Relink file…")) { RelinkAction.run(record, store: store) }`
     in testa, e "Read in Yume" / "Open with default app" con `.disabled(true)`.
   - `DownloadedChapterRow` (409–473): `let available = store.downloadManager.isAvailable(record)`. Se non disponibile:
     icona `exclamationmark.triangle.fill` arancione; nella riga dettagli, al posto di pagine/dimensione, `Text(L10n.text("File missing"))`
     arancione; `.help(record.outputPath)` sulla riga (mostra l'ultimo percorso noto); al posto di "Read now" un bottone
     `Button(L10n.text("Relink file…"))` `.buttonStyle(.bordered)` `.controlSize(.small)`; il doppio click
     (`onTapGesture(count: 2)`) apre il reader **solo se** disponibile.

**Verify**: `swift build --product Yume` → exit 0.

### Step 6: UI — inspector

`MangaInspectorView.swift`:

- `chapterRow` (581–629): `let missingRecord = store.downloadManager.unavailableRecordForChapter(sourceKey: manga.sourceKey, chapterUrl: chapter.url)`;
  passalo a `chapterActionView` come nuovo parametro.
- `chapterActionView` (631–699): dopo `else if let record { completedBadge(…) }` aggiungi
  `else if let missingRecord { relinkBadge(missingRecord) }` **prima** del bottone di download. `relinkBadge` è un `Button`
  `.buttonStyle(.plain)` con `Label(L10n.text("File missing"), systemImage: "exclamationmark.triangle.fill")`,
  stesso stile capsula di `completedBadge` (701–716) ma `.orange`, `.help(L10n.text("Relink file…"))`, azione `RelinkAction.run`.
  (Riscaricare resta possibile dal menu contestuale: `isDownloaded` ora è falso per i record mancanti.)
- `chapterMenu` (523–538): con un solo capitolo selezionato e `unavailableRecordForChapter != nil`, aggiungi
  `Button(L10n.text("Relink file…")) { RelinkAction.run(missing, store: store) }` dopo "Read chapter". Il ramo "Show in Finder"
  esistente (528–532) resta invariato: `recordForChapter` ora è `nil` per i mancanti.
- `isDownloaded` (728–731), `downloadMenu` (236), `downloadAndMarkButtons` (542): **nessuna modifica**, diventano oneste
  tramite `recordForChapter`.

**Verify**: `swift build --product Yume` → exit 0.

### Step 7: Trigger di refresh, localizzazione, documentazione

1. `YumeApp.swift:42-46`: accanto al `.onReceive(willTerminate…)` aggiungi tre `.onReceive` che chiamano
   `Task { await store.downloadManager.refreshAvailability() }`: `NSApplication.didBecomeActiveNotification` e, sul
   centro **di NSWorkspace** (`NSWorkspace.shared.notificationCenter.publisher(for:)`),
   `NSWorkspace.didMountNotification` e `NSWorkspace.didUnmountNotification`.
2. **`it.lproj/Localizable.strings`** (ordine alfabetico come nel file, apostrofi diritti):

| Chiave | Italiano |
|---|---|
| `Relink file…` | `Ricollega file…` |
| `Relink` | `Ricollega` |
| `File missing` | `File mancante` |
| `Choose the file or folder for %@` | `Scegli il file o la cartella per %@` |
| `Couldn't relink the chapter` | `Impossibile ricollegare il capitolo` |
| `Nothing found at %@.` | `Nessun elemento trovato in %@.` |
| `%@ isn't a CBZ, a PDF, or a folder of images.` | `%@ non è un CBZ, un PDF o una cartella di immagini.` |
| `Couldn't read %@: %@` | `Impossibile leggere %@: %@` |
| `This file is already linked to %@.` | `Questo file è già collegato a %@.` |
| `This chapter is no longer in the downloads list.` | `Questo capitolo non è più nell'elenco dei download.` |

3. **Plurale `%lld unavailable`** in `it.lproj/Localizable.stringsdict` (`one` → `%lld non disponibile`, `other` → `%lld non disponibili`)
   e in `en.lproj/Localizable.stringsdict` (`one`/`other` → `%lld unavailable`): copia il blocco `%lld chapters`
   (stesso `NSStringPluralRuleType`, `lld`).
4. `AGENTS.md`, voce **Download** (sezione "Flows"): una frase, "A record whose file is missing stays in `downloads.json`
   as unavailable (`DownloadManager.unavailableRecordIds`); `recordForChapter` returns only available records and
   `relink(recordId:to:)` re-points one record to a user-chosen CBZ, PDF or folder, keeping its id and reading progress."

**Verify**:
`plutil -lint Sources/YumeCore/Resources/it.lproj/Localizable.strings Sources/YumeCore/Resources/it.lproj/Localizable.stringsdict Sources/YumeCore/Resources/en.lproj/Localizable.stringsdict` → tre `OK`;
`for k in 'Relink file…' 'File missing' 'Couldn'"'"'t relink the chapter' 'Nothing found at %@.'; do grep -cF "\"$k\" =" Sources/YumeCore/Resources/it.lproj/Localizable.strings; done` → quattro `1`
(estendi il giro alle altre sei chiavi della tabella);
`grep -c "<key>%lld unavailable</key>" Sources/YumeCore/Resources/it.lproj/Localizable.stringsdict Sources/YumeCore/Resources/en.lproj/Localizable.stringsdict` → `1` per file;
`swift build --product Yume` → exit 0.

### Step 8: QA grafica su copia isolata, solo dati sintetici

**Mai** `rsync` della libreria reale, mai impostare cartelle di download reali, **mai confermare "Move to Trash"**.
Non cambiare preferenze: `UserDefaults` può essere condiviso con l'app installata. La prova non richiede cataloghi pubblici né estensioni.

```bash
QA=$(mktemp -d "${TMPDIR:-/tmp}/yume-qa-relink.XXXXXX") || exit 1
mkdir -p "$QA/home/Library/Application Support/Yume" "$QA/a" "$QA/b/cap3" "$QA/src"
printf '%s\n' '{"repositories":[]}' > "$QA/home/Library/Application Support/Yume/repositories.json"
printf 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==' | base64 -D > "$QA/p.png"
file "$QA/p.png"     # atteso: PNG image data, 1 x 1
for n in 001 002 003; do cp "$QA/p.png" "$QA/src/$n.png"; cp "$QA/p.png" "$QA/b/cap3/$n.png"; done
(cd "$QA/src" && zip -q "$QA/a/Capitolo_1.cbz" 001.png 002.png 003.png && zip -q "$QA/b/Capitolo_2.cbz" 001.png 002.png 003.png)
cat > "$QA/home/Library/Application Support/Yume/downloads.json" <<EOF
[
 {"id":"qa::c1","sourceKey":"qa","sourceName":"QA","mangaTitle":"Serie QA","chapterName":"Capitolo 1","chapterUrl":"c1","format":"cbz","outputPath":"$QA/a/Capitolo_1.cbz","fileSizeBytes":100,"pageCount":3,"downloadedAt":800000000},
 {"id":"qa::c2","sourceKey":"qa","sourceName":"QA","mangaTitle":"Serie QA","chapterName":"Capitolo 2","chapterUrl":"c2","format":"cbz","outputPath":"$QA/gone/Capitolo_2.cbz","fileSizeBytes":100,"pageCount":3,"downloadedAt":800000000},
 {"id":"qa::c3","sourceKey":"qa","sourceName":"QA","mangaTitle":"Serie QA","chapterName":"Capitolo 3","chapterUrl":"c3","format":"cbz","outputPath":"$QA/gone/Capitolo_3.cbz","fileSizeBytes":100,"pageCount":3,"downloadedAt":800000000}
]
EOF
echo hi > "$QA/b/note.txt"; mkdir "$QA/b/vuota"
YUME_BUILD_DIR="$QA/build" ./scripts/build-app.sh --debug
CFFIXED_USER_HOME="$QA/home" "$QA/build/Yume.app/Contents/MacOS/Yume" -yume.didBootstrapStarterExtensions YES
```

Sequenza (finestra 980×620 e poi larga; screenshot a ogni punto):

1. Sidebar → Downloads → tab **Downloaded**: sottotitolo "1 chapter · … · 2 unavailable"; la card "Serie QA" ha il badge arancione "2 unavailable".
2. Apri la serie: Capitolo 1 ha "Read now"; Capitoli 2 e 3 mostrano "File missing" e "Relink file…", nessun "Read now"; il tooltip della riga mostra l'ultimo percorso.
3. Prima annota `cksum "$QA/b/Capitolo_2.cbz"`. Capitolo 2 → Relink file… → scegli `$QA/b/Capitolo_2.cbz`: la riga diventa normale. "Read now", vai a pagina 2, Esc.
4. ⌘Q. Verifica: `jq length "$QA/home/Library/Application Support/Yume/downloads.json"` → `3`, e il percorso di `qa::c2` è `$QA/b/Capitolo_2.cbz`;
   `cksum "$QA/b/Capitolo_2.cbz"` identico a prima del relink (nessun file toccato).
5. `mv "$QA/b/Capitolo_2.cbz" "$QA/b/spostato.cbz"`, rilancia l'app: Capitolo 2 è di nuovo "File missing" **e** `jq length` dopo un altro ⌘Q è ancora `3` (regressione del difetto originale).
6. Relink Capitolo 2 → `spostato.cbz`: la riga mostra "Page 2 of 3" (stesso id, progresso conservato).
7. Capitolo 3 → Relink → `$QA/b/note.txt` → alert "…isn't a CBZ, a PDF, or a folder of images."; → `$QA/b/vuota` → alert "Couldn't read vuota: …"; → `$QA/a/Capitolo_1.cbz` → alert "…already linked to Capitolo 1."; → `$QA/b/cap3` (cartella) → riuscito, formato Folder, "Read now" apre il reader.
8. Con Yume aperto sul tab Downloaded, passa al Terminale, rinomina un file collegato (es. `mv "$QA/b/cap3" "$QA/b/cap3-old"`), poi torna a Yume: dopo l'attivazione la riga corrispondente passa a "File missing" (trigger `didBecomeActive`), senza riavviare.

Pulizia: chiudi la copia QA e sposta nel Cestino solo la directory `$QA` creata per questa prova.

[INFERENCE] Non verificato in questa sessione: che `NSOpenPanel` con `canChooseFiles` e `canChooseDirectories` entrambi attivi
permetta di selezionare sia un `.cbz` sia una cartella; il punto 7 lo conferma. Se non è così → STOP.

**Verify**: tutti gli otto punti producono il risultato descritto; `git status --short` non mostra file fuori dallo scope.

### Step 9: Gate finali

Esegui, nell'ordine: `swift build --product Yume`, `swift test --filter DownloadRelinkTests`,
`swift test --filter LibrarySourceTests`, `swift test --filter ReaderCoreTests`,
`swift test --filter PerformanceCachingTests`.

**Verify**: tutti exit 0.

## Test plan

Nuovo `Tests/YumeCoreTests/DownloadRelinkTests.swift`, Swift Testing, `@MainActor struct DownloadRelinkTests`, con
`let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)` creata nel test e rimossa
in `defer`, struttura come `LibrarySourceTests.swift`. Ogni test usa `DownloadManager(baseDirectory: directory)` (non tocca
`UserDefaults.standard` in scrittura). Per scrivere `downloads.json` di partenza codifica `[LocalDownloadRecord]` con
`JSONEncoder()` di default (come `PerformanceCachingTests.swift:200-237`). Fixture CBZ: `CBZWriter.write(pages:metadata:to:)`
con `DownloadedPagePayload(index:fileExtension:data:)` (byte PNG qualsiasi: `listImageEntries` non decodifica).
Per il PDF servono byte PNG decodificabili da `NSImage(data:)` (`PDFWriter` scarta le immagini non valide): usa la stessa
costante base64 del passo 8; se non decodifica, genera il PNG come in `ReaderCoreTests.makeSolidPNGData`.
Per i test su `YumeStore` copia `makeStore` di `LibrarySourceTests.swift:88-101` (cache dei metadati su disco, nessuno script
di fonte) e `MangaMatchingTests.manga("Berserk", source: "src")`.

1. **`unavailableRecordsSurviveFlushAndRestart`** — seed di un record con file inesistente + uno con file esistente.
   Atteso: `localRecords.count == 2`; il mancante ha `isAvailable == false`, `recordForChapter == nil`,
   `unavailableRecordForChapter != nil`, `downloadedCount` conta 1; dopo `flushSync()` un **nuovo** `DownloadManager` ha ancora 2 record.
   Poi crea il file mancante, `await refreshAvailability()` → disponibile, `downloadedCount == 2` (disco rimontato).
   Poi cancella un file disponibile, `await refreshAvailability()` → diventa non disponibile. *(Fallisce sul codice attuale:
   il record sparisce al primo caricamento.)*
2. **`relinkKeepsIdentityAndProgress`** — record mancante + `ReadingProgressStore(baseDirectory:)` con
   `saveProgress(chapterId: "src::ch1", …, pageIndex: 1, totalPages: 3)` e un segnalibro. CBZ valido a 2 pagine altrove.
   `try await dm.relink(recordId: "src::ch1", to: cbz)`. Atteso: stesso `id`, `outputPath` nuovo, `format == .cbz`, `pageCount == 2`,
   `fileSizeBytes` > 0, `downloadedAt` e `coverUrl` invariati, `isAvailable`, `recordForChapter` non nil; il progresso
   (`lastPageIndex`, `bookmarkedPages`) è identico; il contenuto del file bersaglio è byte-identico e la directory non contiene
   file nuovi (nessun I/O sul disco dell'utente); dopo `flushSync()` un nuovo manager legge il percorso nuovo.
3. **`relinkAcceptsFoldersAndPDFs`** — cartella con `002.png`,`001.png` → `.folder`, `pageCount == 2`; PDF scritto con `PDFWriter`
   → `.pdf`, `pageCount` corretto; l'estensione `.zip` di un CBZ valido → `.cbz`.
4. **`relinkRejectsInvalidTargetsAndChangesNothing`** — con `await #expect(throws: DownloadRelinkError.…)`:
   percorso inesistente → `.targetNotFound`; `notes.txt` → `.unsupportedItem(name: "notes.txt")`; `.cbz` con byte casuali →
   `.unreadable`; cartella vuota → `.unreadable`; file già collegato al record B → `.alreadyLinked(chapterName: B.chapterName)`;
   id sconosciuto → `.recordNotFound`. Dopo ogni errore il record resta con lo stesso `outputPath` e resta non disponibile.
5. **`readerNeverTreatsAnUnavailableRecordAsReadable`** — `YumeStore` con due record della stessa serie (uno disponibile, uno no):
   `openChapterInReader(chapterMancante, manga:, allChapters: [entrambi])` → `activeReaderSession?.chapters` ha `localRecord == nil`
   per il mancante e non nil per l'altro; `openLocalRecordInReader(disponibile)` → la sessione contiene solo il capitolo disponibile.
   Poi record inizialmente disponibile il cui file viene cancellato: `try await store.loadReaderPages(for: entry)` lancia
   `ChapterReaderError.fileNotFound` **e** `downloadManager.isAvailable(record) == false` subito dopo (auto-correzione).

Più il test esistente `testDownloadManagerO1CountersAndLookup`, che deve restare verde senza modifiche.
Non testare le viste né `RelinkAction` (nessun target di UI test: coperto dal passo 8).

## Done criteria

Tutti devono valere:

- [ ] `swift build --product Yume` esce 0
- [ ] `swift test --filter DownloadRelinkTests` esce 0 (almeno i 5 test sopra)
- [ ] `swift test --filter PerformanceCachingTests/testDownloadManagerO1CountersAndLookup`, `LibrarySourceTests`, `ReaderCoreTests` verdi
- [ ] `grep -rn 'fileExists(atPath: \$0.outputPath)' Sources` → nessun risultato
- [ ] `grep -rn "\.isDownloaded" Sources` → nessun risultato
- [ ] `grep -n "decoded.filter" Sources/YumeCore/Services/DownloadManager.swift` → solo la riga che calcola `unavailableRecordIds`, mai `localRecords = decoded.filter`
- [ ] `plutil -lint` sui tre file di localizzazione → `OK` ×3; le 10 chiavi della tabella e `%lld unavailable` presenti
- [ ] Passo 8 eseguito sui dati sintetici: punti 1–8 confermati, `jq length` = 3 dopo ogni chiusura
- [ ] `git status --short` mostra solo file dell'elenco "In scope"; nessun file creato fuori dal repo se non sotto `/tmp` (poi spostato nel Cestino)
- [ ] Riga di `plans/README.md` aggiornata

## STOP conditions

Fermati e riferisci (senza improvvisare) se:

- gli estratti di "Current state" non coincidono col codice (deriva), o la baseline del passo 0 è rossa;
- `downloads.json` risulta scritto da un punto diverso da `DownloadManager.writeRecords` (qui verificato: è l'unico);
- serve cambiare lo schema di `LocalDownloadRecord` (nuovi campi, chiavi custom) o la sua semantica Codable;
- `@Observable` + `nonisolated static func fileSizeBytes` o `Task.detached` con `Sendable` non compilano dopo due tentativi ragionevoli;
- il passo 8 mostra che `NSOpenPanel` non permette di scegliere sia file `.cbz` sia cartelle;
- la QA richiederebbe dati reali dell'utente, un `rsync` della libreria reale o confermare "Move to Trash";
- un passo richiede di modificare un file fuori scope (in particolare `LibraryView`, `CatalogGridView`, `SidebarView`, `ReadingProgressStore`);
- compare un secondo scrittore di `unavailableRecordIds` o un `didSet` su di esso (rischio di ricorsione con `rebuildRecordsIndex`).

## Maintenance notes

- Ogni nuovo chiamante deve chiedere `recordForChapter`/`isAvailable`, mai `localRecords.first { … }` + `fileExists` ad hoc: la
  disponibilità ha un'unica fonte (`unavailableRecordIds`). Un nuovo store che dipende dai record deve poter tollerare record non disponibili.
- Il set si aggiorna a: `init` (sincrono, stesso costo di prima su volumi lenti), `refreshAvailability()` (attivazione app, mount/unmount,
  comparsa del tab), `markUnavailable` (reader). Se in futuro si aggiunge un watcher del filesystem, deve solo chiamare `refreshAvailability()`.
- Revisione: controlla che `relink` mantenga `unavailableRecordIds.remove` **prima** della mutazione di `localRecords`, che l'unica mutazione
  su disco sia `downloads.json`, e che `refreshAvailability` scarti gli id il cui percorso è cambiato durante la scansione.
- Rischio accettato: dopo un ricollegamento "Move to Trash…" sposta nel Cestino il file **scelto dall'utente**, ovunque sia, con la
  conferma esistente (che mostra solo il numero di capitoli). Valuta un testo più esplicito se si osservano sorprese.
- Rischio accettato: sotto TCC (Scrivania, Documenti, volumi rimovibili) un accesso negato può apparire come file mancante
  [INFERENCE: comportamento non verificato]; il pannello di scelta concede l'accesso al bersaglio.
- I record non disponibili si accumulano finché l'utente non usa "Remove from list": scelta deliberata (mai cancellare dati dell'utente da soli).
- `pageCount` può cambiare dopo il ricollegamento; `ReadingProgressStore.saveProgress` mantiene `max(totalPages, esistente)`, quindi
  "Page x of N" può mostrare un N vecchio finché non si legge fino in fondo. Il reader già riparte da pagina 0 se `lastPageIndex >= pages.count`
  (`ReaderViewModel.swift:271-277`). Non corretto qui.
- Rimandati: ricollegamento dall'overlay di errore del reader; "cerca nella cartella" per più capitoli; gestione di `downloads.json` corrotto.
