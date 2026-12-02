import UIKit

// A drag and a drop within the app, as the system's sessions report them, for the Layers panel's tests.

/// A drag begun at a point, as the system's drag session reports it.
@MainActor final class FakeDragSession: NSObject, UIDragSession {
    private let point: CGPoint
    private let view: UIView
    var localContext: Any?
    var items: [UIDragItem] = []
    init(at point: CGPoint, in view: UIView) {
        self.point = point
        self.view = view
    }
    func location(in view: UIView) -> CGPoint { view.convert(point, from: self.view) }
    var allowsMoveOperation: Bool { true }
    var isRestrictedToDraggingApplication: Bool { false }
    func hasItemsConforming(toTypeIdentifiers typeIdentifiers: [String]) -> Bool { false }
    func canLoadObjects(ofClass aClass: any NSItemProviderReading.Type) -> Bool { false }
}

/// A drop from within the app, over a point, as the system's drop session reports it.
@MainActor final class FakeDropSession: NSObject, UIDropSession {
    let items: [UIDragItem]
    private let point: CGPoint
    private let view: UIView
    private let drag: FakeDragSession
    init(items: [UIDragItem], at point: CGPoint, in view: UIView) {
        self.items = items
        self.point = point
        self.view = view
        drag = FakeDragSession(at: point, in: view)
    }
    var localDragSession: (any UIDragSession)? { drag }
    var progressIndicatorStyle: UIDropSessionProgressIndicatorStyle = .none
    nonisolated let progress = Progress()
    func location(in view: UIView) -> CGPoint { view.convert(point, from: self.view) }
    var allowsMoveOperation: Bool { true }
    var isRestrictedToDraggingApplication: Bool { false }
    func hasItemsConforming(toTypeIdentifiers typeIdentifiers: [String]) -> Bool { false }
    func canLoadObjects(ofClass aClass: any NSItemProviderReading.Type) -> Bool { false }
    func loadObjects(ofClass aClass: any NSItemProviderReading.Type, completion: @escaping ([any NSItemProviderReading]) -> Void) -> Progress {
        progress
    }
}

/// The drop's coordinator, which the panel only asks for the session.
@MainActor final class FakeDropCoordinator: NSObject, UICollectionViewDropCoordinator {
    let session: any UIDropSession
    init(session: any UIDropSession) { self.session = session }
    var items: [any UICollectionViewDropItem] { [] }
    var destinationIndexPath: IndexPath? { nil }
    var proposal: UICollectionViewDropProposal { UICollectionViewDropProposal(operation: .copy) }
    func drop(_ dragItem: UIDragItem, to placeholder: UICollectionViewDropPlaceholder) -> any UICollectionViewDropPlaceholderContext {
        fatalError("The panel doesn't drop to a placeholder")
    }
    func drop(_ dragItem: UIDragItem, toItemAt indexPath: IndexPath) -> any UIDragAnimating { Animating() }
    func drop(_ dragItem: UIDragItem, intoItemAt indexPath: IndexPath, rect: CGRect) -> any UIDragAnimating { Animating() }
    func drop(_ dragItem: UIDragItem, to target: UIDragPreviewTarget) -> any UIDragAnimating { Animating() }
    private final class Animating: NSObject, UIDragAnimating {
        func addAnimations(_ animations: @escaping () -> Void) {}
        func addCompletion(_ completion: @escaping (UIViewAnimatingPosition) -> Void) {}
    }
}
