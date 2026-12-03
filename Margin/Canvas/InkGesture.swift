import UIKit

/// One-pointer drawing gesture. The Pencil always draws; a finger or mouse draws only when allowed.
/// A second finger cancels the stroke so pinch and two-finger pan take over.
final class InkGesture: UIGestureRecognizer {
    var fingerDraws = true
    var onPencilSeen: (() -> Void)?
    private(set) var touch: UITouch?
    private(set) var coalesced: [UITouch] = []
    private(set) var predicted: [UITouch] = []
    private var blocked = false

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let t = touch {
            for n in touches { ignore(n, for: event) }
            // Pencil down wins over a resting palm. A finger stroke yields to a second finger.
            if t.type != .pencil, touches.contains(where: { $0.type == .direct }) { state = .cancelled }
            return
        }
        let others = (event.allTouches ?? []).filter { $0.phase != .ended && $0.phase != .cancelled && !touches.contains($0) }
        if let pen = touches.first(where: { $0.type == .pencil }) {
            onPencilSeen?()
            start(pen, event)
        } else if fingerDraws, touches.count == 1, others.isEmpty, !blocked, let f = touches.first {
            start(f, event)
        } else {
            for t in touches { ignore(t, for: event) }
            if touch == nil { state = .failed }
        }
    }

    private func start(_ t: UITouch, _ e: UIEvent) {
        touch = t
        take(e)
        state = .began
    }

    private func take(_ e: UIEvent) {
        guard let t = touch else { return }
        coalesced = e.coalescedTouches(for: t) ?? [t]
        predicted = e.predictedTouches(for: t) ?? []
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = touch, touches.contains(t) else { return }
        take(event)
        state = .changed
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = touch, touches.contains(t) else { return }
        take(event)
        predicted = []
        state = .ended
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = touch, touches.contains(t) else { return }
        state = .cancelled
    }
    override func reset() { touch = nil; coalesced = []; predicted = [] }
}
