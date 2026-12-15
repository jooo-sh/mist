import SwiftUI
import UIKit

// Two-finger horizontal swipes on a Mac trackpad (or Magic Mouse). Mouse clicks and drags never
// reach this recognizer, so it can't steal clicks from buttons the way a DragGesture does on
// Mac Catalyst. On iPhone and iPad it does nothing; touch screens use DragGesture instead.

struct TrackpadSwipeValue {
    var translation: CGFloat
    /// Where the swipe would come to rest if it kept its current speed, like
    /// `DragGesture.Value.predictedEndTranslation`.
    var predictedEndTranslation: CGFloat
}

extension View {
    /// Calls `onChanged` while a horizontal two-finger swipe is in progress and `onEnded` when it
    /// stops. `onEnded` gets nil when the system cancels the swipe.
    func trackpadSwipe(onChanged: @escaping (TrackpadSwipeValue) -> Void,
                       onEnded: @escaping (TrackpadSwipeValue?) -> Void) -> some View {
        #if targetEnvironment(macCatalyst)
        gesture(TrackpadSwipe(onChanged: onChanged, onEnded: onEnded))
        #else
        self
        #endif
    }

    /// Swipe right with two fingers to go back, like the trackpad gesture in Mac apps.
    func trackpadSwipeBack(enabled: Bool = true, perform: @escaping () -> Void) -> some View {
        #if targetEnvironment(macCatalyst)
        trackpadSwipe(onChanged: { _ in }, onEnded: { value in
            guard enabled, let value else { return }
            if value.translation > 60 || value.predictedEndTranslation > 160 { perform() }
        })
        #else
        self
        #endif
    }
}

#if targetEnvironment(macCatalyst)
private struct TrackpadSwipe: UIGestureRecognizerRepresentable {
    let onChanged: (TrackpadSwipeValue) -> Void
    let onEnded: (TrackpadSwipeValue?) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return false }
            // Only horizontal swipes; vertical ones belong to the scroll view underneath.
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y) * 1.2
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.allowedScrollTypesMask = .continuous
        // Scroll events only: no clicks, drags or touches.
        pan.allowedTouchTypes = []
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let x = pan.translation(in: pan.view).x
        let value = TrackpadSwipeValue(translation: x, predictedEndTranslation: x + pan.velocity(in: pan.view).x * 0.25)
        switch pan.state {
        case .began, .changed: onChanged(value)
        case .ended: onEnded(value)
        case .cancelled, .failed: onEnded(nil)
        default: break
        }
    }
}
#endif
