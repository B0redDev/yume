# Piani di prodotto Yume

Selezione del 2026-12-04, revisione di partenza `ec176c8`. Tutti e cinque i piani sono stati verificati nei checkout isolati e applicati al checkout locale di `main`. Le modifiche non sono state committate né pubblicate.

## Ordine consigliato e stato

| Piano | Priorità | Stima iniziale | Obiettivo | Stato |
|---|---|---|---|---|
| [001 · Novità in libreria](001-library-updates.md) | P1 | S | Filtrare le serie usando lo stesso criterio del badge; nessuna richiesta aggiuntiva. | DONE (isolato; UI verificata via accessibilità) |
| [002 · Ricollega i download spostati](002-relink-downloads.md) | P1 | M | Un disco scollegato non cancella la voce. Ricollegare cambia il percorso, non l’identità del capitolo. | DONE (isolato; pannello file non verificato) |
| [003 · Riprendi la coda dopo la chiusura](003-resume-download-queue.md) | P2 | M | Riprendere per capitolo e rispettare le pause, senza sovrascrivere file esistenti. | DONE (isolato; ripresa e pause verificate con dati sintetici) |
| [004 · Preferenze per singola fonte](004-source-preferences.md) | P2 | M | Esporre le opzioni dichiarate dall’estensione senza introdurre impostazioni specifiche per MangaDex. | DONE (isolato; UI verificata via accessibilità) |
| [005 · Segnalibri della serie](005-series-bookmarks.md) | P2 | M | Aprire la pagina scelta senza creare un secondo archivio di segnalibri. | DONE (isolato; UI verificata via accessibilità) |

## Consegna e verifiche

- **Checkout completo:** `/Users/matteo/checkouts/yume-roadmap`. Per vedere anche i file nuovi: `ovnfs diff yume-roadmap --stat`. Le copie di lavorazione conservate sotto `~/checkouts/` sono `yume-roadmap-001`, `-002`, `-004`, `-005` e `yume-roadmap-all` (solo 002 iniziale + 003, **non** è la consegna).
- **Verifica sul codice integrato:** `swift build --product Yume` riuscito. `swift test --filter '(LibraryStoreTests|LibrarySourceTests|DownloadRelinkTests|DownloadQueueTests|SourcePreferenceTests|JSRuntimeTests|ExtensionCatalogTests|SeriesBookmarkTests|ReaderCoreTests|PerformanceCachingTests|CBZWriterTests)'`: 79 test superati (19 XCTest, 60 Swift Testing). `git diff --check` e `plutil -lint` sui tre file di localizzazione superati.
- **Interazioni fra piani:** un segnalibro di un capitolo non più in elenco resta visibile quando manca il file; il ricollegamento ripristina l’apertura con lo stesso ID e la pagina salvata. La ripresa globale lascia in pausa i capitoli sospesi a mano. Una seconda esportazione in un altro formato non altera il primo file.
- **Limiti QA:** prove dell’app su dati sintetici. Nessuna verifica visiva completa a 980×620, né conferma end-to-end del selettore file di macOS o delle notifiche di montaggio/smontaggio. Il ricollegamento dopo la scelta del file è coperto; non sono stati usati siti manga reali. Il layout Webtoon dei segnalibri non è stato verificato.

## Dipendenze e punti di contatto

Nessun prerequisito funzionale tra i cinque. Iniziare da **001** per l’impatto immediato in libreria e da **002** prima di aggiungere automatismi al download. Per un’eventuale implementazione, **002 e 003 in sequenza**: entrambi cambiano il ciclo di vita di `DownloadManager`. Verificare che un record non disponibile non sia scambiato per un download concluso e leggibile. **005** deve risolvere la disponibilità locale con lo stesso criterio di **002**, se già integrato; i segnalibri restano associati all’ID del capitolo, non al percorso. **004** può procedere indipendentemente.

Aggiornare solo la riga del piano in esecuzione: `TODO`, `IN PROGRESS`, `DONE`, `BLOCKED` (con motivo) o `REJECTED` (con motivo). Prima di partire, confrontare con il codice corrente; se il comportamento descritto è già cambiato, rivalutare il piano prima di scrivere codice.

## Alternative considerate e non selezionate

- **Notifiche o scansioni periodiche**: il filtro sulle novità può riusare i conteggi della libreria; un sistema di notifiche richiederebbe decisioni separate su tempi e permessi.
- **Importazione di archivi di terzi**: ricollegare un download Yume ha già un’identità e progressi; importare un nuovo archivio deve prima stabilirli. Non unire le due operazioni.
- **Scaricare automaticamente i prossimi capitoli**: conservare una coda scelta dall’utente non autorizza nuovi download o consumo di spazio in background.
- **Filtri di ricerca per fonte**: sono opzioni di una singola ricerca, distinte dalle preferenze persistenti dell’estensione. Non aggiungerli al piano 004.
