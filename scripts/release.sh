#!/bin/zsh
# Only a committed, signed, notarized and stapled artifact can finish this script successfully.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { print -u2 -- "release: $1"; exit 1 }
PROFILE="${NOTARY_PROFILE:-notary}"
COMMIT="$(git rev-parse HEAD)"
git diff --quiet HEAD -- || fail "commit tracked changes before building a release"
[[ -z "$(git ls-files --others --exclude-standard Sources Support scripts)" ]] || fail "commit untracked release inputs first"
if [[ -z "${DEVELOPER_ID:-}" ]]; then
    IDS=("${(@f)$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)"$/\1/p' | sort -u)}")
    (( ${#IDS} == 1 )) && [[ -n "${IDS[1]}" ]] || fail "set DEVELOPER_ID: expected one Developer ID Application identity"
    DEVELOPER_ID="${IDS[1]}"
fi
[[ "$DEVELOPER_ID" == 'Developer ID Application: '* ]] || fail "DEVELOPER_ID must name a Developer ID Application identity"
TEAM="${${DEVELOPER_ID##*\(}%\)}"
mkdir -p .build
OUT="$(mktemp -d "$PWD/.build/release.XXXXXX")"
APP="$OUT/Receipts.app"
SOURCE="$OUT/source"
mkdir "$SOURCE"
git archive "$COMMIT" LICENSE Sources Support scripts/build.sh | tar -xf - -C "$SOURCE"
zsh "$SOURCE/scripts/build.sh" "$APP"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$APP/Contents/Info.plist")" == 26.0 ]] || fail "wrong minimum OS"
ARCHS="$(lipo -archs "$APP/Contents/MacOS/Receipts")"
[[ "$ARCHS" == 'x86_64 arm64' || "$ARCHS" == 'arm64 x86_64' ]] || fail "release must contain arm64 and x86_64"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconName' "$APP/Contents/Info.plist")" == AppIcon && \
   "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$APP/Contents/Info.plist")" == AppIcon && \
   -s "$APP/Contents/Resources/Assets.car" && -s "$APP/Contents/Resources/AppIcon.icns" ]] || fail "missing layered app icon"
for f in "$APP"/Contents/**/*(.ND); do
    [[ "$f" == "$APP/Contents/MacOS/Receipts" || "$(file -b "$f")" != Mach-O* ]] || fail "unexpected nested code: $f"
done
codesign --force --sign "$DEVELOPER_ID" --options runtime --timestamp "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
INFO="$(codesign -dv "$APP" 2>&1)"
[[ "$INFO" == *"flags=0x10000(runtime)"* && "$INFO" == *"TeamIdentifier=$TEAM"* && "$INFO" == *Timestamp=* ]] \
    || fail "signature is missing hardened runtime, secure timestamp or the expected team"
ENTITLEMENTS="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null)"
[[ "$ENTITLEMENTS" != *get-task-allow* && "$ENTITLEMENTS" != *disable-library-validation* ]] || fail "unsafe release entitlements"

NOTARY=()
notarize() {
    local name="${1:t}" id notary_status
    xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json > "$OUT/$name.notary.json" \
        || fail "notary submission failed; see $OUT/$name.notary.json"
    id="$(plutil -extract id raw "$OUT/$name.notary.json")"
    notary_status="$(plutil -extract status raw "$OUT/$name.notary.json")"
    if [[ "$notary_status" != Accepted ]]; then
        xcrun notarytool log "$id" --keychain-profile "$PROFILE" "$OUT/$name.notary-log.json" || true
        fail "notarization was $notary_status; see $OUT/$name.notary-log.json"
    fi
    NOTARY+=("$name $id")
}
gatekeeper() {
    local verdict
    verdict="$(spctl --assess -vvv "$@" 2>&1)" || fail "Gatekeeper rejected: $verdict"
    [[ "$verdict" == *"source=Notarized Developer ID"* ]] || fail "not accepted as notarized: $verdict"
    print -r -- "$verdict"
}
ditto -c -k --keepParent "$APP" "$OUT/Receipts.zip"
notarize "$OUT/Receipts.zip"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
gatekeeper --type execute "$APP"

DMG="$OUT/Receipts-$VERSION.dmg"
mkdir "$OUT/dmg"
ditto "$APP" "$OUT/dmg/Receipts.app"
ln -s /Applications "$OUT/dmg/Applications"
hdiutil create -volname "Receipts $VERSION" -srcfolder "$OUT/dmg" -format UDZO -o "$DMG"
codesign --sign "$DEVELOPER_ID" --timestamp "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
gatekeeper --type open --context context:primary-signature "$DMG"
(cd "$OUT" && shasum -a 256 "${DMG:t}" > "${DMG:t}.sha256")
{
    print -r -- "version: $VERSION"
    print -r -- "commit: $COMMIT"
    print -r -- "sha256: $(cut -d' ' -f1 "$DMG.sha256")  ${DMG:t}"
    print -r -- "notary: ${(j:, :)NOTARY}"
} > "$OUT/manifest.txt"
print -r -- "Verified release: $DMG"
