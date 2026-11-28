import Foundation
import UniformTypeIdentifiers

/// What File › Export As… writes.
enum ExportFormat: String, CaseIterable {
    // In the order Export As lists them: GIF after PDF, as fewer need it.
    case png = "PNG", jpeg = "JPEG", tiff = "TIFF", pdf = "PDF", gif = "GIF", exr = "EXR"
    /// Layers packed into a PNG's red, green, blue and alpha, for game textures (see `ChannelPack`).
    case channelPack = "Channel Pack"
    /// The layers, for Photoshop and After Effects (see `PSDWriter`). Last, as an interchange format.
    case psd = "PSD"
    var type: UTType {
        switch self {
        case .png, .channelPack: .png
        case .jpeg: .jpeg
        case .gif: .gif
        case .tiff: .tiff
        case .pdf: .pdf
        case .exr: .openEXR
        case .psd: .photoshopImage
        }
    }

    /// The format Export As last used in any document, remembered between launches.
    static var last: ExportFormat {
        get { UserDefaults.standard.string(forKey: "lastExportFormat").flatMap(ExportFormat.init(rawValue:)) ?? .png }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "lastExportFormat") }
    }

    /// What Export As starts on for a document not yet exported: the format of the image it began as, so a PNG goes
    /// back out as a PNG, otherwise the format last used.
    static func starting(source: URL?, projectURL: URL?) -> ExportFormat {
        guard projectURL == nil, let source, let type = UTType(filenameExtension: source.pathExtension) else { return last }
        return [ExportFormat.png, .jpeg, .tiff, .gif, .exr, .psd].first { type.conforms(to: $0.type) } ?? last
    }

    /// The name an export in this format starts with: the project's, or the image the document began as, or Untitled.
    func fileName(projectURL: URL?, source: URL?) -> String {
        ((projectURL ?? source)?.deletingPathExtension().lastPathComponent ?? "Untitled")
            + "." + (type.preferredFilenameExtension ?? rawValue.lowercased())
    }
}
