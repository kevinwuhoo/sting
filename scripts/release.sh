#!/bin/bash
# Publishes a version of Sting on GitHub, where installed copies find it. Usage: scripts/release.sh 1.1.0
# GitHub runs this when a version tag is pushed (.github/workflows/release.yml). The README explains the setup.
# It also works on a Mac that has the keys in its keychain. With --dry-run, it stops before notarizing,
# and with --no-publish, before publishing.
set -euo pipefail
cd "$(dirname "$0")/.."
repository=kevinwuhoo/sting
folder=build/release
app=build/Sting.app
identity="Developer ID Application: Kevin Wu (Z5QWFA7YF8)"
fail() { echo "$1" >&2; exit 1; }

version="${1:-}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "usage: $0 <version> [--dry-run|--no-publish]"
case "${2:-}" in ""|--dry-run|--no-publish) ;; *) fail "Unknown option: $2" ;; esac
if [[ -z "${2:-}" ]]; then
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse -q --verify "refs/tags/$version^{commit}")" ]] || fail "Check out the tag $version first."
fi
git diff --quiet HEAD || fail "Commit your changes first."

notary=(--keychain-profile sting)
sparkle_key=(--account sting)
if [[ -n "${NOTARY_KEY:-}" ]]; then
  key_file="$(mktemp)"
  trap 'rm -f "$key_file"' EXIT
  echo "$NOTARY_KEY" >"$key_file"
  notary=(--key "$key_file" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
fi
if [[ -n "${SPARKLE_KEY:-}" ]]; then sparkle_key=(--ed-key-file -); fi

STING_VERSION="$version" scripts/build-app.sh --release
rm -rf "$folder"
mkdir -p "$folder"
image="$folder/Sting.dmg" # no version in the name, so that the download link on the website always works

scripts/make-dmg.sh "$app" "$image"
codesign --timestamp --sign "$identity" "$image"

# The feed first, because it finds a wrong key at once and notarizing takes minutes. It is made again below.
make_feed() {
  rm -f "$folder/appcast.xml"
  "$(scripts/sparkle.sh)/bin/generate_appcast" "${sparkle_key[@]}" --maximum-deltas 0 \
    --link "https://github.com/$repository" --full-release-notes-url "https://github.com/$repository/releases" \
    --download-url-prefix "https://github.com/$repository/releases/download/$version/" "$folder" <<<"${SPARKLE_KEY:-}"
  grep -q 'sparkle:edSignature="' "$folder/appcast.xml" || fail "The update was not signed. Does the key match update_key in scripts/build-app.sh?"
}
make_feed
if [[ "${2:-}" == --dry-run ]]; then echo "Not notarized or published: $image"; exit; fi

xcrun notarytool submit "$image" "${notary[@]}" --wait # covers the app inside too
xcrun stapler staple "$image" # fails if Apple did not accept it
spctl --assess --type open --context context:primary-signature --verbose "$image"
spctl --assess --type execute --verbose "$app"
make_feed # again, because Apple's ticket changed the file
if [[ "${2:-}" == --no-publish ]]; then echo "Notarized but not published: $image"; exit; fi

# The release becomes public only when both files are there.
gh release create "$version" "$image" "$folder/appcast.xml" --repo "$repository" --verify-tag --latest --title "Sting $version" --generate-notes \
  --notes "Download **Sting.dmg**, open it, and drag Sting to Applications. If you already have Sting, choose **Sting > Check for Updates…** instead."
