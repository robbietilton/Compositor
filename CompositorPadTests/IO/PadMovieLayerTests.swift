import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import Compositor

/// Movie layers, which the Mac makes (format 23) and the iPad doesn't: the Mac's project keeps only a bookmark to the
/// movie, so a movie can't go with a project to another device. The iPad shows the frame such a layer was left on, and
/// keeps its link when it saves the project, so the movie is still there back on the Mac that linked it.
@MainActor struct PadMovieLayerTests {
    /// A frame of one color, as a movie layer's image.
    private func frame(width: Int, height: Int) throws -> ImportedImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        return ImportedImage(image: image, thumbnail: image, name: "Clip")
    }

    @Test func aMacProjectsMovieLayerKeepsItsLinkThroughAnIPadSave() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "PadMovieLayerTests \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        // The project as the Mac saves it: a movie layer holding the frame at 1.5 s of a 4 s movie.
        let mac = EditorSession()
        mac.createNewProject(width: 64, height: 48)
        let link = MovieLink(bookmark: Data("a bookmark only the Mac that made it can resolve".utf8), duration: 4, seconds: 1.5)
        mac.insert(try frame(width: 32, height: 24), movie: link)
        let movieID = try #require(mac.activeLayerID)
        let url = folder.appending(path: "Movie.comp")
        try ProjectStore.package(for: try #require(mac.projectSnapshot())).write(to: url, options: [], originalContentsURL: nil)

        let tab = EditorTab()
        _ = try await tab.open(url).value
        let opened = try #require(tab.session.document?.layers.first { $0.id == movieID })
        #expect(opened.movie == link)
        #expect(opened.asset?.image.width == 32)
        #expect(opened.depthLabel == "MOV")

        tab.session.addBlankLayer()
        try await tab.document?.saveNow()
        await tab.close()

        let reopened = try await ProjectStore.shared.load(from: url)
        #expect(reopened.manifest.version == ProjectManifest.current)
        let saved = try #require(reopened.documentLayers.first { $0.id == movieID })
        #expect(saved.movie == link)
        #expect(saved.asset?.image.width == 32)
        #expect(reopened.documentLayers.count == 3)
    }

    /// A movie brought in on the iPad says it can't be, rather than becoming a layer whose movie would stay behind.
    @Test func aMovieIsntBroughtInOnTheIPad() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "PadMovieLayerTests \(UUID().uuidString).mov")
        try Data(count: 64).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = EditorSession()
        session.createNewProject(width: 64, height: 48)
        await session.importImages([url])
        #expect(session.document?.layers.count == 1)
        #expect(session.document?.layers.allSatisfy { $0.movie == nil } == true)
        #expect(session.importError?.contains(url.lastPathComponent) == true)
    }
}
