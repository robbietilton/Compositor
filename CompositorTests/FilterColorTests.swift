import CoreGraphics
import Testing
@testable import Compositor

/// A filter's colors open the app's color picker, all through the one target: the filter follows the working color,
/// and the picker goes with the filter's panel.
@MainActor struct FilterColorTests {
    private let red = PaletteColor(red: 1, green: 0, blue: 0)

    private func session() throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: 64, height: 64, emptyLayer: true)
        let context = try BrushRaster.context(width: 64, height: 64, mask: false)
        context.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Gray"))
        return session
    }

    /// Opens the picker on `color` and moves it to red, as the panel does.
    private func pickRed(_ color: WritableKeyPath<FilterSettings, AdjustmentColor>, in session: EditorSession) throws {
        session.openFilterColorPicker(color, title: "Test Color")
        let picker = try #require(session.colorPicker)
        #expect(picker.target == .filterColor(color, title: "Test Color"))
        #expect(picker.target.title == "Color Picker (Test Color)")
        picker.hsb.setRGB(red)
        session.previewFilterColor()
        #expect(session.filterEdit?.settings[keyPath: color] == AdjustmentColor(red), "the filter follows the working color")
    }

    @Test(arguments: [
        (FilterKind.vignette, \FilterSettings.vignetteColor),
        (.volumetricLight, \.volumetric.color),
        (.dither, \.dither.dark), (.dither, \.dither.light),
        (.scanlines, \.scanlines.dark), (.scanlines, \.scanlines.light),
        (.gradientMap, \.gradientMap.shadows), (.gradientMap, \.gradientMap.highlights),
    ] as [(FilterKind, WritableKeyPath<FilterSettings, AdjustmentColor>)])
    func thePickersCancelRestoresAndItsOKKeeps(kind: FilterKind, color: WritableKeyPath<FilterSettings, AdjustmentColor>) throws {
        let session = try session()
        // Repeating: no first preview, so Volumetric Light doesn't fetch its depth model.
        session.beginFilter(kind, repeating: true)
        let edit = try #require(session.filterEdit)
        edit.preview = false
        let start = edit.settings[keyPath: color]
        try pickRed(color, in: session)
        session.closeColorPicker(commit: false)
        #expect(edit.settings[keyPath: color] == start)
        try pickRed(color, in: session)
        session.closeColorPicker(commit: true)
        #expect(edit.settings[keyPath: color] == AdjustmentColor(red))
        #expect(session.colorPicker == nil)
        session.cancelFilter()
    }

    /// OK in the panel takes the color still being picked and closes the picker, Volumetric Light's too.
    @Test(arguments: [
        (FilterKind.vignette, \FilterSettings.vignetteColor),
        (.volumetricLight, \.volumetric.color),
    ] as [(FilterKind, WritableKeyPath<FilterSettings, AdjustmentColor>)])
    func thePanelsOKKeepsTheColorAndClosesThePicker(kind: FilterKind, color: WritableKeyPath<FilterSettings, AdjustmentColor>) async throws {
        let session = try session()
        session.filterSettings.volumetric.keepsSubjectClear = false
        session.beginFilter(kind, repeating: true)
        try #require(session.filterEdit).preview = false
        try pickRed(color, in: session)
        await session.commitFilter()
        #expect(session.colorPicker == nil && session.filterEdit == nil)
        #expect(session.filterSettings[keyPath: color] == AdjustmentColor(red))
    }

    @Test func thePanelsCancelRestoresTheColorAndClosesThePicker() throws {
        let session = try session()
        session.beginFilter(.volumetricLight, repeating: true)
        let edit = try #require(session.filterEdit)
        edit.preview = false
        let start = edit.settings.volumetric.color
        try pickRed(\.volumetric.color, in: session)
        session.cancelFilter()
        #expect(session.colorPicker == nil && session.filterEdit == nil)
        #expect(edit.settings.volumetric.color == start && session.filterSettings.volumetric.color == start)
    }

    /// The panel's undo can take a light away while its color is being picked: the color then goes nowhere.
    @Test func aRimLightUndoneWhileItsColorIsPickedIsLeftAlone() throws {
        let session = try session()
        session.beginFilter(.rimLight, repeating: true)
        let edit = try #require(session.filterEdit)
        edit.preview = false
        let first = edit.settings.rimLight.lights[0]
        var settings = edit.settings
        settings.rimLight.lights.append(settings.rimLight.nextLight)
        session.updateFilter(settings, preview: false)
        let added = settings.rimLight.lights[1].id
        session.openFilterColorPicker(\.rimLight[light: added].color, title: "Light 2")
        try #require(session.colorPicker).hsb.setRGB(red)
        session.undoFilterChange()
        session.previewFilterColor()
        session.closeColorPicker(commit: true)
        #expect(edit.settings.rimLight.lights == [first])
        session.cancelFilter()
    }

    @Test func nothingOpensWithoutAFilter() throws {
        let session = try session()
        session.openFilterColorPicker(\.vignetteColor, title: "Vignette Color")
        #expect(session.colorPicker == nil)
    }
}
