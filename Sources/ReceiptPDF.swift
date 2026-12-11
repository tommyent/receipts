import AppKit
import CoreText

// Native vector PDF: selectable text, wrapped lines, and as many pages as the full receipt needs.
enum ReceiptPDF {
    static func save(_ days: [DayReceipt], to url: URL) throws {
        let text = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = 4; paragraph.paragraphSpacing = 5
        func line(_ value: String, size: CGFloat = 11, weight: NSFont.Weight = .regular) -> NSAttributedString {
            NSAttributedString(string: value + "\n", attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: size, weight: weight),
                .foregroundColor: NSColor.black, .paragraphStyle: paragraph])
        }
        func append(_ value: String, size: CGFloat = 11, weight: NSFont.Weight = .regular) { text.append(line(value, size: size, weight: weight)) }
        // Each project's header position and item lines, so a page break inside a project repeats its name.
        var blocks: [(name: String, header: Int, items: NSRange)] = []
        let sourceWidth = WorkSource.allCases.map(\.rawValue.count).max() ?? 0
        // A single empty day still prints its date; an empty range says so once.
        let active = days.filter { !$0.projects.isEmpty }, listed = active.isEmpty && days.count == 1 ? days : active
        if listed.isEmpty {
            if let first = days.first, let last = days.last {
                append("\(ReceiptDates.label(first.date)) — \(ReceiptDates.label(last.date))", size: 17, weight: .semibold); append("")
            }
            append("No activity recorded in this range.")
        }
        for day in listed {
            append(ReceiptDates.label(day.date), size: 17, weight: .semibold)
            append("")
            if day.projects.isEmpty { append("No activity recorded for this day.") }
            for project in day.projects {
                let header = text.length
                append(project.name, weight: .bold)
                let start = text.length
                for item in project.items {
                    // Pad the source so titles line up whichever tool did the work.
                    let source = item.source.rawValue.padding(toLength: sourceWidth, withPad: " ", startingAt: 0)
                    append("  \(ReceiptDates.formatter("HH:mm").string(from: item.start))  \(source)  \(item.title)")
                }
                blocks.append((project.name, header, NSRange(location: start, length: text.length - start)))
                append("")
            }
            append("END OF DAY · \(day.itemCount) item\(day.itemCount == 1 ? "" : "s")", weight: .bold)
            append("")
        }
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { throw CocoaError(.fileWriteUnknown) }
        var page = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        guard let context = CGContext(consumer: consumer, mediaBox: &page,
            [kCGPDFContextTitle: "Receipts", kCGPDFContextCreator: "Receipts"] as CFDictionary) else { throw CocoaError(.fileWriteUnknown) }
        var framesetter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
        let area = CGPath(rect: CGRect(x: 48, y: 68, width: page.width - 96, height: page.height - 164), transform: nil)
        var offset = 0, number = 0
        while offset < text.length {
            context.beginPDFPage(nil); number += 1
            context.setFillColor(CGColor(gray: 0, alpha: 1)); context.textMatrix = .identity
            func label(_ value: String, x: CGFloat, y: CGFloat, size: CGFloat) {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: size, weight: .semibold), .foregroundColor: NSColor.black]))
                context.textPosition = CGPoint(x: x, y: y); CTLineDraw(line, context)
            }
            label("RECEIPTS" + (days.first?.filterLabel.uppercased() ?? ""), x: 48, y: page.height - 55, size: 13)
            context.setStrokeColor(CGColor(gray: 0.75, alpha: 1)); context.setLineWidth(0.5)
            context.move(to: CGPoint(x: 48, y: page.height - 70)); context.addLine(to: CGPoint(x: page.width - 48, y: page.height - 70)); context.strokePath()
            var frame = CTFramesetterCreateFrame(framesetter, CFRange(location: offset, length: 0), area, nil)
            var visible = CTFrameGetVisibleStringRange(frame)
            if offset + visible.length < text.length {
                let newline = (text.string as NSString).range(of: "\n", options: .backwards, range: NSRange(location: offset, length: visible.length))
                var end = newline.location == NSNotFound ? offset + visible.length : NSMaxRange(newline)
                // Never leave a project's name alone at the foot of a page.
                if let block = blocks.first(where: { $0.items.location == end && $0.header > offset }) { end = block.header }
                if end > offset && end != offset + visible.length {
                    frame = CTFramesetterCreateFrame(framesetter, CFRange(location: offset, length: end - offset), area, nil)
                    visible = CTFrameGetVisibleStringRange(frame)
                }
            }
            guard visible.length > 0 else { context.endPDFPage(); context.closePDF(); throw CocoaError(.fileWriteUnknown) }
            CTFrameDraw(frame, context); offset += visible.length
            // A break inside a project's items starts the next page with "name (cont.)".
            if let index = blocks.firstIndex(where: { $0.items.location < offset && offset < NSMaxRange($0.items) }) {
                let continued = line("\(blocks[index].name) (cont.)", weight: .bold)
                text.insert(continued, at: offset)
                for other in blocks.indices where blocks[other].header >= offset {
                    blocks[other].header += continued.length; blocks[other].items.location += continued.length
                }
                blocks[index].items.length += continued.length
                framesetter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
            }
            label("LOCAL WORK HISTORY", x: 48, y: 35, size: 8)
            label("\(number)", x: page.width - 57, y: 35, size: 8)
            context.endPDFPage()
        }
        context.closePDF()
        try (data as Data).write(to: url, options: .atomic)
    }
}
