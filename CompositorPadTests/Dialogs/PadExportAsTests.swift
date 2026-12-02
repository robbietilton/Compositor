import CoreGraphics
import ImageIO
import Testing
import UIKit
@testable import Compositor

/// File › Export As… on iPad, as the Mac's sheet: JPEG and PNG side by side and the other formats in a menu beside
/// them, each showing the settings it reads; a size that keeps the canvas's proportions; and the format, which the next
/// Export As opens on, and the name the file starts with.
@MainActor struct PadExportAsTests {
    /// A 64 × 48 image, clear but for an opaque red quarter.
    private func raster() throws -> ExportRaster {
        let context = try BrushRaster.context(width: 64, height: 48, mask: false)
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        return ExportRaster(image: try #require(context.makeImage()))
    }

    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { subview -> [T] in ((subview as? T).map { [$0] } ?? []) + views(type, in: subview) }
    }

    /// Whether `view` shows: neither it nor any view around it hidden.
    private func shows(_ view: UIView) -> Bool {
        var next: UIView? = view
        while let current = next {
            if current.isHidden { return false }
            next = current.superview
        }
        return true
    }

    /// A dialog on `format`, laid out, its first encoding done.
    private func dialog(_ format: ExportFormat, shared: @escaping (Data, ExportFormat) -> Void = { _, _ in }) async throws -> ExportAsController {
        let dialog = ExportAsController(raster: try raster(), format: format, share: { shared($0, $1); return nil }, cancelled: {})
        dialog.loadViewIfNeeded()
        dialog.view.frame = CGRect(x: 0, y: 0, width: 660, height: 680)
        dialog.view.layoutIfNeeded()
        await dialog.encoding?.value
        return dialog
    }

    /// Chooses `format` as a finger does: a segment for JPEG and PNG, the More menu for the rest.
    private func choose(_ format: ExportFormat, in dialog: ExportAsController) throws {
        if format == .jpeg || format == .png {
            let segments = try #require(views(UISegmentedControl.self, in: dialog.view).first)
            segments.selectedSegmentIndex = format == .jpeg ? 0 : 1
            segments.sendActions(for: .valueChanged)
        } else {
            let items = try #require(dialog.moreButton.menu).children.compactMap { $0 as? UIAction }
            try #require(items.first { $0.title == format.rawValue }, "\(format)").performWithSender(nil, target: nil)
        }
    }

    /// Each format is written as itself, showing the settings it reads, as the Mac's sheet: Quality for JPEG, the color
    /// under transparent areas for JPEG and PDF, the page for PDF; and the line under them says what's kept.
    @Test(arguments: [(ExportFormat.jpeg, [UInt8]([0xFF, 0xD8])), (.png, [0x89, 0x50, 0x4E, 0x47]), (.tiff, [0x4D, 0x4D]),
                      (.pdf, Array("%PDF".utf8))])
    func eachFormatIsWrittenAsItself(_ format: ExportFormat, _ signature: [UInt8]) async throws {
        let dialog = try await dialog(format == .jpeg ? .png : .jpeg)
        try choose(format, in: dialog)
        #expect(dialog.format == format)
        await dialog.encoding?.value
        let result = try #require(dialog.result)
        let tiff = signature == [0x4D, 0x4D]
        #expect(tiff ? result.data.starts(with: [0x4D, 0x4D]) || result.data.starts(with: [0x49, 0x49]) : result.data.starts(with: signature),
                "\(format)")
        #expect(dialog.isReady && result.settings.format == format)

        let quality = try #require(views(SliderField.self, in: dialog.view).first)
        let background = try #require(views(UIColorWell.self, in: dialog.view).first)
        let labels = views(UILabel.self, in: dialog.view)
        let page = labels.first { $0.text?.hasSuffix("in at 72 DPI") == true }
        #expect(shows(quality) == (format == .jpeg))
        #expect(shows(background) == (format == .jpeg || format == .pdf))
        #expect(page.map(shows) == (format == .pdf), "\(page?.text ?? "no page")")
        if format == .pdf { #expect(page?.text == "0.89 × 0.67 in at 72 DPI") }
        let summary = format == .png || format == .tiff ? "Transparency kept · sRGB" : "sRGB"
        #expect(labels.contains { $0.text == summary && shows($0) }, "\(format)")
    }

