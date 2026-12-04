# Yume

Yume is a native macOS app for browsing manga sources, reading chapters, and saving downloads as CBZ, PDF, or image folders. It requires macOS 14 or newer.

## Features

- Browse and search manga from [Yume Library](https://github.com/B0redDev/yume-sources) and other Mangayomi-compatible catalogs. JavaScript extensions run locally and update independently of the app.
- See each series once under **All sources**, even when several sources or languages offer it, and pick the source to read from. A title in your library can move to another source and keep its reading progress.
- Organize titles in your library, see which saved series have new chapters, resume reading, and read downloaded chapters offline.
- Download chapters concurrently and export CBZ files with ComicInfo metadata, PDFs, or image folders. The queue picks up again after a relaunch.
- Open **Yume → Settings** (`⌘,`) to preview reader defaults and choose the download folder, format, and concurrency.
- Use Yume in English or Italian. It follows the macOS app language and falls back to English. To change it, go to **System Settings → General → Language & Region → Applications**, then reopen Yume.

## Build from source

```bash
# Run the tests, including live source smoke tests
swift test

# Build the release app at build/Yume.app
./scripts/build-app.sh

# Launch Yume
open build/Yume.app

# Publish a release (maintainers): tests, build, tag, GitHub release
./scripts/release.sh X.Y.Z
```

`./scripts/package-dmg.sh` creates a local installer at `build/Yume.dmg`. The build script signs locally with an ad-hoc signature; for public distribution outside the App Store, sign with Developer ID and notarize the installer with Apple.

## Updates

Yume checks [GitHub releases](https://github.com/B0redDev/yume/releases) once a day and asks before installing an update. Check manually or turn the daily check off in **Settings → Updates**. To install by hand, download the latest `Yume-X.Y.Z.dmg` from the Releases page.
