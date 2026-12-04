# Plan 003: La coda download sopravvive al riavvio, a granularità di capitolo, senza byte parziali

> **Istruzioni per l'esecutore**: segui il piano passo per passo. Esegui ogni
> comando di verifica e controlla il risultato atteso prima di passare al passo
> successivo. Se si verifica una condizione della sezione "STOP conditions",
> fermati e riferisci: non improvvisare. A lavoro finito aggiorna la riga di
> questo piano in `plans/README.md`, a meno che un revisore ti abbia dispatchato
> dicendo che l'indice lo gestisce lui.
>
> **Drift check (da eseguire per primo)**:
> `git diff --stat ec176c8..HEAD -- Sources/YumeCore/Services/DownloadManager.swift Sources/YumeCore/Models/DownloadModels.swift Sources/YumeCore/Store/YumeStore.swift Sources/YumeApp/Views/DownloadsView.swift Tests/YumeCoreTests AGENTS.md README.md`
> Se un file in scope è cambiato dopo il commit del piano, confronta gli estratti
> di "Current state" con il codice vivo prima di procedere; se non coincidono è
> una STOP condition. Altri piani in `plans/` possono toccare `YumeStore.startup()`
> o `DownloadManager`: in quel caso riconcilia a mano, non sovrascrivere.

## Status

- **Priority**: P2
- **Effort**: M
- **Risk**: MED (tocca il cuore dei download, sposta file su disco, cambia due firme pubbliche di `DownloadManager`)
- **Depends on**: none
- **Category**: direction
- **Planned at**: commit `ec176c8`, 2026-12-04
- **Stato**: TODO

## Why this matters

La coda di `DownloadManager` vive solo in memoria (`tasks`, `DownloadManager.swift:7-9`): chiudere l'app, un crash o
un aggiornamento Sparkle cancellano ogni capitolo accodato, in pausa o in corso, e l'utente deve riselezionare tutto
(con "Download all" su una serie da 1100 capitoli è un danno reale). Persistono solo i record dei capitoli *finiti*
(`downloads.json`). Dopo questo piano la coda viene ripristinata al lancio **per capitolo intero**: un capitolo interrotto
riparte dalla prima pagina (nessun byte parziale viene salvato né riusato), pausa manuale e pausa globale restano rispettate,
un capitolo già completato non viene mai riscaricato, e il file finale non è mai né parziale né sovrascritto per sbaglio.
Il ripristino riavvia **solo** ciò che l'utente aveva già accodato: nessun prefetch o download automatico di capitoli nuovi.

## Decisioni già prese (non rimetterle in discussione senza motivo)

