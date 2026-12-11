# Build and release

Receipts uses SwiftUI, AppKit, Core Text, and SQLite. The build compiles the included [Zstandard decoder](../Sources/zstd/PROVENANCE.md) for both Apple silicon and Intel.

Building requires a full Xcode installation with Icon Composer support selected as the active developer directory.

The four provider icons come from LobeHub Icons. The app bundle includes [their MIT license](../Support/LobeHub-LICENSE.txt).

```sh
zsh scripts/build.sh
open dist/Receipts.app
zsh scripts/check.sh
```

For distribution, commit the release inputs and run `zsh scripts/release.sh`. It requires a Developer ID Application identity in the keychain and a `notary` notarytool profile (`DEVELOPER_ID` and `NOTARY_PROFILE` can select alternatives). The script builds both architectures, signs with hardened runtime and a secure timestamp, notarizes and staples the app and DMG, and requires Gatekeeper acceptance. It writes the DMG, checksum and commit manifest into a fresh `.build/release.*` folder and exits unsuccessfully if any gate fails. The ordinary build remains ad-hoc signed for local development. No advertising belongs in the app or any export.
