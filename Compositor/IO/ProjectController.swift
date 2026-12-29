import AppKit
import UniformTypeIdentifiers
import SwiftUI

@MainActor
final class ProjectController {
    let session: EditorSession
    weak var window: NSWindow?
    weak var workspace: ProjectWorkspace?
    private var saveGeneration = 0
    private lazy var gridPanel = FloatingPanelController(name: "gridSettings")
    /// Keeps the document in step with its package when something else writes it. See ProjectController+ExternalChanges.
    let externalChanges = ExternalChangeState()
    var canStart: Bool {
        session.canStartProjectOperation && workspace?.isManaging != true
    }
    init(session: EditorSession) {
        self.session = session
        session.exportsLayers = { [weak self] in await self?.exportLayers() }
    }

    private func begin() -> Bool {
        guard session.canStartProjectOperation else { return false }
        session.cancelCrop()
        session.commitTransform()
        session.isProjectBusy = true
        return true
    }

    @discardableResult
    func save(asNew: Bool = false) async -> Bool {
        guard session.document != nil else { return false }
        // Another save still writing finishes first; then this one saves whatever has changed since.
        await finishWriting()
        guard begin() else { return false }
        if let direct = await prepareDirectImageSave(asNew: asNew) {
            session.isProjectBusy = false
            return await writeDirectImage(direct)
        }
        let prepared = await prepareSave(asNew: asNew)
        // Only the snapshot (and the Save panel) holds the tools. The document is captured, so editing can go on
        // while the package is written in the background, as in Photoshop.
        session.isProjectBusy = false
        guard let prepared else { return false }
        return await write(prepared.snapshot, to: prepared.destination, revision: prepared.revision)
    }

    /// The save still writing, if any. Close, quit and replacing the document wait for it.
    private var writing: Task<Bool, Never>?
    func finishWriting() async { if let writing { _ = await writing.value } }

