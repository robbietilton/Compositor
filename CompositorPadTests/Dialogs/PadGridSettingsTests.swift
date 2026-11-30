import Testing
import UIKit
@testable import Compositor

/// View › Grid Settings… on iPad, as the Mac's panel: every change shows on the canvas at once, OK keeps the settings,
/// and Cancel puts back what was there.
@MainActor struct PadGridSettingsTests {
    /// A window with a 100 × 80 project, its grid at the defaults until the test is done.
    private func window() throws -> (EditorWindowController, EditorSession, restore: () -> Void) {
        let window = EditorWindowController()
        window.loadViewIfNeeded()
        let session = try #require(window.activeTab?.session)
        session.createNewProject(width: 100, height: 80)
        let (grid, appearance, shows) = (session.layoutGrid, session.gridAppearance, session.showsGrid)
        session.layoutGrid = LayoutGrid()
        session.gridAppearance = GridAppearance()
        session.showsGrid = false
        return (window, session, {
            session.layoutGrid = grid
            session.gridAppearance = appearance
            session.showsGrid = shows
        })
    }

    /// Each change shows on the canvas as it's made, the grid shown even while it's off; OK keeps them all.
    @Test func changesShowAtOnceAndOKKeepsThem() throws {
        let (window, session, restore) = try window()
        defer { restore() }
        let dialog = try #require(window.gridSettingsDialog())
        dialog.loadViewIfNeeded()
        #expect(session.visibleGrid?.grid == LayoutGrid())

        dialog.setSpacing(32)
        #expect(session.visibleGrid?.grid == LayoutGrid(spacing: 32, subdivisions: 8))
        #expect(session.layoutGrid == LayoutGrid())
        dialog.setSubdivisions(4)
        dialog.chooseStyle(.dots)
        dialog.setOpacity(80)
        dialog.choosePreset(.cyan)
        let shown = try #require(session.visibleGrid)
        #expect(shown.grid == LayoutGrid(spacing: 32, subdivisions: 4))
        #expect(shown.appearance.style == .dots && shown.appearance.opacity == 80 && shown.appearance.preset == .cyan)
        #expect(dialog.note.text == "A subdivision every 8 pixels.")

        dialog.confirm()
        #expect(session.gridPreview == nil)
        #expect(session.layoutGrid == LayoutGrid(spacing: 32, subdivisions: 4))
        #expect(session.gridAppearance.style == .dots && session.gridAppearance.opacity == 80 && session.gridAppearance.preset == .cyan)
        // Off again, as it was: the settings are kept for when it's shown.
        #expect(session.visibleGrid == nil)
    }

    /// Cancel puts back what was there.
    @Test func cancelPutsBackWhatWasThere() throws {
        let (window, session, restore) = try window()
        defer { restore() }
        session.showsGrid = true
        let dialog = try #require(window.gridSettingsDialog())
        dialog.loadViewIfNeeded()
        dialog.setSpacing(16)
        dialog.choosePreset(.black)
        #expect(session.visibleGrid?.grid.spacing == 16)
        dialog.cancel()
        #expect(session.gridPreview == nil)
        #expect(session.visibleGrid?.grid == LayoutGrid() && session.visibleGrid?.appearance == GridAppearance())
    }

    /// More subdivisions than pixels between gridlines can't be used: OK is dimmed, the canvas keeps the last grid that
    /// could, and the note says what can.
    @Test func aGridThatCantBeUsedIsntShownOrKept() throws {
        let (window, session, restore) = try window()
        defer { restore() }
        let dialog = try #require(window.gridSettingsDialog())
        dialog.loadViewIfNeeded()
        dialog.setSpacing(4)
        #expect(!dialog.confirmButton.isEnabled)
        #expect(session.visibleGrid?.grid == LayoutGrid())
        #expect(dialog.note.textColor == .systemOrange)
        dialog.confirm()
        #expect(session.gridPreview != nil)
        dialog.setSubdivisions(2)
        #expect(dialog.confirmButton.isEnabled)
        #expect(session.visibleGrid?.grid == LayoutGrid(spacing: 4, subdivisions: 2))
        dialog.cancel()
    }

    /// A color picked in the well is the Custom color; Restore Defaults puts back the Mac's defaults but keeps it for
    /// Custom.
    @Test func aPickedColorIsCustomAndDefaultsKeepIt() throws {
        let (window, session, restore) = try window()
        defer { restore() }
        let dialog = try #require(window.gridSettingsDialog())
        dialog.loadViewIfNeeded()
        dialog.pickCustomColor(UIColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1))
        let picked = try #require(session.visibleGrid?.appearance)
        #expect(picked.preset == .custom && picked.color == PaletteColor(red: 1, green: 0.5, blue: 0))
        dialog.setSpacing(10)
        dialog.chooseStyle(.dashedLines)
        dialog.restoreDefaults()
        let restored = try #require(session.visibleGrid)
        #expect(restored.grid == LayoutGrid())
        #expect(restored.appearance.preset == .lightGray && restored.appearance.style == .lines && restored.appearance.opacity == 45)
        #expect(restored.appearance.customColor == PaletteColor(red: 1, green: 0.5, blue: 0))
        dialog.cancel()
    }

    /// View › Grid Settings… opens it over the canvas, as a popover, from the menu bar.
    @Test func theMenuOpensIt() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let shown = UIWindow(windowScene: scene)
        shown.frame = CGRect(x: 0, y: 0, width: 1194, height: 834)
        let (window, session, restore) = try window()
        defer {
            restore()
            shown.isHidden = true
        }
        shown.rootViewController = window
        shown.makeKeyAndVisible()
        window.view.layoutIfNeeded()
        let bar = MenuBarModel.built(by: AppDelegate())
        let command = try #require(bar.menu(titled: "View")?.commands.first { $0.title == "Grid Settings…" })
        #expect(window.canPerformAction(command.action, withSender: command))
        window.perform(command.action, with: command)
        for _ in 0..<100 where window.presentedViewController?.isBeingPresented != false { try await Task.sleep(for: .milliseconds(20)) }
        let dialog = try #require(window.presentedViewController as? GridSettingsController)
        #expect(dialog.modalPresentationStyle == .popover)
        #expect(session.gridPreview != nil)
        // Nothing else over it meanwhile.
        #expect(!window.canPerformAction(command.action, withSender: command))
        dialog.cancel()
        for _ in 0..<100 where window.presentedViewController != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(window.presentedViewController == nil && session.gridPreview == nil)
    }
}
