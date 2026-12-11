#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
DEST="${1:-$PWD/dist/Receipts.app}"
CACHE="$PWD/.build/module-cache-receipts"
mkdir -p "$CACHE"
STAGE="$(mktemp -d "$PWD/.build/build.XXXXXX")"
APP="$STAGE/Receipts.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
for ARCH in arm64 x86_64; do
    echo "Building Receipts for $ARCH…"
    # The vendored zstd decoder (Sources/zstd/PROVENANCE.md), linked statically: a clean Mac has no zstd library.
    clang -c -O2 -target "$ARCH-apple-macosx26.0" -isysroot "$SDK" -I Sources/zstd/lib \
        Sources/zstd/build/single_file_libs/zstddeclib-in.c -o "$STAGE/zstd-$ARCH.o"
    swiftc -swift-version 5 -O -target "$ARCH-apple-macosx26.0" -sdk "$SDK" \
        -module-cache-path "$CACHE" -module-name Receipts -import-objc-header Sources/zstd/lib/zstd.h \
        Sources/ReceiptCore.swift Sources/ProviderHistory.swift Sources/ReceiptPDF.swift Sources/ReceiptApp.swift Sources/main.swift \
        "$STAGE/zstd-$ARCH.o" -framework AppKit -framework SwiftUI -framework PDFKit -o "$STAGE/Receipts-$ARCH"
done
lipo -create "$STAGE/Receipts-arm64" "$STAGE/Receipts-x86_64" -output "$APP/Contents/MacOS/Receipts"
cp Support/register.mp3 "$APP/Contents/Resources/"
cp Support/Icons/*.svg "$APP/Contents/Resources/"
cp Support/LobeHub-LICENSE.txt "$APP/Contents/Resources/"
cp LICENSE "$APP/Contents/Resources/Receipts-LICENSE.txt"
# The zstd decoder is linked into the binary, and its BSD license asks binary copies to carry its notice.
cp Sources/zstd/LICENSE "$APP/Contents/Resources/Zstandard-LICENSE.txt"
cp Support/Info.plist "$APP/Contents/Info.plist"
# Absolute: actool hands the path to ibtoold, which can resolve a relative one against another folder.
xcrun actool "$PWD/Support/AppIcon.icon" --compile "$APP/Contents/Resources" --platform macosx \
    --minimum-deployment-target 26.0 --app-icon AppIcon --standalone-icon-behavior all \
    --output-partial-info-plist "$STAGE/icon-info.plist" --warnings --errors
python3 - "$APP/Contents/Info.plist" "$STAGE/icon-info.plist" <<'PY'
import plistlib
from pathlib import Path
import sys
info, icon = map(Path, sys.argv[1:])
settings = plistlib.loads(info.read_bytes())
settings.update(plistlib.loads(icon.read_bytes()))
info.write_bytes(plistlib.dumps(settings))
PY
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
# Keep the previous output recoverable; rename fails rather than merging with a concurrent bundle.
python3 - "$APP" "$DEST" "$STAGE/previous.app" <<'PY'
from pathlib import Path
import sys
source, destination, backup = map(Path, sys.argv[1:])
destination.parent.mkdir(parents=True, exist_ok=True)
if destination.exists() or destination.is_symlink():
    destination.rename(backup)
source.rename(destination)
PY
echo "Built $DEST"
