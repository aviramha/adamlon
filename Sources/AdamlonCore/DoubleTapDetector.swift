import Foundation

/// Recognizes two quick taps of a modifier key, from repeated looks at the keyboard.
public struct DoubleTapDetector {
    private static let longestTap = 0.3, longestGap = 0.35

    private var pressedAt: Double?      // of a press that may still become a tap
    private var firstTapEnded: Double?
    private var wasDown = true          // a key held from before does not count
    private var events: Int?

    public init() {}

    /// - Parameter otherEvents: how many keys and mouse buttons were pressed so far. Any in between, as in typing a
    ///   capital letter, and it was not a double tap.
    /// - Returns: true when the second tap ends.
    public mutating func update(time: Double, isDown: Bool, othersDown: Bool, otherEvents: Int) -> Bool {
        defer { (wasDown, events) = (isDown, otherEvents) }
        if othersDown || (events != nil && events != otherEvents) {
            (pressedAt, firstTapEnded) = (nil, nil)
            return false
        }
        if isDown && !wasDown {
            pressedAt = time
            if let ended = firstTapEnded, time - ended > Self.longestGap { firstTapEnded = nil }
        } else if !isDown && wasDown {
            defer { pressedAt = nil }
            guard let start = pressedAt, time - start <= Self.longestTap else {
                firstTapEnded = nil
                return false
            }
            if firstTapEnded != nil {
                firstTapEnded = nil
                return true
            }
            firstTapEnded = time
        }
        return false
    }
}
