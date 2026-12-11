import Foundation
import AppKit

let help = """
Receipts prints the work your AI coding agents did, from local history.

Days
  --today              today
  --date=YYYY-MM-DD    a single day
  --from=YYYY-MM-DD    start of a date range (use with --to)
  --to=YYYY-MM-DD      end of a date range (use with --from)

Output
  --markdown           print Markdown rather than plain text
  --pdf=PATH           write the day or range to a PDF file

Other
  --history=PATH       read Claude projects from another folder
  --demo               use sample data
  --help, -h           show this message

With no day flags, Receipts opens as a menu bar app.
Days follow your Mac's time zone. Claude Code, Codex, Grok, and Antigravity
history is read on this Mac; nothing is sent over the network.
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("receipts: \(message)\n".utf8)); exit(2)
}

var from: Date?, to: Date?, single: Date?, markdown = false, demo = false
var history: URL?, pdf: URL?
var helpWanted = false
for argument in CommandLine.arguments.dropFirst() {
    if argument == "--help" || argument == "-h" { helpWanted = true }
    else if argument == "--today" { if single != nil { fail("choose only one day flag") }; single = ReceiptDates.day(Date()) }
    else if argument == "--markdown" { markdown = true }
    else if argument == "--demo" { demo = true }
    else if argument.hasPrefix("--history=") {
        let value = String(argument.dropFirst(10)); guard !value.isEmpty else { fail("--history needs a folder") }
        history = URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
    } else if argument.hasPrefix("--pdf=") {
        let value = String(argument.dropFirst(6)); guard !value.isEmpty else { fail("--pdf needs a file path") }
        pdf = URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
    } else if argument.hasPrefix("--date=") || argument.hasPrefix("--from=") || argument.hasPrefix("--to=") {
        let pieces = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard let date = ReceiptDates.parse(String(pieces[1])) else { fail("invalid date; use YYYY-MM-DD") }
        switch pieces[0] {
        case "--date": if single != nil { fail("choose only one day flag") }; single = date
        case "--from": if from != nil { fail("duplicate --from") }; from = date
        default: if to != nil { fail("duplicate --to") }; to = date
        }
    } else { fail("unknown argument \(argument); use --help") }
}
if helpWanted { print(help); exit(0) }
if (from == nil) != (to == nil) { fail("--from and --to are both required") }
if single != nil && from != nil { fail("choose one day or a range") }
if let from, let to, from > to { fail("--from must be on or before --to") }
if (markdown || pdf != nil) && single == nil && from == nil { single = ReceiptDates.day(Date()) }
ReceiptTemporary.sweep()

if single != nil || from != nil {
    let store = TranscriptStore(root: history)
    if !demo { store.scan(since: single ?? from) }
    var exported: [DayReceipt] = []
    if let single {
        let day = demo ? DayReceipt.demo(date: single) : store.receipt(on: single)
        exported = [day]
    } else if let from, let to {
        var days: [DayReceipt] = []
        if demo {
            var date = from
            while date <= to {
                days.append(DayReceipt.demo(date: date)); date = ReceiptDates.adding(1, to: date)
            }
        } else { days = store.days(from: from, to: to) }
        exported = days
    }
    if let pdf {
        do { try ReceiptPDF.save(exported, to: pdf); print(pdf.path) }
        catch { fail("could not save PDF: " + error.localizedDescription) }
    } else { print(single != nil ? exported[0].text(markdown: markdown) : DayReceipt.statement(exported, markdown: markdown)) }
    FileHandle.standardError.write(Data(ExportPrivacy.notice.utf8) + Data("\n".utf8))
    if !demo && !store.folderExists { FileHandle.standardError.write(Data("receipts: no supported local history folders found\n".utf8)) }
    // Warnings are informational on stderr; the receipt was produced, so the command succeeded.
    for warning in store.warnings { FileHandle.standardError.write(Data("receipts: \(warning)\n".utf8)) }
    exit(0)
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let model = ReceiptModel(demo: demo, root: history)
    let delegate = ReceiptDelegate(model: model)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
}
