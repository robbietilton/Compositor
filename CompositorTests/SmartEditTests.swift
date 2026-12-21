import AppKit
import Testing
@testable import Compositor

@MainActor struct SmartEditTests {
    /// A linear ramp is unchanged by averaging four neighbors. Its interior crosses
    /// tile boundaries in both directions, with partial tiles at the right and bottom.
    @Test func parallelHealingPreservesRampAcrossTiles() {
        let width = 269, height = 207
        var roles = [UInt8](repeating: 1, count: width * height)
        var values = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let p = y * width + x
                if x > 0 && y > 0 && x < width - 1 && y < height - 1 { roles[p] = 2 }
                for c in 0..<4 { values[p * 4 + c] = Float(x + 2 * y + c) }
            }
        }
        let expected = values
        // Perturb the first pixel of each tile so the sweeps must propagate across seams.
        for y in stride(from: 1, to: height - 1, by: 64) {
            for x in stride(from: 1, to: width - 1, by: 64) {
                for c in 0..<4 { values[(y * width + x) * 4 + c] += 24 }
            }
        }
        // Start at the deepest level to test the sweeps alone, without a coarser initial guess.
        heal_membrane(&values, roles, width, height, 16)
        let error = values.indices.reduce(Float.zero) { max($0, abs(values[$1] - expected[$1])) }
        #expect(error < 0.02)
    }

    /// Extend a sky with a vertical gradient. The selection overlaps the
    /// photo by two pixels, as it would when covering the old crop line.
    @Test func fillBlendsTransparentExtension() {
        let width = 160, height = 112, edge = 44
        var mask = [UInt8](repeating: 0, count: width * height)
        var photo = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let p = y * width + x
                if x < edge { mask[p] = 255 }
                if x < edge - 2 { continue }
                for c in 0..<3 { photo[4 * p + c] = UInt8(40 + y + c * 20 + x / 4) }
                photo[4 * p + 3] = 255
            }
        }
        for seed: UInt32 in [12345, 98765, 13579] {
            var filled = photo
            let status = patch_fill(&filled, width * 4, mask, width, Int32(width), Int32(height), seed)
            #expect(status == 1)
            var jump = 0
            for y in 0..<height {
                let seam = (y * width + edge) * 4, end = (y + 1) * width * 4
                jump += abs(Int(filled[seam]) - Int(filled[seam - 4]))
                #expect(filled[seam..<end] == photo[seam..<end])
            }
            #expect(jump <= height)
            #expect(stride(from: 3, to: filled.count, by: 4).allSatisfy { filled[$0] == 255 })
        }
    }

    @Test func extensionRespectsExclusionsAndPaddedRows() {
        let w = 381, h = 301, stride = w * 4 + 12
        var mask = [UInt8](repeating: 0, count: (w + 3) * h)
        var exclude = [UInt8](repeating: 0, count: w * h)
        var photo = [UInt8](repeating: 0, count: stride * h)
        for y in 0..<h { for x in 0..<w {
            if x < 52 || x >= w - 28 || y < 29 || y >= h - 47 {
                mask[y * (w + 3) + x] = 255
                continue
            }
            let p = y * stride + x * 4
            for c in 0..<3 { photo[p + c] = UInt8((x + 3*y + 12*c) % 200) }
            photo[p + 3] = 255
            if (96..<134).contains(x), (75..<190).contains(y) { exclude[y*w+x] = 255 }
        } }
        var other = photo
        for i in exclude.indices where exclude[i] != 0 {
            other[(i/w) * stride + (i%w) * 4] = 255
        }
        var filled = photo
        for pass in 0...1 {
            var pixels = pass == 0 ? photo : other
            let status = patch_fill_excluding(&pixels, stride, mask, w + 3, Int32(w), Int32(h), 51, exclude)
            #expect(status == 1)
            if pass == 0 { filled = pixels } else { other = pixels }
        }
        var errors = 0
        for y in 0..<h {
            for x in 0..<w {
                let p = y * stride + x * 4
                let expected = mask[y * (w + 3) + x] == 0 ? photo : other
                if filled[p + 3] != 255 || filled[p..<p+4] != expected[p..<p+4] { errors += 1 }
            }
            #expect(filled[y*stride+w*4..<(y+1)*stride].allSatisfy { $0 == 0 })
        }
        #expect(errors == 0)
    }

    @Test func irregularFillKeepsPatchMatchAndHonorsExclusions() {
        let w = 96, h = 80
        var photo = [UInt8](repeating: 255, count: w * h * 4)
        var mask = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w {
            let p = y*w+x
            photo[4*p] = UInt8(x + y)
            if x < 10 + y / 4 {
                mask[p] = 255
                for c in 0..<4 { photo[4*p+c] = 0 }
            }
        } }
        var old = photo, new = photo
        let reference = patch_fill(&old, w*4, mask, w, Int32(w), Int32(h), 17)
        let result = patch_fill_excluding(&new, w*4, mask, w, Int32(w), Int32(h), 17, nil)
        #expect(reference == 1 && result == 1)
        #expect(new == old)
        let all = [UInt8](repeating: 255, count: w*h)
        var unchanged = photo
        let unavailable = patch_fill_excluding(&unchanged, w*4, mask, w, Int32(w), Int32(h), 17, all)
        #expect(unavailable == 0)
        #expect(unchanged == photo)
    }

    @Test func fillContinuesRepeatingTexture() async throws {
        let s = EditorSession(); s.createDocument(width: 80, height: 64)
        let ctx = try BrushRaster.context(width: 80, height: 64, mask: false)
        for x in 0..<80 {
            let value: CGFloat = (x/4)%2 == 0 ? 0.2 : 0.8
            ctx.setFillColor(CGColor(srgbRed: value, green: value, blue: value, alpha: 1))
            ctx.fill(CGRect(x: x, y: 0, width: 1, height: 64))
        }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 32, y: 26, width: 12, height: 10))
        let image = try #require(ctx.makeImage())
        s.insert(ImportedImage(image: image, thumbnail: image, name: "Stripes"))
        s.applySelection(CGPath(rect: CGRect(x: 32, y: 26, width: 12, height: 10), transform: nil), mode: .replace, name: "Select")
        s.beginFilter(.contentAwareFill); await s.commitFilter()
        let result = try #require(s.activeLayer?.asset?.image)
        BrushRaster.draw(result, in: CGRect(x: 0, y: 0, width: 80, height: 64), mask: false, context: ctx)
        let p=ctx.data!.assumingMemoryBound(to: UInt8.self)
        var matching=0
        for y in 26..<36 { for x in 32..<44 {
            if abs(Int(p[y*ctx.bytesPerRow+x*4])-((x/4)%2 == 0 ? 51 : 204)) <= 1 { matching += 1 }
        } }
        #expect(matching >= 114, "Matched \(matching) of 120 texture pixels")
    }

    func fixture() throws -> EditorSession {
        let s = EditorSession(); s.createDocument(width: 64, height: 48)
        let ctx = try BrushRaster.context(width: 64, height: 48, mask: false)
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.6, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 20, y: 16, width: 12, height: 10))
        let image = try #require(ctx.makeImage())
        s.insert(ImportedImage(image: image, thumbnail: image, name: "Object"))
        s.applySelection(CGPath(rect: CGRect(x: 20, y: 16, width: 12, height: 10), transform: nil), mode: .replace, name: "Select")
        return s
    }
    @Test func fillReconstructsBackgroundInsideSelectionAndUndoes() async throws {
        let s = try fixture()
        let original = try #require(s.activeLayer?.asset?.image)
        let count = s.history.undoCount
        #expect(s.canContentAwareFill)
        s.beginFilter(.contentAwareFill)
        await s.commitFilter()
        #expect(s.filterEdit == nil && s.history.undoCount == count + 1)
        let image = try #require(s.activeLayer?.asset?.image)
        let ctx = try BrushRaster.context(width: 64, height: 48, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 48), mask: false, context: ctx)
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<48 { for x in 0..<64 {
            let i = y * ctx.bytesPerRow + x*4
            #expect(abs(Int(p[i])-51)<=1 && abs(Int(p[i+1])-153)<=1 && abs(Int(p[i+2])-204)<=1 && p[i+3]==255)
        } }
        s.undo(); #expect(s.activeLayer?.asset?.image === original)
    }
    @Test func clearingFillExclusionsRecoversWithPreviewOff() async throws {
        let session = try fixture()
        session.beginFilter(.contentAwareFill)
        let edit = try #require(session.filterEdit)
        await edit.previewTask?.value
        var settings = edit.settings
        settings.fillExclusions = [CGRect(x: 0, y: 0, width: 1, height: 1)]
        session.updateFilter(settings, preview: false)
        await edit.previewTask?.value
        #expect(edit.previewError != nil)
        settings.fillExclusions = [CGRect(x: 0, y: 0, width: 0.1, height: 0.1)]
        session.updateFilter(settings, preview: false)
        await session.commitFilter()
        #expect(session.filterEdit == nil)
        #expect(session.filterSettings.fillExclusions.isEmpty)
    }

    @Test func cancelAndNoSourceLeaveOriginalUntouched() async throws {
        let s = try fixture(), original = s.activeLayer?.asset?.image
        s.beginFilter(.contentAwareFill); s.cancelFilter()
        #expect(s.activeLayer?.asset?.image === original)
        s.selectAll(); s.beginFilter(.contentAwareFill)
        await s.filterEdit?.previewTask?.value
        #expect(s.filterEdit?.previewError != nil)
        await s.commitFilter()
        #expect(s.activeLayer?.asset?.image === original)
        s.cancelFilter(); s.deselect()
        #expect(!s.canContentAwareFill)
    }
    @Test func visionRequestRunsOnAnImage() async throws {
        let image = try #require(fixture().activeLayer?.asset?.image)
        do {
            let result = try await Task.detached { try SubjectRemoval.run(image, settings: FilterSettings()) }.value
            #expect(result.width == image.width && result.height == image.height)
        } catch SubjectRemoval.Failure.noSubject {
            // A flat synthetic fixture may correctly contain no recognizable subject.
        }
    }
}
