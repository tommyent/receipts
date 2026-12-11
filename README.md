<p align="center"><img src="docs/brand/app-icon.png" alt="Receipts icon, a folded paper R on charcoal" width="112" height="112"></p>

<h1 align="center">Receipts</h1>

<p align="center">Your day of AI coding work, printed as a receipt from local Claude Code, Codex, Grok, and Antigravity history.</p>

<p align="center"><a href="https://tommyent.github.io/receipts/">Website</a> · <a href="docs/features.md">All features</a> · <a href="docs/">Docs</a> · <a href="docs/building.md">Build from source</a></p>

<a href="docs/screenshots/printed-receipt.jpg"><img src="docs/screenshots/receipt-hero.jpg" alt="A printed receipt made from the app's synthetic demo history, with work grouped by project and source" width="100%"></a>

## Features

| Daily receipt | Source filters | Dashboard |
| --- | --- | --- |
| [![Demo receipt with tasks grouped by project](docs/screenshots/thumbs/day-receipt.jpg)](docs/screenshots/day-receipt.jpg) | [![Demo receipt filtered to Codex](docs/screenshots/thumbs/source-filter.jpg)](docs/screenshots/source-filter.jpg) | [![Demo dashboard with session totals and hourly activity](docs/screenshots/thumbs/dashboard.jpg)](docs/screenshots/dashboard.jpg) |
| Tasks by project, with hourly activity. | See one coding tool at a time. | View a day, seven days, or the month to date. |

Copy a project's tasks, save a selectable PDF, or print the day. The dashboard saves PDF statements too. Receipts reads local history; [review titles and project names before sharing](docs/privacy.md).

Settings (⌘,) offers Auto, Light, and Dark, and a register sound. The dashboard counts sessions, projects, files, and tokens, and can copy as Markdown. Agent sessions fold under the session that started them.

[See every feature →](docs/features.md)

## Install

Download the Receipts disk image from [Releases](https://github.com/tommyent/receipts/releases/latest), open it, and drag Receipts into Applications.

To update, quit Receipts and replace the copy in Applications with the one from the latest disk image.

macOS 26.0 or later. You can also [build from source](docs/building.md).

## Docs

[Features](docs/features.md) · [Privacy and local history](docs/privacy.md) · [Command line](docs/cli.md) · [Build and release](docs/building.md) · [Verification](docs/verification.md)

## Project

Built with SwiftUI, AppKit, Core Text, and SQLite.

Receipts is available under the [MIT License](LICENSE). The bundled [Zstandard decoder](Sources/zstd/LICENSE) and [provider icons](Support/LobeHub-LICENSE.txt) have their own notices.
