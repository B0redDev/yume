# Repository Guidelines

## Project Overview

Yume is a native macOS 14+ SwiftUI app for browsing manga sources, reading chapters, and saving downloads as CBZ, PDF, or image folders. Sources are Mangayomi-compatible JavaScript extensions run locally in JavaScriptCore. First-party extensions live in **Yume Library** (`B0redDev/yume-sources`, sibling checkout `../yume-sources`, `sources/*.js` + `index.json`), not in this repo: fix or add source adapters there, and bump the affected manifest versions.

## Architecture & Data Flow

SwiftPM package, two targets:

- **`YumeCore`** (library): models, services, JS runtime, and the state hub. No SwiftUI.
- **`YumeApp`** (executable `Yume`): SwiftUI views only. Views read and mutate `YumeStore`; they hold no business state beyond local UI `@State`.

`YumeStore` (`Sources/YumeCore/Store/YumeStore.swift`, `@MainActor @Observable`) owns everything else:

| Owned object | Role |
|---|---|
| `LibraryStore` | the library: `library.json`, linked sources |
| `ReadingProgressStore` | reading progress and reader preferences |
| `DownloadManager` | download queue, local records (`downloads.json`) |
| `ExtensionRepositoryService` | catalogs, installed extensions, scripts |
| `MetadataDiskCache` (`actor`) | manga detail cache |
| `runtime(for:)` → `JSExtensionRuntime` | per-source JS runtime, cached in `runtimeCache` |

Flows:

- **Catalog**: `reloadCatalog()` cancels the previous load and runs `loadCatalog(page:append:)`, which fans out over sources in a task group. Superseded loads are dropped via `catalogLoadID`. `loadMoreCatalog()` appends pages (infinite scroll via `.task(id:)` in `CatalogGridView`).
- **Grouping**: `catalogGroups` merges the same series across sources (and across languages when the filter is "all") with `MangaMatching.group` (`Models/MangaGroup.swift`). Matching is an exact folded title plus author compatibility, never fuzzy, and never two entries from one source.
- **Detail**: `selectManga` / `selectGroup` / `selectLibraryEntry` → `showManga`, which reads memory cache → `MetadataDiskCache` (soft TTL 15 min, hard 24 h) → `fetchFromSource`. `fetchFromSource` dedupes concurrent requests per manga id through `detailFetches`. `selectGroup` loads all members and switches to `bestSource` (preferred language, then most chapters) unless the user picked one.
- **Reader**: `openChapterInReader` builds a `ReaderSession`. The reader is an overlay in `MainSplitView`'s `ZStack`, not a window. Downloaded chapters are read by `CBZReader` / `PDFChapterReader` / `FolderChapterReader` (`Services/LocalChapterReader.swift`).
- **Download**: `enqueueChapters` → `DownloadManager.enqueue(...)`. `YumeStore.init` sets `downloadManager.runtimeProvider` once (the only way back into the store), and `DownloadManager` restores the queue from `download_queue.json` on init: `YumeStore.startup()` starts it with `startRestoredQueue()`, before the network sync. A restored interrupted chapter restarts from page 1 (no partial pages are kept), `completed` is never persisted, and `enqueue` skips a chapter whose record is live in the same format (another format makes a new artifact, even if a finished task is still listed). Global pause is a suspension: running chapters return to `.queued` and `pumpQueue` is gated by `isGloballyPaused`; a chapter paused by hand stays `.paused` through pause all / resume all and relaunches. `pumpQueue` claims a chapter (`.fetchingPages`) before its runner starts, and `runningSwiftTasks` keeps one entry per chapter until that runner has actually returned: pause, cancel and global pause only cancel, and `updateTask` ignores a cancelled runner. Output is packaged by `CBZWriter` / `PDFWriter` into a staging item `.yume-part-*` next to the destination, then moved to the first free name (`Capitolo 1 (2).cbz`): an existing file is never overwritten. Removing with `trashFile: true` moves files to the Trash. A record whose file is missing stays in `downloads.json` as unavailable (`DownloadManager.unavailableRecordIds`); `recordForChapter` returns only available records and `relink(recordId:to:)` re-points one record to a user-chosen CBZ, PDF or folder, keeping its id and reading progress.
- **Library sources**: `LibraryEntry.linkedSources`. `migrateLibraryEntry` makes another source primary, copies progress by chapter number, and throws `SourceMigrationError`.

Navigation is driven by `SidebarSelection`: `.library(LibraryFilter)`, `.allSources`, `.source(key)`, `.downloads`, `.extensions`. `MainSplitView` switches content on it, shows the native `.inspector` when `selectedManga != nil`, and calls `handleSelectionChange` on change. Set `suppressAutoReload` when changing `selection` programmatically mid-flow (see `searchAcrossOtherSources`). `LibraryFilter.newChapters` lists entries with `newChapterCount > 0`; the entry open in the inspector stays listed (`filteredEntries(keeping:)`) because opening a series marks its chapters seen.

## Key Directories

