import AppKit
// What a plain NSTableView selects after each click and key press, for the
// fixed cases of `selection-gestures`. Its window is never shown. A press on a
// titled window that isn't key only activates it, so the window has no title.
//
//   xcrun swiftc -o /tmp/appkit-selection AppKitSelection.swift && /tmp/appkit-selection > appkit-selection.tsv
//
// Each line has a name, the number of rows, and then each act with the rows
// selected after it.
final class Source: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var count = 12
    func numberOfRows(in tableView: NSTableView) -> Int { count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? { NSTextField(labelWithString: "Row \(row)") }
}
MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    enum Act { case click(Int), command(Int), shift(Int), down(Int), up(Int), sdown(Int), sup(Int), osdown, osup, all, program(Set<Int>) }
    func run(_ name: String, _ acts: [Act], count: Int = 12) {
        let source = Source(); source.count = count
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
        let table = NSTableView(frame: scroll.bounds)
        table.addTableColumn(NSTableColumn(identifier: .init("a"))); table.headerView = nil
        table.allowsMultipleSelection = true; table.allowsEmptySelection = true
        table.dataSource = source; table.delegate = source
        scroll.documentView = table; scroll.hasVerticalScroller = true; window.contentView = scroll
        table.reloadData(); window.layoutIfNeeded(); window.makeFirstResponder(table)
        func mouse(_ row: Int, _ flags: NSEvent.ModifierFlags) {
            table.scrollRowToVisible(row)
            let r = table.rect(ofRow: row), p = table.convert(NSPoint(x: 40, y: r.midY), to: nil)
            func e(_ t: NSEvent.EventType) -> NSEvent { NSEvent.mouseEvent(with: t, location: p, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0)! }
            NSApp.postEvent(e(.leftMouseUp), atStart: true); table.mouseDown(with: e(.leftMouseDown))
        }
        func key(_ code: UInt16, _ char: Int, _ flags: NSEvent.ModifierFlags) {
            let s = String(UnicodeScalar(char)!)
            table.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags.union([.function, .numericPad]), timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code)!)
        }
        var line = "\(name)\t\(count)"
        func shown(_ what: String) { line += "\t\(what)\t\(table.selectedRowIndexes.map(String.init).joined(separator: " "))" }
        for act in acts {
            switch act {
            case .click(let r): mouse(r, []); shown("click \(r)")
            case .command(let r): mouse(r, .command); shown("command-click \(r)")
            case .shift(let r): mouse(r, .shift); shown("shift-click \(r)")
            case .down(let n): for _ in 0..<n { key(125, NSDownArrowFunctionKey, []); shown("down") }
            case .up(let n): for _ in 0..<n { key(126, NSUpArrowFunctionKey, []); shown("up") }
            case .sdown(let n): for _ in 0..<n { key(125, NSDownArrowFunctionKey, .shift); shown("shift-down") }
            case .sup(let n): for _ in 0..<n { key(126, NSUpArrowFunctionKey, .shift); shown("shift-up") }
            case .osdown: key(125, NSDownArrowFunctionKey, [.shift, .option]); shown("shift-option-down")
            case .osup: key(126, NSUpArrowFunctionKey, [.shift, .option]); shown("shift-option-up")
            case .all: table.selectAll(nil); shown("select-all")
            case .program(let s): table.selectRowIndexes(IndexSet(s), byExtendingSelection: false); shown("app \(s.sorted().map(String.init).joined(separator: " "))")
            }
        }
        print(line)
    }
    run("control", [.click(1), .sdown(2), .sup(1), .down(1)])
    run("out then shift-down", [.click(1), .sdown(1), .command(2), .sdown(3)])
    run("out then shift-up", [.click(5), .sdown(1), .command(5), .sup(3)])
    run("out alone then shift-down", [.click(4), .command(4), .sdown(2)])
    run("out alone then down", [.click(4), .command(4), .down(1)])
    run("out alone then up", [.click(4), .command(4), .up(1)])
    run("out then down", [.click(1), .sdown(2), .command(2), .down(1)])
    run("out then up", [.click(1), .sdown(2), .command(2), .up(1)])
    run("out at the end", [.click(10), .sdown(1), .command(11), .sdown(2)])
    run("out at the top", [.click(0), .sdown(1), .command(0), .sup(2)])
    run("out at the top, shift-down", [.click(0), .sdown(1), .command(0), .sdown(2)])
    run("out at the end, shift-up", [.click(10), .sdown(1), .command(11), .sup(2)])
    run("out then shift-option-down", [.click(1), .sdown(1), .command(2), .osdown])
    run("out then shift-option-up", [.click(8), .sdown(1), .command(8), .osup])
    run("1 to 9 without 5, shift-down", [.click(1), .shift(9), .command(5), .sdown(3)])
    run("1 to 9 without 5, shift-up", [.click(1), .shift(9), .command(5), .sup(3)])
    run("1 to 5 without 5, shift-up", [.click(1), .shift(5), .command(5), .sup(3)])
    run("1 to 5 without 1, shift-down", [.click(1), .shift(5), .command(1), .sdown(3)])
    run("out then shift-click below", [.click(4), .command(5), .command(5), .shift(7)])
    run("out then shift-click above", [.click(4), .command(5), .command(5), .shift(2)])
    run("1 to 9 without 5, shift-click 7", [.click(1), .shift(9), .command(5), .shift(7)])
    run("1 to 9 without 5, shift-click 11", [.click(1), .shift(9), .command(5), .shift(11)])
    run("1 to 9 without 5, shift-click 3", [.click(1), .shift(9), .command(5), .shift(3)])
    run("added then shift-down", [.click(1), .command(5), .sdown(2)])
    run("added beside a block, shift-down", [.click(6), .shift(8), .command(4), .sdown(3)])
    run("select all, then shift-down", [.click(3), .all, .sdown(1)])
    run("select all, then shift-up", [.click(3), .all, .sup(1)])
    run("select all, few rows", [.click(1), .all, .sup(1)], count: 3)
    run("select all, no rows", [.all], count: 0)
    run("block after, down", [.click(1), .shift(9), .command(5), .down(1)])
    run("block after, up", [.click(1), .shift(9), .command(5), .up(1)])
    run("block before, down", [.click(1), .shift(5), .command(5), .down(1)])
    run("block before, up", [.click(1), .shift(5), .command(5), .up(1)])
    run("block before, shift-down", [.click(1), .shift(5), .command(5), .sdown(2)])
    run("block before, shift-click 8", [.click(1), .shift(5), .command(5), .shift(8)])
    run("block before, shift-click 3", [.click(1), .shift(5), .command(5), .shift(3)])
    run("block before, shift-click 0", [.click(1), .shift(5), .command(5), .shift(0)])
    run("block after, shift-click 0", [.click(1), .shift(9), .command(5), .shift(0)])
    run("block after, shift-click 8 then 7", [.click(1), .shift(9), .command(5), .shift(8), .shift(7)])
    run("far after", [.click(1), .command(5), .command(8), .command(5), .sdown(1)])
    run("far after, two blocks", [.click(1), .command(3), .command(7), .command(10), .command(5), .command(5), .sdown(2)])
    run("nearer before", [.click(4), .command(5), .command(10), .command(5), .sdown(1)])
    run("both sides, shift-up", [.click(2), .command(5), .command(8), .command(5), .sup(2)])
    run("far before", [.click(1), .command(3), .command(8), .command(8), .sdown(1)])
    run("far before, shift-up", [.click(1), .command(3), .command(8), .command(8), .sup(1)])
    run("upward block, out in it", [.click(9), .shift(1), .command(5), .sdown(1)])
    run("upward block, out in it, up", [.click(9), .shift(1), .command(5), .sup(1)])
    run("upward block, end out", [.click(5), .shift(1), .command(5), .sdown(2)])
    run("upward block, top out", [.click(5), .shift(1), .command(1), .sup(2)])
    run("select all, down", [.click(3), .all, .down(1)])
    run("select all, up", [.click(3), .all, .up(1)])
    run("select all, shift-click 5", [.click(3), .all, .shift(5)])
    run("select all, command 5, shift-down", [.click(3), .all, .command(5), .sdown(1)])
    run("select all, command 5, shift-up", [.click(3), .all, .command(5), .sup(1)])
    run("select all twice, shift-up", [.click(3), .all, .all, .sup(1)])
    run("range, select all, shift-up", [.click(6), .sup(2), .all, .sup(1)])
    run("select all, shift-option-up", [.click(3), .all, .osup])
    run("nothing, shift-down", [.sdown(2)])
    run("nothing, shift-up", [.sup(2)])
    run("app picks blocks, shift-down", [.program([1, 2, 6, 7]), .sdown(1)])
    run("app picks blocks, shift-up", [.program([1, 2, 6, 7]), .sup(1)])
    run("app picks blocks, down", [.program([1, 2, 6, 7]), .down(1)])
    run("app picks blocks, up", [.program([1, 2, 6, 7]), .up(1)])
    run("app picks blocks, shift-click 4", [.program([1, 2, 6, 7]), .shift(4)])
    run("out alone, shift-click 7", [.click(4), .command(4), .shift(7)])
    run("nothing, shift-click 7", [.shift(7), .sup(1)])
    run("upward out, shift-click 3", [.click(9), .shift(1), .command(5), .shift(3)])
    run("upward out, shift-click 11", [.click(9), .shift(1), .command(5), .shift(11)])
    run("two after, shift-click 6", [.click(1), .command(3), .command(5), .command(7), .command(10), .command(5), .shift(6)])
    run("added at the end of a block, up", [.click(3), .shift(4), .command(5), .sup(2)])
    run("added at the end of a block, down", [.click(3), .shift(4), .command(5), .sdown(1)])
    run("added at the start of a block, up", [.click(6), .shift(8), .command(5), .sup(2)])
    run("added at the start of a block, down", [.click(6), .shift(8), .command(5), .sdown(2)])
    run("added above others, up", [.click(8), .command(3), .sup(2)])
    run("added above others, down", [.click(8), .command(3), .sdown(2)])
    run("added above others, then plain", [.click(8), .command(3), .down(1)])
    run("added under a block above, up", [.click(1), .shift(2), .command(4), .sup(3)])
    run("grows into a block and back", [.click(6), .shift(7), .command(4), .sdown(2), .sup(3)])
    run("shift-click into a block", [.click(6), .shift(8), .command(3), .shift(6)])
    run("shift-click into a block then up", [.click(6), .shift(8), .command(3), .shift(5), .sup(1)])
    run("shift-click 5 beside block then down", [.click(6), .shift(8), .command(3), .shift(5), .sdown(1)])
    run("up through the anchor", [.click(5), .sdown(1), .sup(3), .sdown(2)])
    run("option down then up", [.click(5), .osdown, .osup])
    run("add 5, option down over block", [.click(8), .command(5), .osdown])
    run("out after add up", [.click(8), .sup(2), .command(3), .command(3), .sup(1)])
    run("app picks blocks, shift-click 9", [.program([1, 2, 5, 6, 7]), .shift(9)])
    run("app picks blocks, shift-click 6", [.program([1, 2, 5, 6, 7]), .shift(6)])
    run("app picks blocks, shift-click 0", [.program([1, 2, 5, 6, 7]), .shift(0)])
    run("click, app picks, shift-click 9", [.click(2), .program([1, 2, 5, 6, 7]), .shift(9)])
    run("click, app picks, shift-down", [.click(2), .program([1, 2, 5, 6, 7]), .sdown(1)])
    run("click up, app picks, shift-up", [.click(6), .sup(2), .program([1, 2, 5, 6, 7]), .sup(1)])
    run("fills a gap, up", [.click(3), .command(5), .command(4), .sup(1)])
    run("fills a gap, down", [.click(3), .command(5), .command(4), .sdown(1)])
    run("upward out, down", [.click(9), .shift(1), .command(5), .down(1)])
    run("upward out, up", [.click(9), .shift(1), .command(5), .up(1)])
    run("upward out twice, shift-up", [.click(9), .shift(1), .command(5), .command(7), .sup(1)])
    run("upward, plain down", [.click(6), .sup(2), .down(1)])
    run("upward, plain up", [.click(6), .sup(2), .up(1)])
    run("option down then up then down", [.click(5), .osdown, .osup, .sdown(1), .sup(1)])
    run("option up from the end of a block", [.click(3), .shift(4), .command(5), .osup])
    run("option up after down", [.click(3), .sdown(2), .osup, .sdown(1)])
    run("option down after up", [.click(6), .sup(2), .osdown, .sup(1)])
    run("select all, command 5, shift-click 8", [.click(3), .all, .command(5), .shift(8)])
    run("out, shift-click then shift-down", [.click(1), .shift(9), .command(5), .shift(8), .sdown(1)])
    run("out alone in the middle, shift-click", [.click(4), .command(4), .shift(2)])
}
