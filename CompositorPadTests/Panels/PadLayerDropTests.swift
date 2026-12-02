import Testing
import UIKit
@testable import Compositor

/// Dropping a layer row in the Layers panel lands it by how high it's let go, as the Mac's list does since 1.6.12: the
/// gap under a folder's last layer splits into the bottom of the folder and beside it, and the gap over the top of a
/// clipping group into above it, unclipped, and clipped to its base.
@MainActor struct PadLayerDropTests {
    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { subview -> [T] in ((subview as? T).map { [$0] } ?? []) + views(type, in: subview) }
    }

    /// A window with a project of its own, the Layers panel and its list.
    private func shown() async throws -> (window: UIWindow, session: EditorSession, panel: LayersPanelView, list: UICollectionView) {
        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1194, height: 834)
        let controller = EditorWindowController()
        window.rootViewController = UINavigationController(rootViewController: controller)
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        let session = try #require(controller.activeTab?.session)
        session.createNewProject(width: 200, height: 100)
        controller.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let panel = try #require(views(LayersPanelView.self, in: controller.view).first)
        let list = try #require(views(UICollectionView.self, in: panel).first)
        return (window, session, panel, list)
    }

    /// The row of `layer`, laid out, in the list's coordinates.
    private func frame(of layer: UUID, in panel: LayersPanelView, list: UICollectionView) async throws -> CGRect {
        panel.layoutIfNeeded()
        list.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let cell = try #require(views(LayerRowCell.self, in: panel).first { $0.layerID == layer })
        return cell.convert(cell.bounds, to: list)
    }

    /// Drops `id`'s row at `y` in the list.
    private func drop(_ id: UUID, at y: CGFloat, in panel: LayersPanelView, list: UICollectionView) {
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = [id]
        let session = FakeDropSession(items: [item], at: CGPoint(x: list.bounds.midX, y: y), in: list)
        #expect(panel.collectionView(list, dropSessionDidUpdate: session, withDestinationIndexPath: nil).operation == .move)
        panel.collectionView(list, performDropWith: FakeDropCoordinator(session: session))
    }

    private func layer(_ id: UUID, in session: EditorSession) -> ImageLayer? { session.document?.layers.first { $0.id == id } }

    /// Moved on top, then a folder holding Deep, then After: under Deep, nearer it the layer goes in at the bottom of the
    /// folder, and nearer After beside the folder, above After.
    @Test func underAFoldersLastLayerItGoesInOrBesideByHeight() async throws {
        for nearDeep in [true, false] {
            let (window, session, panel, list) = try await shown()
            defer { window.isHidden = true }
            let after = try #require(session.activeLayerID)
            session.addBlankLayer()
            let deep = try #require(session.activeLayerID)
            session.groupSelectedLayers()
            let folder = try #require(layer(deep, in: session)?.parentID)
            session.selectLayers([after], primary: after)
            session.addBlankLayer()
            let moved = try #require(session.activeLayerID)
            _ = session.placeLayer(moved, in: nil, above: folder, atBottom: false)
            #expect(session.layerRows.map(\.layer.id) == [moved, folder, deep, after])

            let deepRow = try await frame(of: deep, in: panel, list: list)
            let afterRow = try await frame(of: after, in: panel, list: list)
            drop(moved, at: nearDeep ? deepRow.maxY - 4 : afterRow.minY + 4, in: panel, list: list)
            #expect(layer(moved, in: session)?.parentID == (nearDeep ? folder : nil), "near Deep: \(nearDeep)")
            #expect(session.layerRows.map(\.layer.id) == [folder, deep, moved, after], "near Deep: \(nearDeep)")
        }
    }

    /// Moved on top, then Above, then Clipped, clipped to Base: over Clipped, nearer Above the layer goes above the group
    /// unclipped, and nearer Clipped it joins the group, clipped to Base.
    @Test func overAClippingGroupItGoesAboveOrJoinsByHeight() async throws {
        for nearClipped in [true, false] {
            let (window, session, panel, list) = try await shown()
            defer { window.isHidden = true }
            let base = try #require(session.activeLayerID)
            session.addBlankLayer()
            let clipped = try #require(session.activeLayerID)
            session.toggleClippingMask(clipped)
            session.addBlankLayer()
            let above = try #require(session.activeLayerID)
            if layer(above, in: session)?.maskSourceID != nil { session.toggleClippingMask(above) }
            session.addBlankLayer()
            let moved = try #require(session.activeLayerID)
            #expect(session.layerRows.map(\.layer.id) == [moved, above, clipped, base])
            #expect(layer(clipped, in: session)?.maskSourceID == base && layer(above, in: session)?.maskSourceID == nil)
            #expect(layer(moved, in: session)?.maskSourceID == nil)

            let aboveRow = try await frame(of: above, in: panel, list: list)
            let clippedRow = try await frame(of: clipped, in: panel, list: list)
            drop(moved, at: nearClipped ? clippedRow.minY + 4 : aboveRow.maxY - 4, in: panel, list: list)
            #expect(session.layerRows.map(\.layer.id) == [above, moved, clipped, base], "near Clipped: \(nearClipped)")
            #expect(layer(moved, in: session)?.maskSourceID == (nearClipped ? base : nil), "near Clipped: \(nearClipped)")
        }
    }
}
