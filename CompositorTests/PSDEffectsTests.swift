import AppKit
import Testing
@testable import Compositor

/// A Photoshop layer's effects, and its Fill, come in as Compositor's layer effects.
@MainActor
struct PSDEffectsTests {
    /// Builds descriptors as Photoshop writes them.
    private struct Descriptor {
        var data = Data()
        mutating func u32(_ value: UInt32) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
        mutating func key(_ text: String) {
            if text.count == 4 { u32(0) } else { u32(UInt32(text.count)) }
            data.append(contentsOf: Array(text.utf8))
        }
        mutating func type(_ code: String) { data.append(contentsOf: Array(code.utf8)) }
        mutating func double(_ value: Double) { withUnsafeBytes(of: value.bitPattern.bigEndian) { data.append(contentsOf: $0) } }
        /// A descriptor's header: its empty name, its class and how many items follow.
        mutating func object(_ className: String, count: Int) { u32(0); key(className); u32(UInt32(count)) }
        mutating func bool(_ name: String, _ value: Bool) { key(name); type("bool"); data.append(value ? 1 : 0) }
        mutating func enumeration(_ name: String, _ enumType: String, _ value: String) {
            key(name); type("enum"); key(enumType); key(value)
        }
        mutating func unit(_ name: String, _ unit: String, _ value: Double) { key(name); type("UntF"); type(unit); double(value) }
        mutating func color(_ red: Double, _ green: Double, _ blue: Double) {
            key("Clr "); type("Objc"); object("RGBC", count: 3)
            for (name, value) in [("Rd  ", red), ("Grn ", green), ("Bl  ", blue)] { key(name); type("doub"); double(value) }
        }
        mutating func emptyList(_ name: String) { key(name); type("VlLs"); u32(0) }
    }

    /// An `lfx2` block like the one Photoshop saves for a red outside stroke, with the empty lists of other effects it
    /// writes alongside, and an inner glow that is there but was never turned on.
    private func strokeBlock(enabled: Bool = true, allShown: Bool = true) -> Data {
        var d = Descriptor()
        d.u32(0); d.u32(16)
        d.object("null", count: 6)
        d.unit("Scl ", "#Prc", 200)
        d.bool("masterFXSwitch", allShown)
        d.emptyList("dropShadowMulti")
        d.key("FrFX"); d.type("Objc"); d.object("FrFX", count: 8)
        d.bool("enab", enabled); d.bool("present", true)
        d.enumeration("Styl", "FStl", "OutF")
        d.enumeration("PntT", "FrFl", "SClr")
        d.enumeration("Md  ", "BlnM", "Nrml")
        d.unit("Opct", "#Prc", 44)
        d.unit("Sz  ", "#Pxl", 32)
        d.color(255, 0, 0)
        d.key("IrGl"); d.type("Objc"); d.object("IrGl", count: 4)
        d.bool("enab", false); d.bool("present", false)
        d.unit("blur", "#Pxl", 14)
        d.color(255, 255, 255)
        d.emptyList("solidFillMulti")
        return d.data
    }

    @Test func aStrokeAndZeroFillComeAcross() throws {
        let result = try #require(PSDEffects.parse(extra: ["lfx2": strokeBlock()], fill: 0, globalAngle: 120))
        let stroke = try #require(result.effects.stroke)
        // Its size as Photoshop draws it: the layer style's scale is already in it.
        #expect(stroke.size == 32 && stroke.inside == false && stroke.isEnabled)
        #expect(abs(stroke.opacity - 0.44) < 0.001 && stroke.red == 1 && stroke.green == 0)
        #expect(result.effects.fill?.opacity == 0)
        // An effect Photoshop keeps but that was never added isn't brought in.
        #expect(result.effects.innerGlow == nil && result.notes.isEmpty)
    }

    @Test func effectsTurnedOffStayHidden() throws {
        let off = try #require(PSDEffects.parse(extra: ["lfx2": strokeBlock(enabled: false)], fill: 255, globalAngle: 120))
        #expect(off.effects.stroke?.isEnabled == false && off.effects.fill == nil)
        let allOff = try #require(PSDEffects.parse(extra: ["lfx2": strokeBlock(allShown: false)], fill: 255, globalAngle: 120))
        #expect(allOff.effects.stroke?.isEnabled == false)
    }

    /// Read from a file: the layer keeps its opacity, and its Fill is the Fill effect rather than faded into it.
    @Test func aFileOpensWithItsEffects() async throws {
        let id = UUID()
        var layer = PSDRecord(id: id, name: "Box")
        layer.bounds = CGRect(x: 10, y: 10, width: 20, height: 20)
        let context = try BrushRaster.context(width: 20, height: 20, mask: false)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        layer.image = try #require(context.makeImage())
        let composite = try #require(try BrushRaster.context(width: 40, height: 40, mask: false).makeImage())
        let data = try PSDFixture.data(PSDDocument(width: 40, height: 40, resolution: 72, layers: [layer]), composite: composite,
                                       extras: [id: ["lfx2": strokeBlock(), "iOpa": Data([0, 0, 0, 0])]])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Effects-\(UUID()).psd")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let workspace = ProjectWorkspace()
        await workspace.current.session.importImages([url])
        let imported = try #require(workspace.current.session.document?.layers.first { $0.name == "Box" })
        #expect(imported.opacity == 1)
        #expect(imported.effects?.stroke?.size == 32 && imported.effects?.fill?.opacity == 0)
    }
}
