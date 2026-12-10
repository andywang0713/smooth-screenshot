import CoreGraphics

/// Posts synthetic wheel events at the current mouse position. The cursor is
/// moved over the target by `ScrollCaptureCoordinator` before the session runs.
@MainActor
final class EventScrollDriver: ScrollDriver {
    private let units: CGScrollEventUnit

    init(units: CGScrollEventUnit = .pixel) {
        self.units = units
    }

    func scroll(units value: Int) async {
        guard value != 0 else { return }
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: units,
            wheelCount: 1,
            wheel1: Int32(clamping: value),
            wheel2: 0,
            wheel3: 0
        ) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.post(tap: .cghidEventTap)
        // Give the event a chance to enter the target app's event queue before
        // the sampler takes the first settle frame.
        try? await Task.sleep(for: .milliseconds(12))
    }
}
