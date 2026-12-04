#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO="B0redDev/yume"
GENERATE_APPCAST="$ROOT_DIR/.build/artifacts/sparkle/Sparkle/bin/generate_appcast"

VERSION="${1:-}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Usage: scripts/release.sh <X.Y.Z>" >&2
  exit 1
fi
TAG="v$VERSION"

cd "$ROOT_DIR"
# The app and DMG must land in build/, where the zip and DMG steps below look.
unset YUME_BUILD_DIR

fail() {
  echo "Error: $*" >&2
  exit 1
}

for tool in gh op ditto; do
  command -v "$tool" >/dev/null || fail "'$tool' not found in PATH"
done
[[ -x "$GENERATE_APPCAST" ]] || fail "generate_appcast not found; run 'swift package resolve'"
gh auth status >/dev/null 2>&1 || fail "gh is not signed in; run 'gh auth login'"

[[ -z "$(git status --porcelain)" ]] || fail "working tree is not clean"
[[ "$(git rev-parse --abbrev-ref HEAD)" == "main" ]] || fail "not on branch main"

git fetch --quiet origin --tags
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || fail "HEAD differs from origin/main"

if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  fail "tag $TAG already exists locally"
fi
[[ -z "$(git ls-remote --tags origin "refs/tags/$TAG")" ]] || fail "tag $TAG already exists on origin"

PREV_VERSION="$(git tag --list 'v*' | sed 's/^v//' | sort -V | tail -n 1)"
if [[ -n "$PREV_VERSION" ]]; then
  if [[ "$PREV_VERSION" == "$VERSION" || "$(printf '%s\n%s\n' "$PREV_VERSION" "$VERSION" | sort -V | tail -n 1)" != "$VERSION" ]]; then
    fail "$VERSION is not greater than the latest release $PREV_VERSION"
  fi
fi

echo "==> Running tests..."
swift test --skip LiveExtensionSmokeTests

echo "==> Building Yume $VERSION..."
YUME_VERSION="$VERSION" ./scripts/build-app.sh

RELEASE_DIR="$ROOT_DIR/build/release"
STAGE_DIR="$RELEASE_DIR/$VERSION"
ZIP_PATH="$STAGE_DIR/Yume-$VERSION.zip"
# Outside the staging dir so generate_appcast only sees the update archive.
DMG_PATH="$RELEASE_DIR/Yume-$VERSION.dmg"
NOTES_PATH="$STAGE_DIR/Yume-$VERSION.md"

rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"

echo "==> Packaging..."
ditto -c -k --sequesterRsrc --keepParent build/Yume.app "$ZIP_PATH"
YUME_DMG_PATH="$DMG_PATH" ./scripts/package-dmg.sh --skip-build

{
  echo "## Yume $VERSION"
  echo
  git log --pretty='- %s' ${PREV_VERSION:+"v$PREV_VERSION..HEAD"}
} > "$NOTES_PATH"

echo "==> Signing the appcast..."
# The EdDSA key is piped from 1Password and never touches disk or the Keychain.
op read --account "${YUME_OP_ACCOUNT:-my.1password.com}" \
  "${YUME_SPARKLE_KEY_REF:-op://Private/v5m2zjozxastiuc2kdm6kj3z24/password}" |
  "$GENERATE_APPCAST" --ed-key-file - \
    --download-url-prefix "https://github.com/$REPO/releases/download/$TAG/" \
    --embed-release-notes \
    --maximum-deltas 0 \
    "$STAGE_DIR"
grep -q 'sparkle:edSignature' "$STAGE_DIR/appcast.xml" || fail "appcast.xml has no EdDSA signature"

echo "==> Publishing $TAG..."
git tag -a "$TAG" -m "Yume $VERSION"
git push origin "$TAG"
RELEASE_URL="$(gh release create "$TAG" "$ZIP_PATH" "$DMG_PATH" "$STAGE_DIR/appcast.xml" \
  --repo "$REPO" \
  --title "Yume $VERSION" \
  --notes-file "$NOTES_PATH" \
  --verify-tag)"

echo "==> Released: $RELEASE_URL"
