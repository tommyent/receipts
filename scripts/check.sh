#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache-receipts
ZSTD=(-import-objc-header Sources/zstd/lib/zstd.h .build/zstd.o)
clang -c -I Sources/zstd/lib Sources/zstd/build/single_file_libs/zstddeclib-in.c -o .build/zstd.o
swiftc -swift-version 5 -module-cache-path "$PWD/.build/module-cache-receipts" "${ZSTD[@]}" \
    Sources/ReceiptCore.swift Sources/ProviderHistory.swift Sources/ReceiptPDF.swift Checks/main.swift -framework AppKit -framework PDFKit -o .build/receipt-checks
TZ=America/New_York .build/receipt-checks "$@"
# The app ships for Intel too; run the same checks on that slice's compiler output where Rosetta can run it.
if [[ "$(uname -m)" == arm64 ]] && arch -x86_64 /usr/bin/true 2>/dev/null; then
    clang -c -target x86_64-apple-macosx26.0 -I Sources/zstd/lib Sources/zstd/build/single_file_libs/zstddeclib-in.c -o .build/zstd-x86_64.o
    swiftc -swift-version 5 -target x86_64-apple-macosx26.0 -module-cache-path "$PWD/.build/module-cache-receipts" \
        -import-objc-header Sources/zstd/lib/zstd.h .build/zstd-x86_64.o \
        Sources/ReceiptCore.swift Sources/ProviderHistory.swift Sources/ReceiptPDF.swift Checks/main.swift -framework AppKit -framework PDFKit -o .build/receipt-checks-x86_64
    TZ=America/New_York arch -x86_64 .build/receipt-checks-x86_64
fi
if [[ ! -x dist/Receipts.app/Contents/MacOS/Receipts ]]; then
    echo "Build the app with zsh scripts/build.sh to run the CLI checks."
    exit 1
fi
python3 Checks/build.py
python3 - <<'PY'
import subprocess
binary = 'dist/Receipts.app/Contents/MacOS/Receipts'
def run(*args):
    return subprocess.run([binary, *args], capture_output=True, text=True)
result = run('--demo', '--date=2026-09-22', '--markdown')
assert result.returncode == 0 and '## Tue, Sep 22 2026' in result.stdout and '### harbor-api' in result.stdout
assert '- Add pagination to the orders endpoint' in result.stdout
statement = run('--demo', '--from=2026-09-21', '--to=2026-09-22')
assert statement.returncode == 0 and 'Mon, Sep 21 2026' in statement.stdout and 'Tue, Sep 22 2026' in statement.stdout
for args in [('--date=2026-02-30',), ('--from=2026-09-22',), ('--from=2026-09-23', '--to=2026-09-22'),
             ('--today', '--date=2026-09-22'), ('--wat',), ('--history=',), ('--pdf=',)]:
    assert run(*args).returncode == 2, args
assert '--markdown' in run('--help').stdout
from pathlib import Path
# History warnings go to stderr without failing a command that produced its receipt.
warn = Path('.build/cli-warning'); warn.mkdir(parents=True, exist_ok=True)
unreadable = warn / 'unreadable.jsonl'
if unreadable.exists(): unreadable.chmod(0o644)
unreadable.write_text('{}\n'); unreadable.chmod(0)
warned = run(f'--history={warn}', '--today')
unreadable.chmod(0o644)
assert warned.returncode == 0 and 'Could not read' in warned.stderr, warned
pdf = run('--demo', '--date=2026-09-22', '--pdf=.build/receipts-cli-check.pdf')
assert pdf.returncode == 0, pdf.stderr
assert Path('.build/receipts-cli-check.pdf').read_bytes().startswith(b'%PDF')
print('Receipts CLI checks passed.')
PY

CHECK_APP="$PWD/.build/ReceiptsFeedbackChecks.app"
mkdir -p "$CHECK_APP/Contents/MacOS" "$CHECK_APP/Contents/Resources"
python3 - <<'PYINFO'
import plistlib
from pathlib import Path
Path('.build/ReceiptsFeedbackChecks.app/Contents/Info.plist').write_bytes(plistlib.dumps({
    'CFBundleIdentifier': 'dev.receipt.FeedbackChecks',
    'CFBundleExecutable': 'ReceiptsFeedbackChecks',
    'CFBundlePackageType': 'APPL',
}))
PYINFO
cp Support/register.mp3 "$CHECK_APP/Contents/Resources/"
swiftc -swift-version 5 -module-cache-path "$PWD/.build/module-cache-receipts" "${ZSTD[@]}" \
    Sources/ReceiptCore.swift Sources/ProviderHistory.swift Sources/ReceiptPDF.swift Sources/ReceiptApp.swift Checks/Feedback/main.swift \
    -framework AppKit -framework SwiftUI -framework PDFKit -o "$CHECK_APP/Contents/MacOS/ReceiptsFeedbackChecks"
"$CHECK_APP/Contents/MacOS/ReceiptsFeedbackChecks"