| # | Decisione | Motivo |
|---|-----------|--------|
| D1 | File separato `download_queue.json` accanto a `downloads.json`, forma `{ "isGloballyPaused": Bool, "tasks": [DownloadTaskItem] }` | `downloads.json` è un array nudo di `LocalDownloadRecord`: cambiarne la forma farebbe perdere i record a chi torna a una versione precedente. Stessa cartella, stesso `ioQueue`, stesso `flushSync()` (già chiamato in `YumeApp.swift:45`). |
| D2 | Si persistono `queued`, `fetchingPages`, `downloading`, `packaging`, `paused`, `failed(msg)`. **Mai** `completed`, mai `pagesDone`/`totalPages`/`bytesPerSecond`/`totalBytesDownloaded`/`outputPath` | "Nessun byte parziale": le pagine scaricate esistono solo in RAM (`payloads`, `DownloadManager.swift:339`) e al riavvio si ricomincia dal capitolo intero. Il capitolo completato è già coperto dal record in `downloads.json`. |
| D3 | Al ripristino: `queued`/`fetchingPages`/`downloading`/`packaging` → `.queued`; `paused` → `.paused`; `failed` → `.failed` (resta visibile con Retry); `completed` → scartato; task con record vivo (stesso id, stesso formato, file esistente) → scartato | Un'interruzione riparte da zero; la pausa manuale è una scelta dell'utente; un crash tra la scrittura del record e l'aggiornamento della coda non deve riscaricare. |
| D4 | `isGloballyPaused` viene persistito; al ripristino vale `file.isGloballyPaused && activeCount > 0` | Senza persistenza un riavvio con "Pausa tutto" attivo riavvierebbe da solo i download. La condizione `activeCount > 0` evita un flag "orfano": il pulsante "Pausa/Riprendi tutto" è disabilitato quando `activeCount == 0` (`DownloadsView.swift:67`) e `enqueue` non partirebbe mai. |
| D5 | `DownloadManager.runtimeProvider` diventa **una** proprietà pubblica impostata una volta da `YumeStore.init`; spariscono i parametri closure di `enqueue(...)` e `retry(taskId:)` | Oggi il provider arriva solo con `enqueue`/`retry` (`DownloadManager.swift:177,232-234`): dopo un riavvio `pumpQueue()` esce subito su `guard ... let runtimeProvider` (riga 286) e la coda ripristinata non partirebbe mai. Una sola sorgente di verità, nessuno shim (cutover pulito). |
| D6 | La coda ripristinata parte da `YumeStore.startup()` con `downloadManager.startRestoredQueue()`, **prima** di `await syncRepositories()` | Le estensioni installate sono caricate sincrone in `YumeStore.init` (`YumeStore.swift:121`), quindi i runtime sono già disponibili; la sync di rete può durare decine di secondi. Non in `init`: i test costruiscono `YumeStore` di continuo e non devono avviare download. |
| D7 | `author` entra nel `DownloadTaskItem` (campo persistito) e `pumpQueue()` non prende più `author` | Bug esistente che il ripristino renderebbe sistematico: `pumpQueue(author:)` riceve l'autore solo da `enqueue`; ogni pump successivo (`defer` di `executeDownload`, `pause`, `resume`, `retry`, `cancel`) usa `""`, quindi i capitoli oltre il batch iniziale (`maxConcurrentDownloads`, default 2) escono con `Writer` vuoto in `ComicInfo.xml`. Un task ripristinato non ha più l'autore della chiamata originale. |
| D8 | `enqueue` salta i capitoli con record vivo dello stesso formato (`hasLiveRecord`) | Oggi "Latest 5" e "Download all" (`MangaInspectorView.swift:240,247`) passano capitoli già scaricati: dopo un riavvio (o dopo "Clear completed") `tasks` è vuoto e il capitolo viene riscaricato e sovrascritto. Il menu "Unread" e il menu contestuale filtrano già con `isDownloaded`; la guardia centralizzata copre il resto. Formato diverso = artefatto diverso, resta permesso. |
| D9 | Output sicuro in due mosse: i writer scrivono in un file/cartella di staging `.yume-part-<UUID>` **nella stessa cartella serie**, poi `moveItem` verso il primo nome libero (`Capitolo 1.cbz`, `Capitolo 1 (2).cbz`, …). Un file esistente non viene **mai** sovrascritto | CBZ è già atomico (`CBZWriter.swift:131`, `.atomic`) ma PDF no (`PDFWriter.swift:44`, `pdf.write(to:)`) e la cartella nemmeno (`DownloadManager.swift:410-416`): un kill a metà lascia un file parziale al percorso finale, e un nuovo tentativo lo sovrascrive. Lo staging nella stessa cartella garantisce stesso volume (rename atomico) senza dipendere da API di temp dir. I writer **non cambiano**. |
| D10 | Il nome è "occupato" se il file esiste su disco **oppure** se un record con altro id punta a quel percorso | Due capitoli con lo stesso nome sanificato nella stessa serie (stesso titolo su due sorgenti, nomi duplicati di scanlator diversi, `Ch: 1` e `Ch? 1` → `Ch_ 1`) oggi si sovrascrivono in silenzio e i due record puntano allo stesso file (il "Move to Trash" di uno cancella l'altro). Un file orfano (es. "Remove from list" senza cestino, `DownloadsView.swift:367-371`) non viene sovrascritto: il nuovo download prende `(2)`. |
| D11 | `sanitizeFilename` restituisce `"Untitled"` anche per nomi fatti solo di punti (`.`, `..`) | I titoli vengono da script di estensioni (dato non fidato): `destinationURL.appendingPathComponent("..")` esce dalla cartella di destinazione. Validazione a un confine di fiducia, una riga. |
| D12 | `DownloadManager.init` accetta `userDefaults: UserDefaults = .standard` | Convenzione del repo ("ogni store prende `baseDirectory:`/`userDefaults:`", AGENTS.md) che `DownloadManager` non rispetta: oggi i test scrivono `yume.destinationPath` nei default reali del processo. Serve per test isolati. |

## Current state

File e ruoli (tutti letti dall'autore a `ec176c8`):

- `Sources/YumeCore/Services/DownloadManager.swift` (600 righe) — coda, esecuzione, record locali. Tutto `@MainActor`.
- `Sources/YumeCore/Models/DownloadModels.swift` — `ExportFormat`, `DownloadState`, `DownloadTaskItem`, `LocalDownloadRecord`.
- `Sources/YumeCore/Store/YumeStore.swift` — `init` (108-123), `startup()` (204-230), `runtime(for:)` (374-385), `enqueueChapters` (755-766).
- `Sources/YumeApp/Views/DownloadsView.swift` — riga coda; il bottone Retry (201-206) passa un closure a `retry`.
- `Sources/YumeApp/YumeApp.swift:42-46` — al `willTerminate` chiama già `store.downloadManager.flushSync()`: **non va toccato**.
- `Sources/YumeCore/Services/CBZWriter.swift:127-131`, `PDFWriter.swift:39-46` — writer, **fuori scope**.

Stato attuale rilevante:

```swift
// DownloadManager.swift:29-38
public var isGloballyPaused: Bool = false
private let recordsFile: URL
private let session: URLSession
private let ioQueue = DispatchQueue(label: "dev.yume.downloads.io", qos: .utility)
...
private var runtimeProvider: ((String) async throws -> JSExtensionRuntime)?

// :170-177 — il provider arriva solo da enqueue (e da retry, :231-234)
public func enqueue(chapters: [ChapterInfo], manga: MangaSummary, author: String = "", format: ExportFormat? = nil,
                    runtimeProvider: @escaping (String) async throws -> JSExtensionRuntime) {
    self.runtimeProvider = runtimeProvider

// :285-286 — dopo un riavvio runtimeProvider è nil: la coda non parte mai
private func pumpQueue(author: String = "") {
    guard !isGloballyPaused, let runtimeProvider else { return }

// :308-311 — i pump successivi passano author == ""
defer { runningSwiftTasks.removeValue(forKey: taskId); pumpQueue() }

// :395-417 — percorso finale scritto direttamente, senza controllo di collisione
let outputURL = buildOutputURL(for: task)
...
case .folder:
    try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
    for (idx, p) in sortedPayloads.enumerated() { ... try p.data.write(to: fileURL, options: .atomic) }

// :459-478
private func buildOutputURL(for task: DownloadTaskItem) -> URL {
    let mangaFolder = Self.sanitizeFilename(task.mangaTitle)
    let chapterBase = Self.sanitizeFilename(task.chapterName)
    let seriesDir = destinationURL.appendingPathComponent(mangaFolder, isDirectory: true)
    ...
private static func sanitizeFilename(_ raw: String) -> String {
    let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
    let cleaned = raw.components(separatedBy: invalid).joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.isEmpty ? "Untitled" : cleaned
}

// :571-599 — persiste solo localRecords
public func flushSync() { let snapshot = localRecords; let target = recordsFile; ioQueue.sync { Self.writeRecords(snapshot, to: target) } }
private func loadLocalRecords() { ... localRecords = decoded.filter { FileManager.default.fileExists(atPath: $0.outputPath) } ... }
```

```swift
// DownloadModels.swift:63-79,100-106 — nessun Codable, nessun author, campi transienti senza default
public struct DownloadTaskItem: Identifiable, Sendable {
    public let id: String          // "\(sourceKey)::\(chapterUrl)"
    ... public var format: ExportFormat
    public var state: DownloadState
    public var pagesDone: Int
    public var totalPages: Int
    public var bytesPerSecond: Double
    public var totalBytesDownloaded: Int64
    public var outputPath: String?
    public let createdAt: Date
```

```swift
// YumeStore.swift:755-765 — il closure vive qui
public func enqueueChapters(_ chapters: [ChapterInfo], for manga: MangaSummary) {
    let author = selectedDetail?.author ?? manga.author ?? ""
    downloadManager.enqueue(chapters: chapters, manga: manga, author: author, format: downloadManager.exportFormat) { [weak self] sourceKey in
        guard let self else { throw JSExtensionError.missingResult(source: sourceKey, method: "runtime") }
        return try await MainActor.run { try self.runtime(for: sourceKey) }
    }
}
```

Convenzioni da rispettare (AGENTS.md):

- Persistenza JSON in `~/Library/Application Support/Yume/`, scritture via `ioQueue` in background, date ISO 8601 (si perde la frazione di secondo: l'ordine della coda è quello dell'array, non delle date); ogni store persistito va flushato in `willTerminate` (già vero per `DownloadManager.flushSync()`).
- Codable evolution: i nuovi campi salvati devono decodificare i vecchi file (campi opzionali o `decodeIfPresent`).
- Test: Swift Testing (`@Test`, `#expect`, `#require`) con directory temporanea per test rimossa in `defer`; `URLProtocol` per la rete. Esemplare struttura: `Tests/YumeCoreTests/LibrarySourceTests.swift:1-47`. Esemplare stub di rete: `MockImageURLProtocol` in `Tests/YumeCoreTests/PerformanceCachingTests.swift:6-64`. Esemplare runtime JS finto: `Tests/YumeCoreTests/JSRuntimeTests.swift:5-80`. Esemplare PNG: `makeSolidPNGData(width:height:color:)` in `Tests/YumeCoreTests/ReaderCoreTests.swift:7` (è `private` nella sua classe: copiane il corpo nel nuovo file).
- Stringhe localizzate: questo piano **non aggiunge stringhe nuove** (nessuna modifica UI).
- Commit: imperativo, frase con maiuscola, senza prefisso. **Preferenza del maintainer: non committare e non pushare** salvo istruzione esplicita; lascia le modifiche nel working tree.

## Commands you will need

Comandi tratti da `AGENTS.md`; l'autore del piano non li ha eseguiti (è un advisor in sola lettura).

| Scopo | Comando | Esito atteso |
|-------|---------|--------------|
| Compilazione rapida | `swift build --product Yume` | exit 0 |
| Test nuovi | `swift test --filter DownloadQueueTests` | tutti verdi |
| Regressione `DownloadManager` esistente | `swift test --filter PerformanceCachingTests/testDownloadManagerO1CountersAndLookup` | verde |
| Store che costruiscono `DownloadManager` | `swift test --filter LibrarySourceTests` e `swift test --filter ExtensionCatalogTests` | verdi |

Baseline: prima di toccare codice esegui `swift build --product Yume` e `swift test --filter PerformanceCachingTests/testDownloadManagerO1CountersAndLookup`; se non sono verdi, STOP.

## Suggested executor toolkit

- Prima di cambiare le firme di `enqueue(chapters:manga:author:format:runtimeProvider:)` e `retry(taskId:runtimeProvider:)` usa `lsp references` su entrambe (regola del repo per i simboli esportati). Alla stesura risultano solo `YumeStore.swift:757` e `DownloadsView.swift:203`; nessun test le chiama.
- Skill `write-swift` (se disponibile) per `@MainActor`/`nonisolated` e `Codable` sintetizzato.

## Scope

**In scope** (gli unici file da modificare):

- `Sources/YumeCore/Models/DownloadModels.swift`
- `Sources/YumeCore/Services/DownloadManager.swift`
- `Sources/YumeCore/Store/YumeStore.swift` (solo `init`, `startup()`, `enqueueChapters`)
- `Sources/YumeApp/Views/DownloadsView.swift` (solo la chiamata `dm.retry`, righe 203-205)
- `Tests/YumeCoreTests/DownloadQueueTests.swift` (nuovo)
- `AGENTS.md` (righe "Download" e "Persistence")
- `README.md` (riga 10, una frase)

**Out of scope** (NON toccare, anche se sembrano collegati):

- `CBZWriter.swift`, `PDFWriter.swift`: la sicurezza dell'output si ottiene da `DownloadManager` con staging + move; i writer restano com'erano.
- `MangaInspectorView.swift`, `SidebarView.swift`, `SettingsView.swift`, `YumeApp.swift`: nessuna modifica UI; i chiamanti di `enqueueChapters` non cambiano firma.
- **Nessun prefetch/download automatico**: non aggiungere alcun punto di chiamata di `enqueue`/`enqueueChapters` oltre a quelli già legati ad azioni dell'utente.
- Ripresa a metà capitolo (pagine già scaricate), `URLSession` background, rilevamento offline, "Retry all": non richiesti.
- `downloads.json` (forma e nome invariati), localizzazioni, `scripts/`, `Package.swift`, `../yume-sources`.
- Race esistente `pause`→`resume` rapido (il `defer` del vecchio `Task` rimuove l'handle del nuovo da `runningSwiftTasks`) e packaging sincrono sul main actor: osservati, **non** corretti qui.
- File orfani lasciati da un cambio formato (`.cbz` → `.pdf` sostituisce il record ma non cancella il vecchio file): comportamento esistente, invariato.

## Steps

### Step 1: Rendere `DownloadTaskItem` persistibile e dotarlo di `author`

In `DownloadModels.swift`:

1. `DownloadState: Equatable, Codable, Sendable` (la sintesi automatica per `failed(String)` basta; forma JSON attesa: `{"queued":{}}`, `{"paused":{}}`, `{"failed":{"_0":"msg"}}`).
2. `DownloadTaskItem: Identifiable, Codable, Sendable`. Aggiungi `public var author: String`. Dai valore di default ai campi transienti nella dichiarazione (`public var pagesDone: Int = 0`, `totalPages: Int = 0`, `bytesPerSecond: Double = 0`, `totalBytesDownloaded: Int64 = 0`; `outputPath: String?` ha già nil implicito). Aggiungi:

```swift
private enum CodingKeys: String, CodingKey {
    case id, sourceKey, sourceName, mangaTitle, mangaLink, coverUrl
    case chapterName, chapterUrl, format, state, author, createdAt
}
```

3. L'`init(...)` esistente (righe 81-107) prende `author: String = ""` come ultimo parametro (dopo `format`) e assegna `self.author = author`; le assegnazioni dei campi transienti nell'init restano (ridondanti ma innocue) o si tolgono, a tua scelta.

Se la sintesi di `Decodable` non compila con i `CodingKeys` parziali, scrivi un `init(from:)` esplicito che decodifica i campi in lista e lascia i transienti a zero (è in scope).

**Verify**: `swift build --product Yume` → exit 0 (i chiamanti di `DownloadTaskItem(` passano ancora: `author` ha default).

### Step 2: Persistenza e ripristino della coda in `DownloadManager`

In `DownloadManager.swift`:

1. **Defaults iniettabili (D12)**: aggiungi `private let defaults: UserDefaults` e il parametro `userDefaults: UserDefaults = .standard` in coda a `init(baseDirectory:session:)`. Assegna `self.defaults = userDefaults` come prima istruzione. Sostituisci i sei `UserDefaults.standard` (righe 15, 19, 24 nei `didSet` con `defaults`; righe 59, 66, 72 nell'`init` con il parametro `userDefaults`).
2. **File e tipo** accanto a `recordsFile`:

```swift
private let queueFile: URL          // in init: dir.appendingPathComponent("download_queue.json")
private struct QueueFile: Codable { var isGloballyPaused: Bool; var tasks: [DownloadTaskItem] }
```

3. **Salvataggio** (stesso schema di `saveLocalRecords`/`writeRecords`, righe 588-599):

```swift
private func queueSnapshot() -> QueueFile {
    QueueFile(isGloballyPaused: isGloballyPaused, tasks: tasks.filter { !$0.state.isTerminalCompleted })
}

private func saveQueue() {
    let snapshot = queueSnapshot()
    let target = queueFile
    ioQueue.async { Self.writeQueue(snapshot, to: target) }
}

nonisolated private static func writeQueue(_ file: QueueFile, to url: URL) {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(file) else { return }
    try? data.write(to: url, options: .atomic)
}
```

4. **`flushSync()`** (riga 571) scrive entrambi i file nella stessa `ioQueue.sync`: snapshot di `localRecords` **e** `queueSnapshot()`.
5. **Ripristino**, da chiamare in `init` subito dopo `loadLocalRecords()` (riga 86), perché serve `recordsById`:

```swift
private func hasLiveRecord(id: String, format: ExportFormat) -> Bool {
    guard let rec = recordsById[id], rec.format == format else { return false }
    return FileManager.default.fileExists(atPath: rec.outputPath)
}

private func loadQueue() {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let data = try? Data(contentsOf: queueFile),
          let file = try? decoder.decode(QueueFile.self, from: data) else { return }
    tasks = file.tasks.compactMap { item in
        if hasLiveRecord(id: item.id, format: item.format) { return nil }
        var item = item
        switch item.state {
        case .completed: return nil
        case .paused, .failed: break
        case .queued, .fetchingPages, .downloading, .packaging: item.state = .queued
        }
        return item
    }
    isGloballyPaused = file.isGloballyPaused && activeCount > 0
}
```

(Il `switch` è esaustivo senza `default` di proposito: un nuovo caso di `DownloadState` deve costringere a una decisione.)

6. **Punti di salvataggio** — aggiungi `saveQueue()` a: fine di `enqueue` (prima di `pumpQueue`), `pause` (dopo l'aggiornamento di stato), `resume`, `retry`, `cancel`, fine di `toggleGlobalPause`, e in `executeDownload` dopo ogni transizione terminale: `.failed("No pages found.")` (riga ~322), `.completed` (riga ~438, **dopo** `saveLocalRecords()`: stessa coda seriale, quindi su disco il record precede la rimozione dalla coda) e il `catch` generico (riga ~445). **Non** salvare a ogni aggiornamento di progresso (`updateTask` con pagine/byte): le transizioni `fetchingPages`/`downloading`/`packaging` non cambiano ciò che si persiste dopo la normalizzazione D3.

**Verify**: `swift build --product Yume` → exit 0; `swift test --filter PerformanceCachingTests/testDownloadManagerO1CountersAndLookup` → verde.

### Step 3: Cutover del runtime provider, `author` per task, avvio da `startup()`

In `DownloadManager.swift`:

1. `private var runtimeProvider` (riga 38) → `public var runtimeProvider: ((String) async throws -> JSExtensionRuntime)?`.
2. `enqueue(chapters:manga:author:format:)` perde il parametro `runtimeProvider` e la riga 177 (`self.runtimeProvider = ...`). Il `DownloadTaskItem(...)` creato (riga 195) riceve `author: author`; nel ramo `.failed` che rimette in coda (righe 183-188) imposta anche `tasks[idx].author = author`.
3. `retry(taskId:)` perde il parametro e le righe 232-234.
4. `pumpQueue()` perde il parametro `author`; la chiamata a `executeDownload` diventa `executeDownload(taskId: item.id, runtimeProvider: runtimeProvider)`; `executeDownload` perde `author` e usa `writer: task.author` in `ComicMetadata` (riga ~399). Aggiorna la chiamata `pumpQueue(author: author)` in `enqueue` a `pumpQueue()`.
5. Nuovo metodo pubblico:

```swift
/// Avvia ciò che `init` ha ripristinato da `download_queue.json`; va chiamato dopo che lo store ha impostato `runtimeProvider`.
public func startRestoredQueue() { pumpQueue() }
```

In `YumeStore.swift`:

6. In fondo a `init` (dopo `recomputeUpdatesAvailable()`, riga 122, quando tutte le proprietà sono inizializzate):

```swift
self.downloadManager.runtimeProvider = { [weak self] sourceKey in
    guard let self else { throw JSExtensionError.missingResult(source: sourceKey, method: "runtime") }
    return try await MainActor.run { try self.runtime(for: sourceKey) }
}
```

7. `enqueueChapters` (riga 755) si riduce a `downloadManager.enqueue(chapters: chapters, manga: manga, author: author, format: downloadManager.exportFormat)` (senza closure).
8. `startup()` (riga 204): subito dopo `hasStarted = true`, prima di `await syncRepositories()`, aggiungi `downloadManager.startRestoredQueue()` con un commento di una riga sul perché (runtime già caricati da `init`, la sync di rete può essere lenta).

In `DownloadsView.swift:203-205`:

9. Sostituisci il blocco con `dm.retry(taskId: item.id)`.

**Verify**: `swift build --product Yume` → exit 0; `grep -rn "runtimeProvider" Sources` → compare solo in `DownloadManager.swift` (proprietà, `pumpQueue`, `executeDownload`) e `YumeStore.swift` (assegnazione in `init`); `grep -rn "pumpQueue(author" Sources` → nessun match.

### Step 4: Nessun lavoro doppio dopo il completamento

In `enqueue`, nel ramo "nessun task esistente" (prima di creare il `DownloadTaskItem`), aggiungi `if hasLiveRecord(id: id, format: fmt) { continue }`. Lascia invariati i rami dei task esistenti (`.failed` → di nuovo in coda, `.paused` → `.queued`, altri → `continue`).

**Verify**: `swift build --product Yume` → exit 0.

### Step 5: Output sicuro (staging, nome libero, nomi fatti di punti)

In `DownloadManager.swift`:

1. `buildOutputURL(for:)` (riga 459) → `buildOutputURL(for task: DownloadTaskItem, attempt: Int = 1)`; `chapterBase` diventa `Self.sanitizeFilename(task.chapterName) + (attempt > 1 ? " (\(attempt))" : "")`. Il resto dello `switch` resta uguale (per `.folder` il suffisso finisce nel nome cartella).
2. `sanitizeFilename` (riga 473): restituisci `"Untitled"` anche se `cleaned` è composto solo da `.` (`cleaned.isEmpty || cleaned.allSatisfy { $0 == "." }`).
3. Nuove funzioni private:

```swift
private func freeOutputURL(for task: DownloadTaskItem) throws -> URL {
    let claimed = Set(localRecords.lazy.filter { $0.id != task.id }.map(\.outputPath))
    for attempt in 1...999 {
        let candidate = buildOutputURL(for: task, attempt: attempt)
        if !claimed.contains(candidate.path) && !FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
    }
    throw CocoaError(.fileWriteFileExists)
}

/// Scrive in staging accanto alla destinazione, poi sposta sul primo nome libero: il percorso finale non contiene mai
/// un file parziale e un file esistente non viene mai sovrascritto. Nessun `await` tra la scelta del nome e lo spostamento,
/// quindi due task concorrenti (main actor) non possono scegliere lo stesso nome.
private func publish(_ task: DownloadTaskItem, write: (URL) throws -> Void) throws -> URL {
    let fm = FileManager.default
    let seriesDir = buildOutputURL(for: task).deletingLastPathComponent()
    try fm.createDirectory(at: seriesDir, withIntermediateDirectories: true)
    let staged = seriesDir.appendingPathComponent(".yume-part-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: staged) }
    try write(staged)
    let final = try freeOutputURL(for: task)
    try fm.moveItem(at: staged, to: final)
    return final
}
```

4. In `executeDownload` (righe 395-417) sostituisci `let outputURL = buildOutputURL(for: task)` + lo `switch task.format` con: costruzione di `metadata` e `sortedPayloads` come prima, poi `let outputURL = try publish(task) { staged in switch task.format { ... } }` dove i tre rami scrivono su `staged` (CBZ: `CBZWriter.write(pages:metadata:to: staged)`; PDF: `PDFWriter.write(pages:to: staged)`; cartella: `createDirectory(at: staged, ...)` e i file `%03d.%@` dentro `staged`). `fileSizeBytes(at: outputURL)` e il `LocalDownloadRecord` usano il `outputURL` restituito (il percorso finale reale, con eventuale suffisso).

**Verify**: `swift build --product Yume` → exit 0; `grep -n "buildOutputURL(for" Sources/YumeCore/Services/DownloadManager.swift` → solo la definizione, `publish` e `freeOutputURL`.

### Step 6: Test

Crea `Tests/YumeCoreTests/DownloadQueueTests.swift` (Swift Testing, `@MainActor struct DownloadQueueTests`, `let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)`, ogni test con `defer { try? FileManager.default.removeItem(at: directory) }`). Infrastruttura nel file (tutto `private`):

- `QueueStubProtocol: URLProtocol` modellato su `MockImageURLProtocol`: `canInit` solo per host `queue.yume.test`; il **primo path component** è un tag per test (`https://queue.yume.test/<tag>/1.png`); comportamento per tag in un dizionario protetto da `NSLock`: `.image(Data)`, `.garbage` (200 con 16 byte non immagine), `.hang` (`startLoading` non risponde mai); contatore richieste per URL. Tag diversi per test, così i test in parallelo non si toccano.
- `manager(tag:..., behavior:)`: `URLSessionConfiguration.ephemeral` con `protocolClasses = [QueueStubProtocol.self]`, `DownloadManager(baseDirectory: directory, session: session, userDefaults: defaults)` con `defaults = UserDefaults(suiteName: "yume.queue.test.\(UUID())")!` (rimosso in `defer`), poi `dm.destinationURL = directory.appendingPathComponent("out")` e `dm.exportFormat = ...` esplicito.
- `provider(tag:counter:)`: closure `{ _ in counter.value += 1; return try JSExtensionRuntime(installedExtension: ..., scriptSource: script) }` con `InstalledExtension(manifest: RemoteExtensionManifest(name: "QueueSource", baseUrl: "https://queue.yume.test", lang: "en", version: "1.0.0"), localScriptFilename: "queuesource_en.js")` (come `JSRuntimeTests.swift:~13-28`) e uno script `class DefaultExtension extends MProvider { getHeaders(url) { return {}; } async getPageList(url) { return ["https://queue.yume.test/<tag>/1.png", "https://queue.yume.test/<tag>/2.png"]; } }`.
- `waitUntil(timeout: 5s) { condition }`: ciclo con `Task.sleep(for: .milliseconds(20))`, ritorna `Bool`.
- `png()`: copia `makeSolidPNGData` di `ReaderCoreTests.swift:7` (bitmap 8×8 → `.png`).

Casi (ogni `#expect` è un comportamento osservabile, non wiring):

1. `queueSurvivesRestartInOrderWithPauseStates`: `dm` **senza** provider (nessun pump); `enqueue` di 3 capitoli, `pause(taskId:)` sul secondo, `flushSync()`; nuovo `DownloadManager` sulla stessa directory → `tasks.map(\.chapterUrl)` nello stesso ordine, stati `[.queued, .paused, .queued]`, `pagesDone == 0`, `author` conservato; il JSON su disco non contiene `"pagesDone"` (nessun progresso persistito).
2. `interruptedDownloadRestartsFromThePageOne`: manager A con `.hang` e provider → `enqueue`, `waitUntil` stato `.downloading`, `flushSync()`; manager B (tag diverso, `.image(png)`) sulla stessa directory, imposta provider, `startRestoredQueue()`, `waitUntil` task `.completed`. Atteso: record con `pageCount == 2`, file esistente, richieste di B = 1 per ciascuna delle 2 pagine; A ripulito con `a.cancel(taskId:)` a fine test.
3. `pausesSurviveARestart`: manager con coda `[queued, paused]` e `isGloballyPaused = true` su disco → B con provider: `isGloballyPaused == true`; dopo `startRestoredQueue()` e ~150 ms il contatore del provider è 0 e gli stati restano invariati. Secondo scenario: flag true ma coda vuota → B ha `isGloballyPaused == false` (D4). Terzo: solo pausa manuale (flag false) → il task `queued` parte (contatore ≥ 1) e quello `paused` no.
4. `emptyQueueStartsNothing` (niente prefetch): directory vuota, provider con contatore, `startRestoredQueue()`, attesa ~150 ms → contatore 0 e `tasks.isEmpty`.
5. `completedChapterIsNeverDownloadedTwice`: A completa un capitolo (stub `.image`), `flushSync()`; B → `tasks.isEmpty`, `recordForChapter` presente; `b.enqueue` dello stesso capitolo (stesso formato) non crea task e le richieste dello stub non aumentano. Variante crash-window: scrivi a mano `downloads.json` (record con file reale) **e** `download_queue.json` con lo stesso capitolo `queued` → B lo scarta (`tasks.isEmpty`). Variante formato diverso: `enqueue` con `format: .pdf` dello stesso capitolo crea un task.
6. `chaptersWithTheSameNameNeverOverwriteEachOther`: due capitoli con URL diversi e stesso `name` ("Capitolo 1") nella stessa serie → dopo il completamento esistono `Capitolo 1.cbz` e `Capitolo 1 (2).cbz`, i due record hanno `outputPath` diversi, entrambi i file esistono. In più: crea prima a mano `out/<serie>/Capitolo 1.cbz` con byte sentinella (file orfano senza record) → dopo il download i byte sentinella sono intatti e il record punta a `Capitolo 1 (2).cbz`. Formato `.folder` con lo stesso nome → `Capitolo 1 (2)` come cartella.
7. `failedWriteLeavesNoPartialOutput`: formato `.pdf` con stub `.garbage` → `PDFWriterError.noValidImages` → task `.failed`; nessun record; nel percorso finale non esiste nulla e la cartella serie non contiene voci `.yume-part-*`.
8. `dotOnlyTitlesStayInsideTheDestination`: `manga.name == ".."` completa; `URL(fileURLWithPath: record.outputPath).standardized.path` ha come prefisso `destinationURL.standardized.path`.
9. `authorSurvivesLaterPumps`: `maxConcurrentDownloads = 1`, 2 capitoli con `author: "Autore Test"` → dopo il completamento di entrambi, leggi i byte del CBZ del **secondo** e verifica che contengano `<Writer>Autore Test</Writer>` (l'archivio è STORE senza compressione, quindi `ComicInfo.xml` è testo in chiaro; il tag è prodotto da `buildComicInfoXML`, `CBZWriter.swift:167`). Con il codice attuale quell'assert fallisce (il secondo capitolo esce con `<Writer></Writer>`), quindi è anche la prova della regressione D7.

**Verify**: `swift test --filter DownloadQueueTests` → tutti i 9 casi verdi (nessuna rete reale); poi `swift test --filter PerformanceCachingTests/testDownloadManagerO1CountersAndLookup`, `swift test --filter LibrarySourceTests`, `swift test --filter ExtensionCatalogTests` → verdi.

### Step 7: Documentazione

- `AGENTS.md`, bullet "**Download**" (riga 31): descrivi che `YumeStore.init` imposta una volta `downloadManager.runtimeProvider`, che `DownloadManager` ripristina la coda da `download_queue.json` e `YumeStore.startup()` la avvia (`startRestoredQueue()`), che l'output passa da staging `.yume-part-*` e che non sovrascrive mai (`Capitolo 1 (2).cbz`). Bullet "**Persistence**" (riga 79): aggiungi `download_queue.json` all'elenco dei file.
- `README.md` riga 10: una frase, es. "...; the queue picks up again after a relaunch." (user-visible).

**Verify**: `grep -n "download_queue.json" AGENTS.md` → almeno 2 match.

### Step 8: QA GUI su copia isolata, solo dati sintetici

Nessun dato reale: **non** fare `rsync` della cartella `~/Library/Application Support/Yume` reale, non usare la libreria dell'utente, non confermare "Move to Trash". UI invariata: non serve controllo layout.

Prima di usare questi percorsi, riservali con `mkdir /tmp/yume-ui && mkdir /tmp/yume-home && mkdir /tmp/yume-qa-out`. Se uno esiste già, **STOP** senza riutilizzarlo o cestinarlo. Usa solo il processo QA avviato qui.
1. `YUME_BUILD_DIR=/tmp/yume-ui ./scripts/build-app.sh --debug`.
2. `mkdir -p "/tmp/yume-home/Library/Application Support/Yume" /tmp/yume-qa-out` e scrivi in `.../Yume/download_queue.json` un seed con sorgente **non installata** `qa_missing` (la forma segue la sintesi Codable; se l'app lo ignora e la coda è vuota, la forma è cambiata: ricavala codificando un `DownloadTaskItem` e STOP se non risolvi):

```json
{"isGloballyPaused":false,"tasks":[
 {"id":"qa_missing::/c/1","sourceKey":"qa_missing","sourceName":"QA Source","mangaTitle":"QA Series","mangaLink":"/s","coverUrl":"","chapterName":"Chapter 1","chapterUrl":"/c/1","format":"cbz","author":"","createdAt":"2026-12-04T10:00:00Z","state":{"downloading":{}}},
 {"id":"qa_missing::/c/2","sourceKey":"qa_missing","sourceName":"QA Source","mangaTitle":"QA Series","mangaLink":"/s","coverUrl":"","chapterName":"Chapter 2","chapterUrl":"/c/2","format":"cbz","author":"","createdAt":"2026-12-04T10:00:01Z","state":{"paused":{}}},
 {"id":"qa_missing::/c/3","sourceKey":"qa_missing","sourceName":"QA Source","mangaTitle":"QA Series","mangaLink":"/s","coverUrl":"","chapterName":"Chapter 3","chapterUrl":"/c/3","format":"cbz","author":"","createdAt":"2026-12-04T10:00:02Z","state":{"failed":{"_0":"Synthetic failure"}}}
]}
```

3. Avvia **direttamente il binario** (non `open`, vedi AGENTS.md), con destinazione forzata nell'argument domain così i default reali non vengono letti né scritti:
   Salva `{"repositories":[]}` come `/tmp/yume-home/Library/Application Support/Yume/repositories.json`. Avvia `CFFIXED_USER_HOME=/tmp/yume-home /tmp/yume-ui/Yume.app/Contents/MacOS/Yume -yume.didBootstrapStarterExtensions YES -yume.destinationPath /tmp/yume-qa-out`.
4. Sidebar → Downloads. Atteso: Chapter 1 (era `downloading`) riparte e fallisce subito con un errore della sorgente mancante (prova che `runtimeProvider` è agganciato e `startRestoredQueue()` è partito); Chapter 2 resta **Paused**; Chapter 3 resta **failed** con "Synthetic failure". Esci con ⌘Q e rilancia: le due righe `failed` e quella `paused` sono ancora lì.
5. Secondo seed (`isGloballyPaused:true`, due task `queued` + uno `paused`): al lancio nessuna riga parte, nella sidebar il pulsante mostra "play" (Resume queue); cliccandolo le due `queued` partono (e falliscono per la sorgente mancante), la `paused` torna `queued` (semantica esistente di "Resume all").
6. Chiudi l'app, **sposta** `/tmp/yume-home`, `/tmp/yume-ui`, `/tmp/yume-qa-out` in `~/.Trash` (niente `rm -rf`).

**Verify**: i quattro esiti sopra osservati; `ls /tmp/yume-qa-out` non contiene file `.yume-part-*` residui.

## Test plan

- Nuovo `Tests/YumeCoreTests/DownloadQueueTests.swift`, 9 casi elencati allo Step 6; coprono: ordine e stati persistiti senza progresso, riavvio da pagina 1, pausa manuale e globale, nessun prefetch, nessun lavoro doppio (record vivo, crash-window, formato diverso), collisioni (nome uguale, file orfano, cartella), nessun file parziale, nomi di soli punti, autore sui pump successivi.
- Struttura: `LibrarySourceTests.swift` (suite `@MainActor`, directory per test); stub rete: `MockImageURLProtocol`.
- Regressioni da tenere verdi: `PerformanceCachingTests/testDownloadManagerO1CountersAndLookup`, `LibrarySourceTests`, `ExtensionCatalogTests` (costruiscono `DownloadManager(baseDirectory:)` e `YumeStore`).
- Comando: `swift test --filter DownloadQueueTests` → 9 test passati.

## Done criteria

Tutti devono valere:

- [ ] `swift build --product Yume` exit 0
- [ ] `swift test --filter DownloadQueueTests` exit 0, 9 test
- [ ] `swift test --filter PerformanceCachingTests/testDownloadManagerO1CountersAndLookup`, `--filter LibrarySourceTests`, `--filter ExtensionCatalogTests` exit 0
- [ ] `rg 'pumpQueue\(author' Sources` → nessun risultato. Il provider resta necessario internamente: verificare con i test di ripristino che il *primo* task parta senza una nuova chiamata a `enqueue`.
- [ ] I test di `DownloadQueueTests` usano una suite `UserDefaults` temporanea; un secondo manager inizializzato con quella suite rilegge le preferenze senza modificare il dominio dell'app installata.
- [ ] `grep -rn "enqueueChapters(" Sources` → solo la definizione in `YumeStore.swift` e le chiamate già esistenti in `MangaInspectorView.swift` (azioni dell'utente): nessun chiamante nuovo, nessun prefetch
- [ ] QA GUI dello Step 8 eseguita solo con dati sintetici; cartelle temporanee spostate in `~/.Trash`
- [ ] `git status` mostra solo i file della sezione "In scope"
- [ ] riga di questo piano aggiornata in `plans/README.md` (se l'indice esiste e non lo gestisce il revisore)

## STOP conditions

Fermati e riferisci (non improvvisare) se:

- il drift check mostra modifiche ai file in scope e gli estratti di "Current state" non corrispondono più;
- la baseline (`swift build`, test esistente di `DownloadManager`) non è verde prima di iniziare;
- `lsp references` su `enqueue(chapters:...)` o `retry(taskId:...)` trova chiamanti oltre `YumeStore.swift:757` e `DownloadsView.swift:203` (cutover da estendere ai nuovi chiamanti, non da nascondere con uno shim);
- un test richiede rete reale o i default reali di `yume.*` (devono bastare `URLProtocol` e `UserDefaults(suiteName:)`);
- `moveItem` dallo staging al nome finale fallisce in modo non spiegabile dal test di collisione (es. volumi diversi tra `.yume-part-*` e destinazione: non dovrebbe succedere, stessa cartella);
- il QA GUI rivela che la destinazione effettiva non è `/tmp/yume-qa-out` (cartella reale dell'utente): chiudi subito l'app e riferisci, non proseguire;
- servirebbe toccare `CBZWriter`, `PDFWriter`, la UI, `downloads.json` o `../yume-sources`.

## Rischi noti e limiti accettati

- **Lancio offline**: i task ripristinati partono subito; senza rete falliscono uno dopo l'altro e restano `failed` (persistiti, con Retry per task o riaccodando con "Download all", che rimette in coda i `failed`). È lo stesso esito di un `enqueue` offline oggi, ma su una coda ripristinata può trasformare molti capitoli in `failed`. Follow-up possibile (fuori scope): non marcare `failed` gli errori `URLError` di connettività e mettere in pausa globale.
- **Sorgente disinstallata**: i suoi task ripristinati falliscono con il messaggio di `runtime(for:)` ("... did not return a valid result for init"). Poco parlante ma visibile e rimovibile.
- **Finestra di crash tra spostamento e record**: se il processo muore dopo `moveItem` ma prima che `saveLocalRecords()` arrivi su disco, al riavvio il capitolo si riscarica come `Capitolo N (2)` accanto all'originale orfano. Nessuna perdita di dati; milisecondi di finestra.
- **Debris di staging**: un kill durante il packaging (sincrono, secondi al massimo) può lasciare un `.yume-part-<UUID>` nascosto nella cartella serie. Mai al percorso finale.
- **Cambio comportamentale voluto**: `enqueue` salta i capitoli già scaricati (stesso formato); per riscaricarli bisogna rimuovere il record. "Remove from list" seguito da un nuovo download produce `(2)` accanto al file rimasto.
- Costo di salvataggio: ogni transizione terminale riscrive l'intero JSON (decine/centinaia di KB con code da ~1000 capitoli) su `ioQueue`. Accettabile; se un profilo mostra problemi, coalescere le scritture.

## Maintenance notes

- Un nuovo stato in `DownloadState` o un nuovo campo di `DownloadTaskItem` persistito: aggiorna `CodingKeys`, lo `switch` esaustivo in `loadQueue()` e i test; i campi nuovi devono decodificare vecchi `download_queue.json` (opzionali o `init(from:)` con `decodeIfPresent`), come da AGENTS.md.
- Ogni nuovo punto che muta `tasks` in modo persistito deve chiamare `saveQueue()` (non c'è `didSet` apposta, per non riscrivere il file a ogni aggiornamento di progresso).
- Se in futuro si aggiunge un prefetch o un "scarica i nuovi capitoli", deve passare da `enqueue` ed è una decisione di prodotto separata: questo piano garantisce che il ripristino **non** accodi nulla da solo (test `emptyQueueStartsNothing`).
- Revisore: controlla che nessun `await` si inserisca tra `freeOutputURL` e `moveItem` in `publish` (è ciò che rende sicura la scelta del nome senza lock), e che `QueueFile` resti separato da `downloads.json`.
- Rinviati di proposito: ripresa a metà capitolo, rilevamento offline, "Retry all", pulizia dei `.yume-part-*`, adozione dei file orfani, correzione della race `pause`→`resume`.
