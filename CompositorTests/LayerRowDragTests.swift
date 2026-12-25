import AppKit
import SwiftUI
import Testing
@testable import Compositor

/// The Layers list draws its own row drag: the picked-up row stays within the list, so dragged up over the blend and
/// opacity controls it waits at the top, and a release there puts the layer first; out of the panel, it hands over to
/// an ordinary drag. Driven here by real mouse events, as a hand would.
@MainActor struct LayerRowDragTests {
    private struct Rig {
        let session: EditorSession
        let window: NSWindow
        let host: NSView
        let table: LayerTableView
    }

    private func rig(layers: Int = 3, prepare: (EditorSession) -> Void = { _ in }) throws -> Rig {
        let session = EditorSession()
        session.createDocument(width: 400, height: 300)
        for _ in 0..<layers { session.addBlankLayer() }
        prepare(session)
        let host = NSHostingView(rootView: LayersPanel(session: session))
        host.frame = CGRect(x: 0, y: 0, width: 261, height: 600)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(white: 0.13, alpha: 1)
        window.contentView = host
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        session.layersPanelFrame = CGRect(origin: .zero, size: host.frame.size)
        // The controls' place, as the panel reports it once laid out.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap { descendants($0) } }
        let table = try #require(descendants(host).compactMap { $0 as? LayerTableView }.first)
        // On a slow machine the panel can still be settling here: the points a test works out from the rows would be
        // stale by the drag, whose first drawing finishes the layout, and every step would land past the last row.
        // So the rows' place in the window must hold still, drawn, a few times running.
        func place() -> NSRect {
            window.displayIfNeeded()
            return table.numberOfRows > 0 ? table.convert(table.rect(ofRow: table.numberOfRows - 1), to: nil) : .zero
        }
        var last = place(), still = 0
        let deadline = Date(timeIntervalSinceNow: 2)
        while still < 3, Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
            let now = place()
            still = now == last ? still + 1 : 0
            last = now
        }
        return Rig(session: session, window: window, host: host, table: table)
    }

    private func mouse(_ type: NSEvent.EventType, _ point: NSPoint, in window: NSWindow, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                        pressure: type == .leftMouseUp ? 0 : 1))
    }

    /// The middle of row `row`, in window coordinates.
    private func middle(of row: Int, in table: NSTableView) -> NSPoint {
        let frame = table.rect(ofRow: row)
        return table.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
    }

    private func names(_ session: EditorSession) -> [String] { session.filteredLayerRows.map(\.layer.name) }

    private func picture(of view: NSView) -> Data? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    @Test func draggedUpOverTheBlendAndOpacityControlsItWaitsAtTheTopAndGoesFirst() throws {
        let rig = try rig()
        defer { rig.window.orderOut(nil); LayerTableView.rowDragStepForTesting = nil }
        let before = names(rig.session)
        #expect(before.count == 3)
        let start = middle(of: 2, in: rig.table)
        // Up the list, then on up over the controls above it (window y grows upward).
        // The list's top edge and the panel's, in window coordinates: the drag ends between them, over the controls.
        let scroll = try #require(rig.table.enclosingScrollView)
        let listTop = scroll.convert(NSPoint(x: 0, y: scroll.isFlipped ? 0 : scroll.bounds.maxY), to: nil).y
        let controls = listTop + 45
        #expect(controls < rig.host.frame.height - 20, "the controls are above the list")
        let path = [start.y + 10, start.y + 40, listTop - 10, listTop + 15, controls, controls]
        var steps: [(top: CGFloat, listTop: CGFloat, target: Int?, pointerAboveList: Bool)] = []
        var shots: [Data] = []
        LayerTableView.rowDragStepForTesting = { table, picture, target in
            let scroll = table.enclosingScrollView!
            let pictureTop = picture.convert(NSPoint(x: 0, y: picture.isFlipped ? 0 : picture.bounds.maxY), to: nil).y
            let listTop = scroll.convert(NSPoint(x: 0, y: scroll.isFlipped ? 0 : scroll.bounds.maxY), to: nil).y
            let pointer = NSEvent.mouseLocation // not used; pointer is from the events
            _ = pointer
            steps.append((pictureTop, listTop, target?.row, false))
            if let data = self.picture(of: rig.host) { shots.append(data) }
        }
        for y in path { NSApp.postEvent(try mouse(.leftMouseDragged, NSPoint(x: start.x, y: y), in: rig.window), atStart: false) }
        NSApp.postEvent(try mouse(.leftMouseUp, NSPoint(x: start.x, y: path.last!), in: rig.window), atStart: false)
        var handedOver = false
        rig.table.beginsOutsideDrag = { _, _, _, _, _ in handedOver = true }
        rig.table.mouseDown(with: try mouse(.leftMouseDown, start, in: rig.window))
        #expect(!handedOver, "it left the list for an ordinary drag while still over the panel")
        #expect(steps.count >= 4, "the drag never ran: \(steps.count) steps")
        // Window y grows upward: over the controls the row's picture has followed the pointer up past the list's top.
        #expect((steps.last?.top ?? 0) > (steps.last?.listTop ?? 0), "the picture should follow up over the controls")
        #expect(steps.last?.target == 0, "over the controls it should land first, not \(String(describing: steps.last?.target))")
        let after = names(rig.session)
        #expect(after.first == before[2], "the dragged layer should be first: \(after)")
        for (index, data) in shots.enumerated() where index == 1 || index == 3 || index == shots.count - 1 {
            Attachment.record(data, named: "drag-step-\(index).png")
        }
    }

    /// The gap over the top of a clipping group is split: nearer the row above, the dropped layer goes above the group
    /// unclipped; nearer the group, it joins it, clipped to its base.
    @Test func theGapOverAClippingGroupSaysWhichSideTheLayerLands() throws {
        for (fraction, clipped) in [(0.25, false), (0.75, true)] {
            // Top down: Layer 4, Layer 3 clipped to Layer 2, Layer 2, Layer 1.
            let rig = try rig(layers: 4) { session in
                let third = session.document!.layers[2].id
                session.toggleClippingMask(third)
            }
            defer { rig.window.orderOut(nil) }
            // Never the system's drag, which waits on a real mouse.
            rig.table.beginsOutsideDrag = { _, _, _, _, _ in }
            try #require(rig.table.numberOfRows == 4, "the list shows every layer before the drag")
            let rows = rig.session.filteredLayerRows.map(\.layer)
            #expect(rows.map(\.name) == ["Layer 4", "Layer 3", "Layer 2", "Layer 1"])
            let base = rows[2].id
            #expect(rows[1].maskSourceID == base)
            let dragged = rows[3].id
            let start = middle(of: 3, in: rig.table)
            // Between the middles of Layer 4 and Layer 3, in list coordinates (y down), then in the window's.
            let top = rig.table.rect(ofRow: 0).midY, bottom = rig.table.rect(ofRow: 1).midY
            let point = rig.table.convert(NSPoint(x: rig.table.rect(ofRow: 0).midX, y: top + (bottom - top) * fraction), to: nil)
            NSApp.postEvent(try mouse(.leftMouseDragged, NSPoint(x: start.x, y: start.y + 20), in: rig.window), atStart: false)
            NSApp.postEvent(try mouse(.leftMouseDragged, point, in: rig.window), atStart: false)
            NSApp.postEvent(try mouse(.leftMouseUp, point, in: rig.window), atStart: false)
            rig.table.mouseDown(with: try mouse(.leftMouseDown, start, in: rig.window))
            #expect(names(rig.session) == ["Layer 4", "Layer 1", "Layer 3", "Layer 2"])
            let landed = rig.session.document?.layers.first { $0.id == dragged }
            #expect(landed?.maskSourceID == (clipped ? base : nil), "at \(fraction) of the gap")
        }
    }

    @Test func aboveTheControlsItBecomesAnOrdinaryDrag() throws {
        let rig = try rig()
        defer { rig.window.orderOut(nil) }
        #expect(!rig.session.layerControlsFrame.isEmpty, "the panel reported where its controls are")
        let before = names(rig.session)
        var handedOver = false
        rig.table.beginsOutsideDrag = { _, _, _, _, _ in handedOver = true }
        let start = middle(of: 1, in: rig.table)
        // The controls' top edge, in window coordinates (y up), and a little above it.
        let above = rig.host.frame.height - rig.session.layerControlsFrame.minY + 12
        NSApp.postEvent(try mouse(.leftMouseDragged, NSPoint(x: start.x, y: start.y + 30), in: rig.window), atStart: false)
        NSApp.postEvent(try mouse(.leftMouseDragged, NSPoint(x: start.x, y: above), in: rig.window), atStart: false)
        rig.table.mouseDown(with: try mouse(.leftMouseDown, start, in: rig.window))
        #expect(handedOver)
        #expect(names(rig.session) == before)
    }

    /// Once a drag has left for the system's (above the controls) and comes back over them, the controls hand it to the
    /// list as at its top: a release there puts the layer first.
    @Test func aDragComingBackOverTheControlsGoesFirst() throws {
        let rig = try rig()
        defer { rig.window.orderOut(nil) }
        let dragged = rig.session.filteredLayerRows[2].layer
        rig.session.layerDragIsOutside = true
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        rig.host.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap { descendants($0) } }
        let forwarder = try #require(descendants(rig.host).compactMap { $0 as? LayerDropForwarder.ForwardingView }.first,
                                     "the controls take a returning drag")
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("layer-drag-test-\(UUID().uuidString)"))
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(dragged.id.uuidString, forType: NativeLayerList.Coordinator.layerType)
        pasteboard.writeObjects([item])
        let location = forwarder.convert(NSPoint(x: forwarder.bounds.midX, y: forwarder.bounds.midY), to: nil)
        let drag = FakeDrag(pasteboard: pasteboard, source: rig.table, location: location, window: rig.window)
        #expect(forwarder.draggingEntered(drag) == .move)
        #expect(forwarder.draggingUpdated(drag) == .move)
        #expect(forwarder.prepareForDragOperation(drag))
        #expect(forwarder.performDragOperation(drag))
        #expect(rig.session.filteredLayerRows.first?.layer.id == dragged.id, "the layer should be first: \(names(rig.session))")
        rig.session.layerDragIsOutside = false
    }

    @Test func aClickWithoutMovingStillSelectsAndMovesNothing() throws {
        let rig = try rig()
        defer { rig.window.orderOut(nil) }
        let before = names(rig.session)
        let point = middle(of: 1, in: rig.table)
        NSApp.postEvent(try mouse(.leftMouseUp, point, in: rig.window), atStart: false)
        rig.table.mouseDown(with: try mouse(.leftMouseDown, point, in: rig.window))
        #expect(names(rig.session) == before)
        #expect(rig.table.selectedRowIndexes == IndexSet(integer: 1))
    }

    /// Option-dragging a layer from low on its row, where an Option-click clips, and letting go of Option a moment
    /// before the button, still drops a copy right above it; an Option-click there still clips.
    @Test func anOptionDragFromLowOnTheRowStillDuplicates() throws {
        let rig = try rig()
        defer { rig.window.orderOut(nil) }
        let original = try #require(rig.session.filteredLayerRows[1].layer)
        let frame = rig.table.rect(ofRow: 1)
        let low = rig.table.convert(NSPoint(x: frame.midX, y: frame.maxY - 3), to: nil)
        let above = rig.table.convert(NSPoint(x: frame.midX, y: frame.minY + 3), to: nil)
        // What the drag did at each step, reported if it lands wrong: it has, now and then, on CI alone.
        var steps: [String] = []
        LayerTableView.rowDragStepForTesting = { table, _, target in
            let pointer = table.convert(NSApp.currentEvent?.locationInWindow ?? .zero, from: nil)
            steps.append("aim \(target.map { String($0.row) } ?? "none") at y \(pointer.y) in \(table.enclosingScrollView?.contentView.bounds ?? .zero)")
        }
        LayerTableView.rowDragEndForTesting = { steps.append($0) }
        defer { LayerTableView.rowDragStepForTesting = nil; LayerTableView.rowDragEndForTesting = nil }
        let before = names(rig.session)
        NSApp.postEvent(try mouse(.leftMouseDragged, NSPoint(x: low.x, y: low.y + 5), in: rig.window, flags: .option), atStart: false)
        NSApp.postEvent(try mouse(.leftMouseDragged, above, in: rig.window, flags: .option), atStart: false)
        NSApp.postEvent(try mouse(.leftMouseUp, above, in: rig.window), atStart: false)
        rig.table.mouseDown(with: try mouse(.leftMouseDown, low, in: rig.window, flags: .option))
        let rows = rig.session.filteredLayerRows.map(\.layer)
        #expect(rows.count == 4, "a copy was made")
        #expect(rows[2].id == original.id && rows[1].id != original.id,
                "right above the original: \(before) became \(rows.map(\.name)); pressed at y \(rig.table.convert(low, from: nil).y), \(steps); visible \(rig.table.visibleRect)")
        #expect(rows.allSatisfy { $0.maskSourceID == nil }, "and nothing was clipped")

        // A click there, without moving, clips the layer to the one below.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        #expect(rig.table.displayedRows.count == 4)
        let clicked = try #require(rig.table.displayedRows[2])
        let strip = rig.table.convert(NSPoint(x: rig.table.rect(ofRow: 2).midX, y: rig.table.rect(ofRow: 2).maxY - 3), to: nil)
        NSApp.postEvent(try mouse(.leftMouseUp, strip, in: rig.window, flags: .option), atStart: false)
        rig.table.mouseDown(with: try mouse(.leftMouseDown, strip, in: rig.window, flags: .option))
        #expect(rig.session.document?.layers.first { $0.id == clicked.id }?.maskSourceID != nil)
    }

    /// Option-dragging a base and the layer clipped to it to just above them copies the stack: the base's copy a base,
    /// the clipped copy clipped to it.
    @Test func optionDraggingAClippingStackCopiesIt() throws {
        let rig = try rig(layers: 2)
        defer { rig.window.orderOut(nil) }
        let base = try #require(rig.session.document?.layers[0].id), clipped = try #require(rig.session.document?.layers[1].id)
        #expect(rig.session.linkMask(source: base, target: clipped))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        let coordinator = try #require(rig.table.delegate as? NativeLayerList.Coordinator)
        #expect(coordinator.drop([clipped, base], at: 0, intoFolder: false, copying: true))
        let layers = try #require(rig.session.document?.layers)
        #expect(layers.count == 4)
        #expect(layers[1].maskSourceID == base)
        #expect(layers[2].maskSourceID == nil, "the base's copy is a base")
        #expect(layers[3].maskSourceID == layers[2].id, "the clipped copy is clipped to it")
    }

    /// A letter typed with the list holding the keys is a shortcut, never a jump to the layer whose name starts with it:
    /// F, Toggle Fullscreen, used to select a folder called "Folder 1".
    @Test func lettersDontJumpToALayersName() throws {
        let rig = try rig { session in
            if let index = session.document?.layers.indices.first { session.document?.layers[index].name = "Folder 1" }
        }
        defer { rig.window.orderOut(nil) }
        let point = middle(of: 0, in: rig.table)
        NSApp.postEvent(try mouse(.leftMouseUp, point, in: rig.window), atStart: false)
        rig.table.mouseDown(with: try mouse(.leftMouseDown, point, in: rig.window))
        let selected = rig.table.selectedRowIndexes
        for key in ["f", "k", "q"] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: rig.window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: key == "f" ? 3 : key == "k" ? 40 : 12))
            rig.table.keyDown(with: event)
        }
        #expect(rig.table.selectedRowIndexes == selected)
        #expect(rig.table.allowsTypeSelect == false)
    }

    @Test func leavingThePanelHandsOverToAnOrdinaryDrag() throws {
        let rig = try rig()
        defer { rig.window.orderOut(nil) }
        let before = names(rig.session)
        var handedOver: [UUID]?
        rig.table.beginsOutsideDrag = { _, ids, _, _, _ in handedOver = ids }
        let start = middle(of: 1, in: rig.table)
        NSApp.postEvent(try mouse(.leftMouseDragged, NSPoint(x: start.x - 20, y: start.y), in: rig.window), atStart: false)
        NSApp.postEvent(try mouse(.leftMouseDragged, NSPoint(x: -30, y: start.y), in: rig.window), atStart: false)
        rig.table.mouseDown(with: try mouse(.leftMouseDown, start, in: rig.window))
        #expect(handedOver == [rig.session.filteredLayerRows[1].layer.id])
        #expect(names(rig.session) == before, "nothing moves within the list")
    }
}

/// A drag, made up for a test: the list's own, carrying `pasteboard`, at `location` in `window`.
private final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingSource: Any?
    let draggingLocation: NSPoint
    let draggingDestinationWindow: NSWindow?
    init(pasteboard: NSPasteboard, source: Any?, location: NSPoint, window: NSWindow) {
        draggingPasteboard = pasteboard; draggingSource = source; draggingLocation = location; draggingDestinationWindow = window
    }
    var draggingSourceOperationMask: NSDragOperation { [.move, .copy] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