    /// File › Export PNG…: the flattened canvas, lossless, straight to a save panel.
    func exportPNG() async {
        guard session.document != nil, begin() else { return }
        defer { session.isProjectBusy = false }
        guard let snapshot = session.projectSnapshot() else { return }
        guard let url = await savePanel(for: .png) else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try await ImageExporter.shared.exportPNG(snapshot, to: url)
            // Export As then starts on PNG too.
            exportedFormat = .png
            Self.lastExportFormat = .png
        } catch { await showError("Couldn’t export PNG", error: error) }
    }

    /// The layer list's Export Layers as PNGs…: each selected layer on its own, trimmed to its pixels and named after it.
    /// One layer goes to a save panel; several to a folder, replacing files of the same names there once asked.
    func exportLayers() async {
        guard session.document != nil, begin() else { return }
        defer { session.isProjectBusy = false }
        guard let snapshot = session.projectSnapshot() else { return }
        let selected = session.selectedLayerIDs.isEmpty ? Set(session.activeLayerID.map { [$0] } ?? []) : session.selectedLayerIDs
        // Top first, as the panel lists them, so the upper of two layers of the same name keeps it.
        let layers = snapshot.manifest.layers.reversed().filter { selected.contains($0.id) }
        guard !layers.isEmpty else { return }
        var used: Set<String> = []
        let names = layers.map { layer in
            let base = Self.fileName(layer.name)
            var name = base, number = 2
            while !used.insert(name.lowercased()).inserted { name = "\(base) \(number)"; number += 1 }
            return name + ".png"
        }
        let urls: [URL]
        let folder: URL
        if layers.count == 1 {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            panel.title = "Export Layer as PNG"
            panel.nameFieldStringValue = names[0]
            guard await run(panel), let url = panel.url else { return }
            urls = [url]
            folder = url
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.title = "Export \(layers.count) Layers as PNGs"
            panel.message = "Choose a folder for the layers’ PNGs."
            panel.prompt = "Export"
            guard await run(panel), let url = panel.url else { return }
            urls = names.map { url.appendingPathComponent($0) }
            folder = url
            let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
            if !existing.isEmpty {
                let alert = NSAlert()
                alert.messageText = existing.count == 1 ? "“\(existing[0].lastPathComponent)” already exists. Replace it?"
                    : "\(existing.count) of these files already exist in “\(url.lastPathComponent)”. Replace them?"
                alert.addButton(withTitle: "Replace")
                alert.addButton(withTitle: "Cancel")
                guard await show(alert) == .alertFirstButtonReturn else { return }
            }
        }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        var empty: [String] = []
        do {
            for (layer, url) in zip(layers, urls) {
                guard let data = try await ImageExporter.shared.layerPNGData(snapshot, layer: layer.id) else {
                    empty.append(layer.name); continue
                }
                try await ImageExporter.shared.write(data, to: url)
            }
        } catch { await showError("Couldn’t export layers", error: error); return }
        if !empty.isEmpty {
            let alert = NSAlert()
            alert.messageText = empty.count == 1 ? "“\(empty[0])” has nothing to export" : "\(empty.count) layers have nothing to export"
            alert.informativeText = "A layer with no visible pixels, such as an adjustment layer, isn’t saved as a PNG."
            alert.addButton(withTitle: "OK")
            _ = await show(alert)
        }
    }

    /// A layer's name as a file's: without the characters Finder can't take, and never empty.
    static func fileName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty || cleaned.hasPrefix(".") ? "Layer" + cleaned : cleaned
    }

    private func run(_ panel: NSSavePanel) async -> Bool {
        if let window { return await panel.beginSheetModal(for: window) == .OK }
        return await panel.begin() == .OK
    }

    /// File › Export As…: still images or animation timelines, sized and previewed first, on the format last used.
    func exportAs() async {
        guard let window, session.document != nil, begin() else { return }
        defer { session.isProjectBusy = false }
        guard let snapshot = session.projectSnapshot() else { return }
        do {
            let raster = try await ImageExporter.shared.render(snapshot)
            // With a 16-bit layer in it, a PNG can be written at 16 bits a channel too.
            let deepRaster = snapshot.images.values.contains { $0.deep != nil }
                ? try await ImageExporter.shared.render(snapshot, sixteenBit: true) : nil
            // With an HDR layer in it, it can go out as an EXR, light brighter than white kept.
            let hdrRaster = snapshot.images.values.contains { $0.isHDR }
                ? try await ImageExporter.shared.render(snapshot, sixteenBit: true, hdr: true) : nil
            let chosen: (data: Data, format: ExportFormat)? = await withCheckedContinuation { continuation in
                let sheet = NSWindow()
                sheet.styleMask = [.titled, .fullSizeContentView]
                sheet.title = "Export As"
                sheet.titleVisibility = .hidden
                sheet.contentViewController = NSHostingController(rootView: ExportAsSheet(
                    raster: raster, deepRaster: deepRaster, hdrRaster: hdrRaster, snapshot: snapshot, session: session,
                    format: exportedFormat ?? Self.startingFormat(source: session.sourceImageURL, projectURL: session.projectURL),
                    movieFile: { [weak self] in
                        guard let self else { return nil }
                        exportedFormat = .mov
                        return await savePanel(for: .mov, over: sheet)
                    }) { chosen in
                    window.endSheet(sheet)
                    sheet.orderOut(nil)
                    // Release the hosted view and its closure after dismissal.
                    sheet.contentViewController = nil
                    continuation.resume(returning: chosen)
                })
                window.beginSheet(sheet)
            }
            guard let chosen else { return }
            exportedFormat = chosen.format
            Self.lastExportFormat = chosen.format
            guard let url = await savePanel(for: chosen.format) else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try await ImageExporter.shared.write(chosen.data, to: url)
        } catch { await showError("Couldn’t export", error: error) }
    }

    /// The format this document was last exported in, offered first next time.
    private var exportedFormat: ExportFormat?
    /// The format Export As last used in any document, remembered between launches.
    private static var lastExportFormat: ExportFormat {
        get { UserDefaults.standard.string(forKey: "lastExportFormat").flatMap(ExportFormat.init(rawValue:)) ?? .png }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "lastExportFormat") }
    }

    /// What Export As starts on for a document not yet exported: the format of the image it began as, so a PNG goes
    /// back out as a PNG, otherwise the format last used.
    static func startingFormat(source: URL?, projectURL: URL?) -> ExportFormat {
        guard projectURL == nil, let source, let type = UTType(filenameExtension: source.pathExtension) else { return lastExportFormat }
        return [ExportFormat.png, .jpeg, .tiff, .gif, .exr, .psd].first { type.conforms(to: $0.type) } ?? lastExportFormat
    }

    /// The name an export starts with: the project's, or the image the document began as, or Untitled.
    static func exportName(projectURL: URL?, source: URL?, format: ExportFormat) -> String {
        ((projectURL ?? source)?.deletingPathExtension().lastPathComponent ?? "Untitled")
            + "." + (format.type.preferredFilenameExtension ?? format.rawValue.lowercased())
    }

    /// Where an export goes: named after the project or the image it began as, and for an image, in its folder.
    private func savePanel(for format: ExportFormat, over sheet: NSWindow? = nil) async -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.type]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.title = "Export " + format.rawValue
        panel.nameFieldStringValue = Self.exportName(projectURL: session.projectURL, source: session.sourceImageURL, format: format)
        if session.projectURL == nil, let source = session.sourceImageURL {
            panel.directoryURL = source.deletingLastPathComponent()
        }
        let response: NSApplication.ModalResponse
        if let window = sheet ?? window { response = await panel.beginSheetModal(for: window) }
        else { response = await panel.begin() }
        return response == .OK ? panel.url : nil
    }
    func canvasSize() async {
        guard let window, let document = session.document, begin() else { return }
        defer { session.isProjectBusy = false }
        let options: CanvasSizeOptions? = await withCheckedContinuation { continuation in
            let sheet = NSWindow()
            sheet.styleMask = [.titled, .fullSizeContentView]
            sheet.title = "Canvas Size"
            sheet.titleVisibility = .hidden
            sheet.contentViewController = NSHostingController(rootView: CanvasSizeSheet(document: document, session: session) { options in
                window.endSheet(sheet)
                sheet.orderOut(nil)
                sheet.contentViewController = nil
                continuation.resume(returning: options)
            })
            window.beginSheet(sheet)
        }
        guard let options, let snapshot = session.projectSnapshot() else { return }
        do {
            let resized = try await CanvasResizer.shared.resize(snapshot, to: options)
            session.applyDocumentSize(resized, actionName: "Canvas Size", keepingZoom: true)
        } catch { await showError("Couldn’t change canvas size", error: error) }
    }

    func imageSize() async {
        guard let window, let document = session.document, begin() else { return }
        defer { session.isProjectBusy = false }
        let options: ImageSizeOptions? = await withCheckedContinuation { continuation in
            let sheet = NSWindow()
            sheet.styleMask = [.titled, .fullSizeContentView]
            sheet.title = "Image Size"
            sheet.titleVisibility = .hidden
            sheet.contentViewController = NSHostingController(rootView: ImageSizeSheet(document: document) { options in
                window.endSheet(sheet)
                sheet.orderOut(nil)
                sheet.contentViewController = nil
                continuation.resume(returning: options)
            })
            window.beginSheet(sheet)
        }
        guard let options, let snapshot = session.projectSnapshot() else { return }
        do {
            let resized = try await ImageResizer.shared.resize(snapshot, to: options)
            session.applyImageSize(resized)
        } catch { await showError("Couldn’t resize the image", error: error) }
    }

    func trim() async {
        guard let window, session.document != nil, begin() else { return }
        defer { session.isProjectBusy = false }
        let options: TrimOptions? = await withCheckedContinuation { continuation in
            let sheet = NSWindow()
            sheet.styleMask = [.titled, .fullSizeContentView]
            sheet.title = "Trim"
            sheet.titleVisibility = .hidden
            sheet.contentViewController = NSHostingController(rootView: TrimSheet { options in
                window.endSheet(sheet)
                sheet.orderOut(nil)
                sheet.contentViewController = nil
                continuation.resume(returning: options)
            })
            window.beginSheet(sheet)
        }
        guard let options, let snapshot = session.projectSnapshot() else { return }
        do {
            guard let resized = try await ImageTrim.trim(snapshot, options: options) else {
                return
            }
            session.applyDocumentSize(resized, actionName: "Trim")
        } catch { await showError("Couldn’t trim image", error: error) }
    }

    /// View > Grid Settings…: changes only how the grid is drawn and snapped to, so nothing is saved or undone. The
    /// grid shows while the sheet is open, changing as it's edited, and goes back to how it was on Cancel.
    func gridSettings() {
        guard let window, window.attachedSheet == nil, session.document != nil else { return }
        if session.gridPreview != nil {
            gridPanel.bringToFront()
            return
        }
        guard canStart else { return }
        session.gridPreview = (session.layoutGrid, session.gridAppearance)
        gridPanel.onClose = { [weak self] in self?.cancelGridSettings() }
        gridPanel.show(title: "Grid Settings", content: GridSettingsSheet(
            session: session, grid: session.layoutGrid, appearance: session.gridAppearance,
            preview: { [session] grid, appearance in
                guard session.gridPreview != nil else { return }
                session.gridPreview = (grid, appearance)
            }, finish: { [weak self] settings in
                guard let self, self.session.gridPreview != nil else { return }
                if let (grid, appearance) = settings {
                    self.session.layoutGrid = grid
                    self.session.gridAppearance = appearance
                }
                self.cancelGridSettings()
            }))
    }

    func cancelGridSettings() {
        guard session.gridPreview != nil else { return }
        if session.colorPicker?.target == .dialog(title: GridSettingsSheet.colorPickerTitle) {
            session.closeColorPicker(commit: false)
        }
        session.gridPreview = nil
        gridPanel.close()
    }

    private struct ImageSave {
        let original: DirectImageSave.Original
        let snapshot: ProjectSnapshot
        let revision: UUID
    }

    /// Check eligibility once, before showing the close prompt. The prompt and Save must agree on the destination.
    private func prepareDirectImageSave(asNew: Bool = false) async -> ImageSave? {
        guard !asNew, session.projectURL == nil, DirectImageSave.isEnabled, let original = session.originalImage,
              session.sourceImageURL == original.source.target.url, session.document?.layers.count == 1,
              let snapshot = session.projectSnapshot() else { return nil }
        let source = original.source
        let revision = session.history.currentRevision
        let compatible = await Task.detached(priority: .userInitiated) {
            DirectImageSave.target(for: snapshot, source: source.target.url, projectURL: nil) == source.target
                && (source.depth == 16) == (snapshot.images.values.first?.deep != nil)
        }.value
        return compatible ? ImageSave(original: original, snapshot: snapshot, revision: revision) : nil
    }

    private func writeDirectImage(_ save: ImageSave) async -> Bool {
        if save.original.matches(save.snapshot) {
            session.history.markSaved(save.revision)
            return true
        }
        let task = Task { @MainActor [self] () -> Bool in
            let source = save.original.source
            let destination = source.target.url
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
            do {
                let m = save.snapshot.manifest
                guard let layer = m.layers.first, let image = save.snapshot.images[layer.id]?.image else { return false }
                let written = try await ImageExporter.shared.exportDirect(save.snapshot, source: source)
                session.originalImage = DirectImageSave.Original(source: written, image: image, transform: layer.transform,
                    size: CGSize(width: m.width, height: m.height), resolution: m.resolution ?? 72)
                session.history.markSaved(save.revision)
                saveGeneration += 1
                return true
            } catch {
                await showError("Couldn’t overwrite “\(destination.lastPathComponent)”", error: error)
                return false
            }
        }
        writing = task
        let saved = await task.value
        if writing == task { writing = nil }
        return saved
    }

    /// The document as it is now, and where it goes: asks with the Save panel when it has no file yet (or Save As).
    private func prepareSave(asNew: Bool) async -> (snapshot: ProjectSnapshot, destination: URL, revision: UUID)? {
        let revision = session.history.currentRevision
        guard let snapshot = session.projectSnapshot() else { return nil }
        var destination = asNew ? nil : session.projectURL
        if destination == nil {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.compositorProject]
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            // A document that began as an image is saved, by default, beside it and under its name.
            let source = session.projectURL == nil ? session.sourceImageURL : nil
            panel.nameFieldStringValue = session.projectURL?.lastPathComponent
                ?? source.map { $0.deletingPathExtension().lastPathComponent + ".comp" } ?? "Untitled.comp"
            if let source { panel.directoryURL = source.deletingLastPathComponent() }
            panel.title = asNew ? "Save Project As" : "Save Project"
            let response: NSApplication.ModalResponse
            if let window { response = await panel.beginSheetModal(for: window) }
            else { response = await panel.begin() }
            guard response == .OK, let url = panel.url else { return nil }
            destination = url
        }
        guard let destination else { return nil }
        return (snapshot, destination, revision)
    }

    /// Writes a captured document in the background. Only that captured version counts as saved.
    private func write(_ snapshot: ProjectSnapshot, to destination: URL, revision: UUID) async -> Bool {
        let task = Task { @MainActor [self] () -> Bool in
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
            // Our own save changes the package too; the watch ignores events until the saved bytes are remembered.
            externalChanges.saving = true
            defer { externalChanges.saving = false }
            do {
                let quickLook = await ImageExporter.shared.quickLookImages(snapshot)
                try await ProjectStore.shared.save(snapshot, to: destination, quickLook: quickLook)
                session.projectURL = destination
                session.history.markSaved(revision)
                saveGeneration += 1
                RecentProjects.shared.note(destination)
                await rememberProjectDigest(for: destination)
                watchProject(at: destination)
                return true
            } catch {
                await showError("Couldn’t save the project", error: error)
                return false
            }
        }
        writing = task
        let saved = await task.value
        if writing == task { writing = nil }
        return saved
    }

    @discardableResult
    func open(_ suppliedURL: URL? = nil) async -> Bool {
        if let workspace { return await workspace.open(suppliedURL) }
        guard begin() else { return false }
        defer { session.isProjectBusy = false }
        var source = suppliedURL
        if source == nil {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.compositorProject]
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            panel.treatsFilePackagesAsDirectories = false
            panel.title = "Open Project"
            let response: NSApplication.ModalResponse
            if let window { response = await panel.beginSheetModal(for: window) }
            else { response = await panel.begin() }
            guard response == .OK, let url = panel.url else { return false }
            source = url
        }
        guard let source else { return false }
        // A recent project deleted in Finder: name the project, not the manifest inside it the load would miss.
        guard FileManager.default.fileExists(atPath: source.path) else {
            RecentProjects.shared.refresh()
            await showError("Couldn’t open the project", error: CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: source.path]))
            return false
        }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        do {
            // Validate first. A corrupt project never discards the live document.
            var snapshot = try await ProjectStore.shared.load(from: source)
            let previousSave = saveGeneration
            guard await confirmReplacement() else { return false }
            // Saving in the confirmation can replace the very file being opened.
            if saveGeneration != previousSave,
               session.projectURL?.resolvingSymlinksInPath() == source.resolvingSymlinksInPath() {
                snapshot = try await ProjectStore.shared.load(from: source)
            }
            session.installProject(snapshot, from: source)
            RecentProjects.shared.note(source)
            await rememberProjectDigest(for: source)
            watchProject(at: source)
            return true
        } catch {
            await showError("Couldn’t open the project", error: error)
            return false
        }
    }

    func newCanvas() async {
        if let workspace { workspace.newCanvas(); return }
        guard begin() else { return }
        let proceed = await confirmReplacement()
        session.isProjectBusy = false
        if proceed { session.clearProject(); stopWatchingProject() }
    }

    func close(_ window: NSWindow) async {
        if let workspace, let tab = workspace.tabs.first(where: { $0.controller === self }) {
            await workspace.close(tab.id); return
        }
        guard begin() else { return }
        let proceed = await confirmReplacement()
        session.isProjectBusy = false
        if proceed {
            session.clearProject()
            stopWatchingProject()
            window.close()
        }
    }

    func confirmQuit() async -> Bool {
        guard begin() else { return false }
        defer { session.isProjectBusy = false }
        return await confirmReplacement()
    }

    /// What the close prompt calls the document: the saved project, or before that the name its tab shows (the image
    /// it was opened from, an artboard's, or Untitled), so it never asks about an Untitled the tab doesn't show.
    var savePromptName: String {
        session.projectURL?.lastPathComponent
            ?? workspace?.tabs.first { $0.controller === self }?.defaultName ?? "Untitled"
    }

    private func confirmReplacement() async -> Bool {
        // A save still writing finishes before the project can be closed or replaced, so its file is never cut short.
        await finishWriting()
        guard session.isModified, session.document != nil else { return true }
        let direct = await prepareDirectImageSave()
        if let direct, direct.original.matches(direct.snapshot) { return await writeDirectImage(direct) }
        let alert = NSAlert()
        if let url = direct?.original.source.target.url {
            alert.messageText = "Overwrite “\(url.lastPathComponent)”?"
            alert.informativeText = "Saving will replace the original image. To keep both, cancel and choose File › Save As."
            alert.addButton(withTitle: "Overwrite")
        } else {
            alert.messageText = "Save changes to \(savePromptName)?"
            alert.informativeText = "Your changes will be lost if you don’t save them."
            alert.addButton(withTitle: "Save")
        }
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don’t Save")
        let response = await show(alert)
        if response == .alertFirstButtonReturn {
            if let direct { return await writeDirectImage(direct) }
            guard let prepared = await prepareSave(asNew: false) else { return false }
            return await write(prepared.snapshot, to: prepared.destination, revision: prepared.revision)
        }
        return response == .alertThirdButtonReturn
    }

    private func showError(_ title: String, error: Error) async {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        _ = await show(alert)
    }

    private func show(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        if let window { return await alert.beginSheetModal(for: window) }
        return alert.runModal()
    }

    private struct Incoming {
        let files: [(URL, Bool)]
        let point: CGPoint?
        let allowDirectSave: Bool
        let completion: CheckedContinuation<Void, Never>
    }
    private var incoming: [Incoming] = []
    private var processing = false

    func receive(_ urls: [URL], at point: CGPoint? = nil, allowDirectSave: Bool = true) async {
        if let workspace, let tab = workspace.tabs.first(where: { $0.controller === self }) {
            await workspace.receive(urls, into: tab.id, at: point, allowDirectSave: allowDirectSave); return
        }
        guard !urls.isEmpty else { return }
        let files = urls.map { ($0, $0.startAccessingSecurityScopedResource()) }
        await withCheckedContinuation { completion in
            incoming.append(Incoming(files: files, point: point, allowDirectSave: allowDirectSave, completion: completion))
            if !processing {
                processing = true
                Task { await drainIncoming() }
            }
        }
    }

    private func drainIncoming() async {
        while !incoming.isEmpty {
            let request = incoming.removeFirst()
            await session.waitForFileRequest()
            let urls = request.files.map(\.0)
            let projects = urls.filter { $0.pathExtension.lowercased() == "comp" }
            if projects.count > 1 {
                await showError("Open one project at a time", error: ProjectError.invalid)
            } else {
                var proceed = true
                if let project = projects.first { proceed = await open(project) }
                if proceed {
                    await session.importImages(urls.filter { $0.pathExtension.lowercased() != "comp" },
                                               at: projects.isEmpty ? request.point : nil, allowDirectSave: request.allowDirectSave)
                }
            }
            for (url, scoped) in request.files where scoped { url.stopAccessingSecurityScopedResource() }
            request.completion.resume()
        }
        processing = false
    }
}

/// What File › Export As… writes.
nonisolated enum ExportFormat: String, CaseIterable, Sendable {
    // In the order Export As lists them: GIF after PDF, as fewer need it, then MOV, only with a movie layer.
    case png = "PNG", jpeg = "JPEG", webp = "WebP", tiff = "TIFF", pdf = "PDF", gif = "GIF", mov = "MOV", exr = "EXR"
    /// Layers packed into a PNG's red, green, blue and alpha, for game textures (see `ChannelPack`).
    case channelPack = "Channel Pack"
    /// The layers, for Photoshop and After Effects (see `PSDWriter`). Last, as an interchange format.
    case psd = "PSD"
    var type: UTType {
        switch self {
        case .png, .channelPack: .png
        case .jpeg: .jpeg
        case .webp: .webP
        case .gif: .gif
        case .mov: .quickTimeMovie
        case .tiff: .tiff
        case .pdf: .pdf
        case .exr: .openEXR
        case .psd: .photoshopImage
        }
    }
}