    /// The formats past JPEG and PNG are in a menu beside them, which takes the chosen one's name, the segments then
    /// choosing neither, as the Mac's menu does.
    @Test func theMoreMenuTakesTheChosenFormatsName() async throws {
        let dialog = try await dialog(.jpeg)
        let segments = try #require(views(UISegmentedControl.self, in: dialog.view).first)
        #expect(dialog.moreButton.configuration?.title == "More" && segments.selectedSegmentIndex == 0)
        let titles = try #require(dialog.moreButton.menu).children.map(\.title)
        #expect(titles == ["TIFF", "PDF"])

        try choose(.pdf, in: dialog)
        #expect(dialog.moreButton.configuration?.title == "PDF" && segments.selectedSegmentIndex == UISegmentedControl.noSegment)
        let pdf = try #require(dialog.moreButton.menu).children.compactMap { $0 as? UIAction }.first { $0.title == "PDF" }
        #expect(pdf?.state == .on)
        try choose(.png, in: dialog)
        #expect(dialog.moreButton.configuration?.title == "More" && segments.selectedSegmentIndex == 1)
    }

    /// The pixel size of the image in `data`.
    private func pixels(of data: Data) throws -> (Int, Int) {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (try #require(properties[kCGImagePropertyPixelWidth] as? Int), try #require(properties[kCGImagePropertyPixelHeight] as? Int))
    }

    /// A width or a height sets the other, keeping the canvas's proportions, as does a scale from the menu beside them;
    /// the file is written at that size, and never smaller than a pixel a side.
    @Test func theSizeKeepsTheProportions() async throws {
        let dialog = try await dialog(.png)
        let scale = try #require(views(PopUpButton.self, in: dialog.view).first)
        #expect(scale.configuration?.title == "100%")
        dialog.setWidth(32)
        #expect((dialog.settings.width, dialog.settings.height) == (32, 24))
        #expect(scale.configuration?.title == "50%")
        dialog.setHeight(96)
        #expect((dialog.settings.width, dialog.settings.height) == (128, 96))

        let items = try #require(scale.menu).children.flatMap { ($0 as? UIMenu)?.children ?? [$0] }.compactMap { $0 as? UIAction }
        #expect(items.map(\.title) == ["25%", "50%", "75%", "100%", "200%"])
        try #require(items.first { $0.title == "75%" }).performWithSender(nil, target: nil)
        #expect((dialog.settings.width, dialog.settings.height) == (48, 36))
        // The file made before is let go as the next is made, so a large project holds one at a time.
        #expect(!dialog.isReady && dialog.result == nil)
        await dialog.encoding?.value
        #expect(try pixels(of: try #require(dialog.result?.data)) == (48, 36))
        let fields = views(UITextField.self, in: dialog.view).map(\.text)
        #expect(fields.contains("48") && fields.contains("36"))

        dialog.setWidth(0)
        #expect(dialog.settings.width >= 1 && dialog.settings.height >= 1)
    }

    // MARK: The formats that read the layers

    /// A 64 × 48 project with a layer, and what `build` adds, as an export takes it.
    private func project(_ build: (EditorSession) throws -> Void = { _ in }) throws -> ProjectSnapshot {
        let session = EditorSession()
        _ = session.createNewProject(width: 64, height: 48)
        try build(session)
        return try #require(session.projectSnapshot())
    }

    /// A 64 × 48 layer named `name`, filled with `gray`.
    private func layer(_ name: String, gray: CGFloat) throws -> ImportedImage {
        let context = try BrushRaster.context(width: 64, height: 48, mask: false)
        context.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let image = try #require(context.makeImage())
        return ImportedImage(image: image, thumbnail: image, name: name)
    }

    /// A 16-bit layer of a gray ramp a few 8-bit steps wide.
    private func deepLayer() throws -> ImportedImage {
        let context = try DeepLayer.context(width: 64, height: 48)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        for y in 0..<48 { for x in 0..<64 {
            let value = UInt16(((100 + 4 * Double(x) / 63) / 255 * 65535).rounded()), i = (y * 64 + x) * 4
            pixels[i] = value; pixels[i + 1] = value; pixels[i + 2] = value; pixels[i + 3] = 65535
        } }
        return try DeepLayer.asset(try #require(context.makeImage()), name: "16-Bit")
    }

    /// An HDR layer: a gray ramp in linear light rising to four times white.
    private func hdrLayer() throws -> ImportedImage {
        var floats = [Float](repeating: 1, count: 64 * 48 * 4)
        for y in 0..<48 { for x in 0..<64 {
            let value = Float(x) / 63 * 4, i = (y * 64 + x) * 4
            floats[i] = value; floats[i + 1] = value; floats[i + 2] = value
        } }
        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        let provider = try #require(CGDataProvider(data: data as CFData))
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue)
        let image = try #require(CGImage(width: 64, height: 48, bitsPerComponent: 32, bitsPerPixel: 128, bytesPerRow: 64 * 16,
            space: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, bitmapInfo: info, provider: provider, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent))
        return try DeepLayer.wideAsset(image, name: "HDR")
    }

    /// A dialog on `format` for `snapshot`, laid out, its first encoding done.
    private func dialog(_ format: ExportFormat, for snapshot: ProjectSnapshot,
                        shared: @escaping (Data, ExportFormat) -> Void = { _, _ in }) async throws -> ExportAsController {
        let sources = ExportAsController.Sources(raster: try await ImageExporter.shared.render(snapshot), snapshot: snapshot)
        let dialog = ExportAsController(sources: sources, format: format, share: { shared($0, $1); return nil }, cancelled: {})
        dialog.loadViewIfNeeded()
        dialog.view.frame = CGRect(x: 0, y: 0, width: 660, height: 720)
        dialog.view.layoutIfNeeded()
        await dialog.encoding?.value
        return dialog
    }

    private func moreTitles(_ dialog: ExportAsController) throws -> [String] { try #require(dialog.moreButton.menu).children.map(\.title) }

    /// Whether `text` is on a label that shows.
    private func showsLabel(_ text: String, in dialog: ExportAsController) -> Bool {
        views(UILabel.self, in: dialog.view).contains { $0.text == text && shows($0) }
    }

    /// The formats that read the layers come with the project, as on the Mac: GIF, Channel Pack and PSD, and EXR only with
    /// an HDR layer, the only format that keeps light brighter than white.
    @Test func theLayersFormatsComeWithTheProject() async throws {
        #expect(try moreTitles(try await dialog(.png)) == ["TIFF", "PDF"])
        let eight = try project()
        #expect(try moreTitles(try await dialog(.png, for: eight)) == ["TIFF", "PDF", "GIF", "Channel Pack", "PSD"])
        let hdr = try project { $0.insert(try hdrLayer()) }
        #expect(try moreTitles(try await dialog(.png, for: hdr)) == ["TIFF", "PDF", "GIF", "EXR", "Channel Pack", "PSD"])
        #expect(ExportAsController.Sources.offered(.exr, for: eight) == .png)
        #expect(ExportAsController.Sources.offered(.exr, for: hdr) == .exr)
        #expect(ExportAsController.Sources.offered(.psd, for: nil) == .png)
    }

    /// PSD keeps the layers at the document's size, so the size row goes; the line under it says what Photoshop gets
    /// otherwise than Compositor has it.
    @Test func psdKeepsTheLayersAtTheDocumentsSize() async throws {
        let snapshot = try project { session in
            session.insert(try layer("Gray", gray: 0.5))
            session.addAdjustment(.levels)
        }
        let dialog = try await dialog(.png, for: snapshot)
        dialog.setWidth(32)
        try choose(.psd, in: dialog)
        await dialog.encoding?.value
        let data = try #require(dialog.result?.data)
        #expect(data.starts(with: Array("8BPS".utf8)))
        let columns = data[18..<22].reduce(0) { $0 << 8 | Int($1) }
        #expect(columns == 64, "the document's width")
        #expect(!views(UITextField.self, in: dialog.view).contains(where: shows))
        #expect(showsLabel("Adjustment layers left out: “Levels”", in: dialog))
        #expect(showsLabel("Layers, folders and masks kept · sRGB", in: dialog))
        try choose(.png, in: dialog)
        #expect(!showsLabel("Adjustment layers left out: “Levels”", in: dialog))
        #expect(views(UITextField.self, in: dialog.view).contains(where: shows))
    }

    /// Channel Pack fills each channel from a layer, a layer named for a channel taking it to begin with, or black, and
    /// white for alpha; another layer chosen is kept for the document's next Channel Pack, as on the Mac.
    @Test func channelPackFillsEachChannelFromALayer() async throws {
        let snapshot = try project { session in
            session.insert(try layer("R", gray: 1))
            session.insert(try layer("Mask", gray: 0.25))
        }
        defer { ExportAsController.channelChoices[snapshot.manifest.documentID] = nil }
        let mask = try #require(snapshot.manifest.layers.first { $0.name == "Mask" }?.id)
        let red = try #require(snapshot.manifest.layers.first { $0.name == "R" }?.id)
        var shared: Data?
        let dialog = try await dialog(.png, for: snapshot) { data, _ in shared = data }
        try choose(.channelPack, in: dialog)
        let buttons = ChannelPack.Channel.allCases.compactMap { channel in
            views(PopUpButton.self, in: dialog.view).first { $0.accessibilityLabel == channel.rawValue }
        }
        try #require(buttons.count == 4 && buttons.allSatisfy(shows))
        #expect(buttons.map { $0.configuration?.title } == ["R", "Black", "Black", "White"])
        #expect(dialog.settings.channels == [.layer(red), .black, .black, .white])

        let items = try #require(buttons[1].menu).children.flatMap { ($0 as? UIMenu)?.children ?? [$0] }.compactMap { $0 as? UIAction }
        #expect(items.map(\.title).prefix(2) == ["Black", "White"])
        try #require(items.first { $0.title == "Mask" }).performWithSender(nil, target: nil)
        #expect(buttons[1].configuration?.title == "Mask" && dialog.settings.channels[1] == .layer(mask))
        await dialog.encoding?.value
        #expect(try #require(dialog.result?.data).starts(with: [0x89, 0x50, 0x4E, 0x47]))
        #expect(showsLabel("Each channel from a layer, read as grayscale · PNG", in: dialog))
        dialog.export()
        #expect(shared != nil)

        let again = try await self.dialog(.channelPack, for: snapshot)
        #expect(again.settings.channels == [.layer(red), .layer(mask), .black, .white])
        try choose(.png, in: again)
        let channels = views(PopUpButton.self, in: again.view).filter { ["Red", "Green", "Blue", "Alpha"].contains($0.accessibilityLabel) }
        #expect(again.settings.channels.isEmpty && channels.count == 4 && !channels.contains(where: shows))
    }

    /// A PNG of a project with a 16-bit layer can keep its 16 bits a channel, off to begin with; the 16-bit flattening
    /// is made only once it's asked for, and let go once the format doesn't read it. Without a 16-bit layer, or in another format, there's no choice.
    @Test func aPNGKeepsSixteenBitsWhenAsked() async throws {
        let snapshot = try project { $0.insert(try deepLayer()) }
        let dialog = try await dialog(.png, for: snapshot)
        let depth = try #require(views(UIButton.self, in: dialog.view).first { $0.configuration?.title == "16 bits per channel" })
        #expect(shows(depth) && !depth.isSelected && !dialog.sources.holdsDeep)
        let properties = { (data: Data) throws -> [CFString: Any] in
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        }
        #expect(try properties(try #require(dialog.result?.data))[kCGImagePropertyDepth] as? Int == 8)

        // As a tap does: UIKit checks the box, then tells it.
        depth.isSelected.toggle()
        depth.sendActions(for: .primaryActionTriggered)
        #expect(depth.isSelected && dialog.settings.sixteenBit)
        await dialog.encoding?.value
        #expect(try properties(try #require(dialog.result?.data))[kCGImagePropertyDepth] as? Int == 16 && dialog.sources.holdsDeep)
        try choose(.jpeg, in: dialog)
        #expect(!shows(depth) && !dialog.settings.sixteenBit)
        // Let go once nothing reads it, as an iPad has little memory to spare for a large project.
        await dialog.encoding?.value
        #expect(!dialog.sources.holdsDeep)

        let eight = try await self.dialog(.png, for: try project())
        let none = views(UIButton.self, in: eight.view).first { $0.configuration?.title == "16 bits per channel" }
        #expect(none.map(shows) == false)
    }

    /// EXR keeps the HDR layer's light brighter than white.
    @Test func exrKeepsLightBrighterThanWhite() async throws {
        let dialog = try await dialog(.png, for: try project { $0.insert(try hdrLayer()) })
        try choose(.exr, in: dialog)
        await dialog.encoding?.value
        #expect(try #require(dialog.result?.data).starts(with: [0x76, 0x2F, 0x31, 0x01]))
        #expect(showsLabel("Brighter than white kept · Transparency kept", in: dialog))
    }

    // MARK: GIF

    /// A GIF of a project without frames is the canvas, still: one frame, nothing to loop, transparent areas kept, or
    /// filled with a color of the GIF's own.
    @Test func aGIFOfTheStillCanvas() async throws {
        let dialog = try await dialog(.png, for: try project())
        try choose(.gif, in: dialog)
        await dialog.encoding?.value
        #expect(try #require(dialog.result?.data).starts(with: Array("GIF8".utf8)))
        #expect(showsLabel("1 frame · Still canvas", in: dialog) && showsLabel("Up to 256 colors · sRGB", in: dialog))
        let loop = try #require(views(UISegmentedControl.self, in: dialog.view).first { $0.titleForSegment(at: 0) == "Forever" })
        #expect(shows(loop) && !loop.isEnabled && loop.selectedSegmentIndex == 0)
        #expect(!shows(dialog.playButton))
        let keeps = try #require(views(UIButton.self, in: dialog.view).first { $0.configuration?.title == "Keep transparent areas" })
        let background = try #require(views(UIColorWell.self, in: dialog.view).first)
        #expect(keeps.isSelected && !shows(background))

        keeps.isSelected.toggle()
        keeps.sendActions(for: .primaryActionTriggered)
        #expect(!dialog.settings.gifOptions.keepsTransparency && shows(background))
        let options = dialog.settings.options
        dialog.chooseMatte(UIColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        #expect(dialog.settings.gifOptions.blue == 1 && dialog.settings.gifOptions.red == 0)
        try choose(.jpeg, in: dialog)
        #expect(dialog.settings.options == options && !shows(loop) && !shows(keeps))
    }

    /// An animated layer's frames go out as the GIF's, looping forever or once, and play in the preview as they will,
    /// to pause and play again; played through once, it plays again from the first frame.
    @Test func anAnimatedGIFPlaysInThePreview() async throws {
        let gif = try PadGIFFixture.url()
        defer { try? FileManager.default.removeItem(at: gif) }
        let session = EditorSession()
        await session.importImages([gif])
        let dialog = try await dialog(.gif, for: try #require(session.projectSnapshot()))
        #expect(dialog.result?.durations.count == 4 && showsLabel("4 frames · 0.52 s", in: dialog))
        let loop = try #require(views(UISegmentedControl.self, in: dialog.view).first { $0.titleForSegment(at: 0) == "Forever" })
        #expect(loop.isEnabled)
        let properties = { (data: Data) throws -> [CFString: Any] in
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let all = try #require(CGImageSourceCopyProperties(source, nil) as? [CFString: Any])
            return all[kCGImagePropertyGIFDictionary] as? [CFString: Any] ?? [:]
        }
        #expect(try properties(try #require(dialog.result?.data))[kCGImagePropertyGIFLoopCount] as? Int == 0)

        #expect(shows(dialog.playButton) && dialog.playButton.accessibilityLabel == "Pause animation preview" && dialog.isPlaying)
        try await eventually { dialog.shownFrame > 0 }
        #expect(dialog.shownFrame > 0)
        dialog.playButton.sendActions(for: .primaryActionTriggered)
        #expect(!dialog.isPlaying && dialog.playButton.accessibilityLabel == "Play animation preview")

        loop.selectedSegmentIndex = 1
        loop.sendActions(for: .valueChanged)
        await dialog.encoding?.value
        // Read back, a GIF that names no loop count plays once.
        #expect(try properties(try #require(dialog.result?.data))[kCGImagePropertyGIFLoopCount] as? Int != 0)
        #expect(dialog.isPlaying, "A new GIF plays")
        await dialog.playing?.value
        #expect(!dialog.isPlaying && dialog.shownFrame == 3, "Once ends on the last frame")
        dialog.togglePlaying()
        #expect(dialog.isPlaying && dialog.shownFrame == 0)
        dialog.cancel()
    }

    // MARK: CMYK

    /// Restores the CMYK profile last chosen, which these tests set.
    private func keepingTheProfile(_ work: () async throws -> Void) async throws {
        let defaults = UserDefaults.standard, saved = defaults.object(forKey: "cmykProfile")
        defer { defaults.set(saved, forKey: "cmykProfile") }
        try await work()
    }

    /// The color model of the image in `data`.
    private func colorModel(of data: Data) throws -> String? {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return properties[kCGImagePropertyColorModel] as? String
    }

    /// Chooses RGB or CMYK from the Color menu.
    private func chooseColor(_ title: String, in dialog: ExportAsController) throws {
        let menu = try #require(views(PopUpButton.self, in: dialog.view).first { $0.accessibilityLabel == "Color" })
        try #require(shows(menu))
        let items = try #require(menu.menu).children.flatMap { ($0 as? UIMenu)?.children ?? [$0] }.compactMap { $0 as? UIAction }
        #expect(items.map(\.title) == ["RGB", "CMYK"])
        try #require(items.first { $0.title == title }).performWithSender(nil, target: nil)
    }

    /// JPEG, TIFF and PDF can be written in a printer's inks, through the profile chosen, macOS's and iPadOS's own
    /// Generic CMYK to begin with, as on the Mac; RGB each time the dialog opens. In CMYK a TIFF fills its transparent
    /// areas, as ink has none; PNG has no choice.
    @Test func cmykWritesAPrintersInks() async throws {
        try await keepingTheProfile {
            UserDefaults.standard.removeObject(forKey: "cmykProfile")
            let dialog = try await dialog(.jpeg)
            #expect(dialog.profile?.name == "Generic CMYK Profile" && !dialog.wantsCMYK)
            #expect(try colorModel(of: try #require(dialog.result?.data)) == "RGB" && !shows(dialog.loadProfileButton))
            try chooseColor("CMYK", in: dialog)
            await dialog.encoding?.value
            #expect(try colorModel(of: try #require(dialog.result?.data)) == "CMYK")
            #expect(showsLabel("CMYK – Generic CMYK Profile", in: dialog) && shows(dialog.loadProfileButton))

            try choose(.tiff, in: dialog)
            await dialog.encoding?.value
            #expect(try colorModel(of: try #require(dialog.result?.data)) == "CMYK")
            #expect(shows(try #require(views(UIColorWell.self, in: dialog.view).first)))
            try choose(.pdf, in: dialog)
            await dialog.encoding?.value
            #expect(dialog.settings.cmyk?.name == "Generic CMYK Profile" && dialog.result?.data.starts(with: Array("%PDF".utf8)) == true)
            try choose(.png, in: dialog)
            #expect(dialog.settings.cmyk == nil && !showsLabel("CMYK – Generic CMYK Profile", in: dialog))
            #expect(views(PopUpButton.self, in: dialog.view).first { $0.accessibilityLabel == "Color" }.map(shows) == false)

            try choose(.jpeg, in: dialog)
            try chooseColor("RGB", in: dialog)
            await dialog.encoding?.value
            #expect(try colorModel(of: try #require(dialog.result?.data)) == "RGB" && showsLabel("sRGB", in: dialog))
        }
    }

    /// Load Profile… opens Files on the ICC profiles; the one picked is kept and chosen, for this export and the next.
    @Test func loadProfileTakesThePrintersProfile() async throws {
        try await keepingTheProfile {
            let (window, controller, tab) = try await shownWindow()
            defer { window.isHidden = true }
            tab.exportedFormat = .jpeg
            let dialog = try await exportAs(in: controller)
            try chooseColor("CMYK", in: dialog)
            dialog.loadProfileButton.sendActions(for: .primaryActionTriggered)
            try await eventually { (dialog.presentedViewController as? UIDocumentPickerViewController)?.isBeingPresented == false }
            let picker = try #require(dialog.presentedViewController as? UIDocumentPickerViewController)
            picker.dismiss(animated: false)
            try await eventually { dialog.presentedViewController == nil }

            let generic = try #require(CMYK.generic)
            let url = FileManager.default.temporaryDirectory.appending(path: "Test Press \(UUID().uuidString).icc")
            try generic.data.write(to: url)
            let kept = CMYK.loadedFolder.appending(path: url.lastPathComponent)
            defer { for file in [url, kept] { try? FileManager.default.removeItem(at: file) } }
            dialog.documentPicker(picker, didPickDocumentsAt: [url])
            let name = url.deletingPathExtension().lastPathComponent
            #expect(dialog.profile?.name == name && tab.session.proofProfile?.name == name && CMYK.chosen?.name == name)
            #expect(dialog.settings.cmyk?.name == name && showsLabel("CMYK – \(name)", in: dialog))
            await dialog.encoding?.value
            #expect(dialog.isReady)
            dialog.cancel()
            try await eventually { controller.presentedViewController == nil }
            for tab in controller.tabs { await tab.close() }
        }
    }

    // MARK: The window

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
    }

    /// A window with a 200 × 100 project in its tab in front.
    private func shownWindow() async throws -> (window: UIWindow, controller: EditorWindowController, tab: EditorTab) {
        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1194, height: 834)
        let controller = EditorWindowController()
        window.rootViewController = UINavigationController(rootViewController: controller)
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let tab = try #require(controller.activeTab)
        tab.session.createNewProject(width: 200, height: 100)
        return (window, controller, tab)
    }

    /// Export As's dialog, from the menu bar's command, once it's up.
    private func exportAs(in controller: EditorWindowController) async throws -> ExportAsController {
        try #require(controller.canPerformAction(#selector(EditorWindowController.exportAs(_:)), withSender: nil))
        controller.exportAs(nil)
        try await eventually { (controller.presentedViewController as? ExportAsController)?.isBeingPresented == false }
        let dialog = try #require(controller.presentedViewController as? ExportAsController)
        dialog.view.layoutIfNeeded()
        return dialog
    }

    /// Offers the dialog's file and puts the share sheet away, then cancels the dialog: the file it offered.
    private func exportAndCancel(_ dialog: ExportAsController, in controller: EditorWindowController) async throws -> URL {
        await dialog.encoding?.value
        dialog.export()
        try await eventually { (dialog.presentedViewController as? UIActivityViewController)?.isBeingPresented == false }
        let share = try #require(dialog.presentedViewController as? UIActivityViewController)
        share.dismiss(animated: false)
        try await eventually { dialog.presentedViewController == nil }
        dialog.cancel()
        try await eventually { controller.presentedViewController == nil }
        return try #require(controller.offeredFile)
    }

    /// Restores the format remembered between launches, which these tests set.
    private func keepingTheLastFormat(_ work: () async throws -> Void) async throws {
        let defaults = UserDefaults.standard, saved = defaults.object(forKey: "lastExportFormat")
        defer { defaults.set(saved, forKey: "lastExportFormat") }
        try await work()
    }

    /// Export As opens on the format last used, as remembered between launches; once a format is exported, the project's
    /// next Export As opens on it, as does a new project's, and the file is named for it. Export PNG counts too.
    @Test func exportAsOpensOnTheFormatLastExported() async throws {
        try await keepingTheLastFormat {
            let (window, controller, tab) = try await shownWindow()
            defer { window.isHidden = true }
            ExportFormat.last = .tiff
            let first = try await exportAs(in: controller)
            #expect(first.format == .tiff && first.isReady)
            try choose(.pdf, in: first)
            let file = try await exportAndCancel(first, in: controller)
            #expect(file.lastPathComponent == "Untitled.pdf" && tab.exportedFormat == .pdf && ExportFormat.last == .pdf)
            #expect(try Data(contentsOf: file).starts(with: Array("%PDF".utf8)))

            ExportFormat.last = .jpeg
            #expect(try await exportAs(in: controller).format == .pdf, "The project's own format first")
            controller.presentedViewController.flatMap { $0 as? ExportAsController }?.cancel()
            try await eventually { controller.presentedViewController == nil }

            controller.exportPNG(nil)
            try await eventually { (controller.presentedViewController as? UIActivityViewController)?.isBeingPresented == false }
            controller.presentedViewController?.dismiss(animated: false)
            try await eventually { controller.presentedViewController == nil }
            #expect(tab.exportedFormat == .png && ExportFormat.last == .png)
            for tab in controller.tabs { await tab.close() }
        }
    }

    /// A document begun from an image goes back out in its format and with its name, as on the Mac.
    @Test func anImageGoesBackOutAsItCame() async throws {
        try await keepingTheLastFormat {
            let (window, controller, tab) = try await shownWindow()
            defer { window.isHidden = true }
            ExportFormat.last = .jpeg
            tab.session.sourceImageURL = URL(fileURLWithPath: "/Users/someone/Pictures/Sky Edit.tiff")
            let dialog = try await exportAs(in: controller)
            #expect(dialog.format == .tiff)
            #expect(try await exportAndCancel(dialog, in: controller).lastPathComponent == "Sky Edit.tiff")
            for tab in controller.tabs { await tab.close() }
        }
    }

    /// Export As opens on a format that reads the layers, PSD here, the card saying so as the file is made; on one the
    /// project can't be written as, EXR without an HDR layer, it opens on PNG, as on the Mac.
    @Test func exportAsOpensOnALayersFormat() async throws {
        let (window, controller, tab) = try await shownWindow()
        defer { window.isHidden = true }
        tab.exportedFormat = .psd
        controller.exportAs(nil)
        controller.updatePropertiesIfNeeded()
        let card = try #require(views(ProgressCardView.self, in: controller.view).first { $0.progress is ExportProgress })
        #expect((card.progress as? ExportProgress)?.title == "Exporting “Untitled” as PSD…")
        try await eventually { (controller.presentedViewController as? ExportAsController)?.isBeingPresented == false }
        let dialog = try #require(controller.presentedViewController as? ExportAsController)
        #expect(dialog.format == .psd && dialog.isReady && dialog.result?.data.starts(with: Array("8BPS".utf8)) == true)
        dialog.cancel()
        try await eventually { controller.presentedViewController == nil }

        tab.exportedFormat = .exr
        #expect(try await exportAs(in: controller).format == .png)
        controller.presentedViewController.flatMap { $0 as? ExportAsController }?.cancel()
        try await eventually { controller.presentedViewController == nil }
        for tab in controller.tabs { await tab.close() }
    }

    /// ⌥⇧⌘W opens Export As too, Photoshop's newer key for it, as on the Mac.
    @Test func optionShiftCommandWOpensExportAs() throws {
        let controller = EditorWindowController()
        let command = controller.keyCommands?.first { $0.input == "w" && $0.modifierFlags == [.command, .alternate, .shift] }
        #expect(command?.action == #selector(EditorWindowController.exportAs(_:)))
    }
}
