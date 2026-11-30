# Yume

Applicazione macOS 100% nativa in SwiftUI per sfogliare fonti manga ed eseguire il download dei capitoli in **CBZ**, **PDF** o **Cartella**.

## Caratteristiche principali
- **Runtime nativo in-process:** esegue le estensioni JavaScript compatibili Mangayomi (`sourceCodeLanguage == 1`, repository `wotaku.wiki/ext/mangayomi`) direttamente tramite Apple `JavaScriptCore` + `SwiftSoup` + `URLSession`, senza JVM né server esterni.
- **Fonti preconfigurate & browser integrato:** include repository predefiniti (`m2k3a`, `Swakshan`, `tympanicblock61`), estensioni integrate aggiornate per `MangaWorld (IT)` e `MangaDex (IT/EN)`, ricerca cross-fonte e sheet `WKWebView` per la sincronizzazione dei cookie sui siti protetti.
- **Download concorrente:** coda multi-thread con export nativo `.cbz` (con `ComicInfo.xml`), `.pdf` (`PDFKit`) e cartelle immagini in `~/Manga`.

## Sviluppo e Build

```bash
# Esegui i test (inclusi i smoke test live su MangaDex, Mangapill e MangaWorld)
swift test

# Compila il bundle release build/Yume.app
./scripts/build-app.sh

# Avvia l'app
open build/Yume.app
```
