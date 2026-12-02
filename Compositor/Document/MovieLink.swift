import Foundation

/// A movie layer's way back to its movie: a bookmark to the file, which the project doesn't hold, the movie's length
/// and the playhead, in seconds. The layer's image is the frame it was left on. Shared so the iPad keeps the link when
/// it saves a Mac project, though it doesn't link movies itself (a project can't carry one to another device).
nonisolated struct MovieLink: Codable, Equatable, Sendable {
    let bookmark: Data
    let duration: Double
    var seconds: Double
}
