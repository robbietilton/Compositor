import UIKit

/// Shows the system's color picker while the session picks one of the colors its owner looks after, as the Mac opens
/// its picker on a swatch, and takes it away when the picking ends: by Escape or Return, Undo, or the edit's ending,
/// which end it too. A tap off the picker ends it, as its OK. The picker shows the color an Undo or Redo gives what's
/// being picked, as the Mac's does, so its OK keeps what it shows.
@MainActor final class SessionColorPicker: NSObject, UIColorPickerViewControllerDelegate, UIAdaptivePresentationControllerDelegate {
    let session: EditorSession
    /// Whether the owner shows the picker for `target`.
    private let picks: (ColorPickerTarget) -> Bool
    /// Each color picked, after the session has it, so the canvas can follow it.
    var onPick: () -> Void = {}
    /// Who presents the picker, and the view it points at.
    weak var presenter: UIViewController?
    weak var source: UIView?

    private weak var shownPicker: UIColorPickerViewController?
    /// The picking the picker was last shown for, which it's shown for once.
    private weak var shownPicking: ColorPickerState?
    /// The picking's color as the picker last showed it, put there or picked in it.
    private var shownColor: PaletteColor?

    init(session: EditorSession, picks: @escaping (ColorPickerTarget) -> Bool) {
        self.session = session
        self.picks = picks
    }

    /// Whether one of the owner's colors is being picked.
    var isPicking: Bool { session.colorPicker.map { picks($0.target) } == true }

    /// Shows, moves or takes away the picker to match the session. Called whenever the owner updates.
    func follow() {
        // A new picking, where the last one's picker was put away, which UIKit may keep a while: that picker isn't
        // shown any more. Only then, as a picker just presented has no presenter yet until UIKit gets to it.
        if let picker = shownPicker, let colorPicker = session.colorPicker, shownPicking !== colorPicker,
           picker.presentingViewController == nil, !picker.isBeingPresented {
            shownPicker = nil
        }
        if isPicking, shownPicker == nil, let presenter, presenter.presentedViewController == nil,
           let colorPicker = session.colorPicker {
            // Once for each picking: a picker gone without a word to the owner, however it went, said OK as a tap off it
            // does, rather than coming back. Ended once the update is over.
            guard shownPicking !== colorPicker else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.session.colorPicker === colorPicker, self.shownPicker == nil else { return }
                    self.session.closeColorPicker(commit: true)
                }
                return
            }
            let picker = UIColorPickerViewController()
            picker.supportsAlpha = false
            let color = colorPicker.original
            picker.selectedColor = UIColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1)
            picker.delegate = self
            picker.modalPresentationStyle = .popover
            picker.popoverPresentationController?.sourceView = source ?? presenter.view
            picker.presentationController?.delegate = self
            presenter.present(picker, animated: true)
            shownPicker = picker
            shownPicking = colorPicker
            shownColor = colorPicker.color
        } else if !isPicking, let picker = shownPicker {
            shownPicker = nil
            picker.dismiss(animated: true)
        } else if let picker = shownPicker, let color = session.colorPicker?.color, color != shownColor {
            // Only when the color moves without the picker, so a finger dragging in it isn't fought.
            picker.selectedColor = UIColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1)
            shownColor = color
        }
    }

    /// The canvas follows the color as it's picked, as on the Mac.
    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
        guard isPicking, let colorPicker = session.colorPicker, let picked = SwatchButton.paletteColor(color) else { return }
        colorPicker.hsb.setRGB(picked)
        shownColor = colorPicker.color
        onPick()
    }

    /// The picker put away with a tap off it, which is how the system's says OK, having no OK button: the color stays.
    /// UIKit tells the popover's delegate of that, not the picker's.
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if isPicking { session.closeColorPicker(commit: true) }
    }

    /// The picker put away with its own close button, as it has where it's shown as a sheet: the color stays, as with a
    /// tap off it.
    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
        if isPicking { session.closeColorPicker(commit: true) }
    }
}
