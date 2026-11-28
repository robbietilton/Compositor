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
        #expect(!dialog.isReady)
        await dialog.encoding?.value
        #expect(try pixels(of: try #require(dialog.result?.data)) == (48, 36))
        let fields = views(UITextField.self, in: dialog.view).map(\.text)
        #expect(fields.contains("48") && fields.contains("36"))

        dialog.setWidth(0)
        #expect(dialog.settings.width >= 1 && dialog.settings.height >= 1)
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

    /// ⌥⇧⌘W opens Export As too, Photoshop's newer key for it, as on the Mac.
    @Test func optionShiftCommandWOpensExportAs() throws {
        let controller = EditorWindowController()
        let command = controller.keyCommands?.first { $0.input == "w" && $0.modifierFlags == [.command, .alternate, .shift] }
        #expect(command?.action == #selector(EditorWindowController.exportAs(_:)))
    }
}