- `Sources/YumeCore/Models/`: value types and the small stores: library (`LibraryStore`), reader progress (`ReadingProgressStore`), downloads, extension manifests, `MangaGroup`.
- `Sources/YumeCore/Services/`: downloads, image cache (`ImageLoaderService`), metadata cache, CBZ/PDF writers, local chapter readers, repository service.
- `Sources/YumeCore/Runtime/`: JS extension runtime with bridges: `JSDOMBridge` (SwiftSoup), `JSUtilsBridge`, and `RenderedWebPage` (WKWebView, HTTPS and host-allowlisted).
- `Sources/YumeCore/Resources/{it,en}.lproj/`: localizations.
- `Sources/YumeApp/Views/`: screens. `Components/` holds shared views (`CoverBadge`, `GridKeyboardNavigation`, `AuthenticatedCoverImage`); `Reader/` holds the reader.
- `Resources/`: app icon (`AppIcon.icon`, `Assets.car`, `AppIcon.icns`). Not a SwiftPM resource; copied by the build script.
- `scripts/`: app bundle, DMG packaging, and releases (`release.sh`).

## Development Commands

```bash
swift build --product Yume                       # quick compile check
swift test --skip LiveExtensionSmokeTests        # offline test suite
swift test --filter LibrarySourceTests           # one suite (XCTest class or Swift Testing struct)
./scripts/build-app.sh                           # release build/Yume.app (ad-hoc signed)
./scripts/build-app.sh --debug                   # debug bundle
YUME_BUILD_DIR=/tmp/yume-ui ./scripts/build-app.sh --debug   # bundle elsewhere
./scripts/package-dmg.sh [--skip-build]          # build/Yume.dmg (needs Finder GUI and SetFile; ignores YUME_BUILD_DIR, honors YUME_DMG_PATH)
./scripts/release.sh X.Y.Z                       # test, build, sign appcast, tag vX.Y.Z, publish the GitHub release
open build/Yume.app
```

Run an isolated copy without touching the user's real library:

```bash
mkdir -p /tmp/yume-home/Library/Application\ Support
rsync -a ~/Library/Application\ Support/Yume /tmp/yume-home/Library/Application\ Support/   # optional: realistic data
CFFIXED_USER_HOME=/tmp/yume-home /tmp/yume-ui/Yume.app/Contents/MacOS/Yume
```

Launch the binary directly; `open` would activate an already-running `/Applications/Yume.app` (same bundle id `dev.yume.app`). `UserDefaults` may still be shared with the real app, and download records copied this way point at the user's real files, so never confirm "Move to Trash" in a test copy.

There is no linter or formatter config. Match the surrounding style: 4-space indent, trailing closures, one type per concern.

## Code Conventions & Common Patterns

- **Language mode**: tools 6.0, but every target uses `.swiftLanguageMode(.v5)`: no strict concurrency. Keep isolation explicit anyway.
- **Concurrency**: stores and `DownloadManager` are `@MainActor`; `MetadataDiskCache` is an `actor`. From task-group children, hop with `MainActor.run { try self.runtime(for:) }`. Prefer structured tasks; bound fan-out (`refreshLibraryChapterCounts` keeps 3 in flight via `group.next()`); use `withDiscardingTaskGroup` when children return nothing. Unstructured `Task` only for UI events or shared in-flight work (`fetchFromSource`).
- **Cancellation**: check `Task.isCancelled` before applying results. A cancelled load must not leave flags such as `isLoadingCatalog` stuck.
- **Errors**: domain enums (`JSExtensionError`, `SourceMigrationError` with typed `throws(...)`, `ChapterReaderError`, `PDFWriterError`). User-facing failures go to store strings (`catalogError`, `detailError`, `extensionActionError`). `try?` is common; don't add it where a failure must reach the UI.
- **Dependency injection**: every store takes `baseDirectory:` / `userDefaults:` / `session:` init parameters with production defaults. Tests inject temp directories.
- **Persistence**: JSON in `~/Library/Application Support/Yume/`: `library.json`, `reading_progress.json`, `downloads.json`, `download_queue.json`, `repositories.json`, `installed.json`, `Extensions/`. Writes go through a background `ioQueue`; dates are ISO 8601, so sub-second precision is lost. A new persisted store must be flushed in `YumeApp`'s `willTerminateNotification` handler. UserDefaults keys use the `yume.` prefix.
- **Codable evolution**: new stored fields must decode old files. Make them optional or use `decodeIfPresent` (see `LibraryEntry.init(from:)`, `LocalDownloadRecord.coverUrl`).
- **Identity**: `MangaSummary.id` is `"\(sourceKey)::\(link)"`; chapter and progress ids are `"\(sourceKey)::\(chapterUrl)"`. `RemoteExtensionManifest.id` is optional, so use `uniqueKey` in `ForEach`.
- **Localization**: always use `L10n.text("English key \(value)")`. Every new key needs an `it.lproj/Localizable.strings` entry. Plurals go in `Localizable.stringsdict`, in both `it.lproj` and `en.lproj`. Interpolated `Int` maps to `%lld`, `String` to `%@`.
- **UI**: native controls first (`.inspector`, `NavigationSplitView`, `Settings` with `TabView`, `ContentUnavailableView`, `SettingsLink`). Toolbar pickers use `.fixedSize()`, never fixed `.frame(width:)` (segments clip). Icon-only buttons need `.help` and an accessibility label (`CoverBadge` pattern). Comments only for a non-obvious why.

