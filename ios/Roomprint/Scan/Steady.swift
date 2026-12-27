import Foundation

/// Picks the moment to take a photo that is due.
///
/// A turning phone blurs its picture and leaves the depth map a little off the place the camera
/// is said to be: at 50 degrees a second that is centimetres on a table two metres away. Nearly
/// every turn has a calmer moment within a second, so a photo that is due waits for one. After
/// that anything under `most` will do, because a blurred view still tells more than none.
struct Steady {
    /// Degrees a second.
    static let calm: Float = 20, most: Float = 50
    /// Seconds a photo that is due waits for a calm moment.
    static let patience: TimeInterval = 1

    private var dueSince: TimeInterval?

    /// Whether to take the photo now.
    /// - Parameters:
    ///   - due: a view is wanted from here that no photo has yet
    ///   - turning: how fast the phone is turning, in degrees a second
    ///   - now: the frame's time, in seconds
    mutating func take(due: Bool, turning: Float, now: TimeInterval) -> Bool {
        guard due else { dueSince = nil; return false }
        let since = dueSince ?? now
        dueSince = since
        guard turning <= (now - since >= Self.patience ? Self.most : Self.calm) else { return false }
        dueSince = nil
        return true
    }
}
