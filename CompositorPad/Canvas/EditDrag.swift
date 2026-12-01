import Observation

/// Whether an editor's drag on the canvas is moving: an end of Progressive Blur's line, or Hue/Saturation's targeted
/// adjustment. The editor makes way for the canvas meanwhile.
@MainActor @Observable final class EditDrag {
    /// True once the touch that began the drag moves, until it's let go or a pinch takes it.
    var moving = false
}