## Important Files

- `Sources/YumeApp/YumeApp.swift`: `@main`, commands (⌘R sync, ⇧⌘O downloads folder, ⌘F find), `Settings` scene, flush on quit.
- `Sources/YumeApp/Views/MainSplitView.swift`: split view, inspector, toolbars, reader overlay.
- `Sources/YumeCore/Store/YumeStore.swift`: all app state and flows; `startup()` syncs catalogs, installs starter sources on first launch, refreshes library chapter counts.
- `Sources/YumeCore/Models/LibraryModels.swift`: `LibraryEntry`, `LibraryStore`, `SourceMigrationError`.
- `Sources/YumeCore/Models/MangaGroup.swift`: cross-source matching.
- `Sources/YumeCore/Runtime/JSExtensionRuntime.swift`: extension API surface (`getPopular`, `search`, `getDetail`, `getPageList`).
- `Sources/YumeCore/L10n.swift`: localization lookup (`Yume_YumeCore.bundle`, falling back to `.module`).
- `Package.swift`, `scripts/build-app.sh`: the script also writes `Info.plist` (bundle id, version, localizations, ATS).

## Runtime/Tooling Preferences

- Swift 6 toolchain via Xcode. `xcrun actool` compiles the icon and is skipped silently without Xcode, leaving the checked-in `Assets.car`.
- SwiftPM only: no Xcode project. Two dependencies, SwiftSoup and Sparkle (`YumeApp` only; `YumeCore` must not import it), resolved from GitHub.
- macOS 14 deployment target: guard newer APIs with `#available`, or pick macOS 14 APIs (e.g. `.searchFocused` is macOS 15).
- Ad-hoc signing only; public distribution needs Developer ID plus notarization (see Releases & Updates).

## Releases & Updates

- **Auto-update**: Sparkle 2, wired in `YumeApp`. The feed is `https://github.com/B0redDev/yume/releases/latest/download/appcast.xml` (`SUFeedURL`); `build-app.sh` embeds `Sparkle.framework` and writes the feed URL and public EdDSA key into `Info.plist`. Sparkle's standard dialog asks before installing; automatic daily checks are on by default.
- **Versions**: the latest `vX.Y.Z` tag (without the `v`) is `CFBundleShortVersionString`, the commit count is `CFBundleVersion` (Sparkle compares it, so it must only grow). Override with `YUME_VERSION` / `YUME_BUILD_NUMBER`; with no tag the version is `1.0.0`.
- **Publish**: `./scripts/release.sh X.Y.Z` from a clean `main` equal to `origin/main`. It runs the offline tests, builds, then attaches `Yume-X.Y.Z.zip` (the update Sparkle downloads), `Yume-X.Y.Z.dmg` (first install), and a signed `appcast.xml` (one item: that release) to the GitHub release `vX.Y.Z`. Notes are the commit subjects since the previous tag. Needs `gh`, `op`, and `swift package resolve` (for `generate_appcast`). The tag is pushed only after everything is built and signed.
- **EdDSA key**: only in 1Password (Private vault, item "Yume – Sparkle EdDSA key"). `release.sh` pipes it to `generate_appcast --ed-key-file -`; never put it in the Keychain, a file, or stdout. Overrides: `YUME_OP_ACCOUNT`, `YUME_SPARKLE_KEY_REF`.
- **Trust**: builds are ad-hoc signed (no Developer ID), so the EdDSA signature is the only proof an update is ours. The first install from the DMG needs **Open Anyway** once in System Settings → Privacy & Security.
- **Architecture**: `swift build` on this Mac produces arm64 only, so `generate_appcast` marks each update `arm64`; Intel Macs neither run the build nor get updates.

## Testing & QA

- Single target `Tests/YumeCoreTests` (core only, no UI tests). Swift Testing (`@Test`, `#expect`, `#require`, `@Test(arguments:)`) for new tests, as in `MangaMatchingTests`, `LibrarySourceTests`, `ExtensionCatalogTests`. Older files use XCTest; extend them in their own framework.
- Isolate state:
  - a per-test temp directory under `FileManager.default.temporaryDirectory`, removed in `defer`;
  - `UserDefaults(suiteName:)` in XCTest files;
  - injected `YumeStore(repositoryService:downloadManager:readingProgress:library:metadataCache:)`;
  - seed `MetadataDiskCache` to avoid running source scripts;
  - `URLProtocol` stubs (`CatalogURLProtocol`, `MockImageURLProtocol`) for network.
- `LiveExtensionSmokeTests` hit real sites (MangaDex, Mangapill, MangaWorld). The MangaWorld test fails offline, so skip the suite in routine runs.
- UI changes: verify in a running isolated copy (screenshots), at the minimum window size 980×620 and a wide size.
- Commit messages: imperative, sentence case, no prefix (e.g. "Add a settings button at the bottom of the sidebar").
