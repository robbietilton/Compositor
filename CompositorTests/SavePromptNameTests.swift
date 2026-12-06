import AppKit
import Testing
@testable import Compositor

/// Closing an image that was opened but never saved asks about it by the name its tab shows, not Untitled.
@MainActor struct SavePromptNameTests {
    @Test func theClosePromptUsesTheOpenedImagesName() async throws {
        let context = try BrushRaster.context(width: 8, height: 8, mask: false)
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let image = try #require(context.makeImage())
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Beach Day.png")
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)
        let workspace = ProjectWorkspace()
        #expect(workspace.current.controller.savePromptName == "Untitled")
        await workspace.receive([url], into: workspace.current.id)
        #expect(workspace.current.title == "Beach Day")
        #expect(workspace.current.controller.savePromptName == "Beach Day")
    }
}
