import Foundation

/// A request to scroll to a row. Each one is new, so the same button works twice.
struct GridJump: Equatable {
    let id = UUID()
    let row: Int
    /// Selects the row as well. Used on the Mac after a change.
    var selects = false
}

/// Sizes shared by both grids. The font comes from DevStyle.
enum GridMetrics {
    static let columnWidth: CGFloat = 140
    static let numberWidth: CGFloat = 84
    static let padding: CGFloat = 6
    /// The background of the header row: the second colour is a transparent tint over the first.
    static let headerColors = ["panel", "accent-soft"]
    static func rowHeight(fontSize: CGFloat) -> CGFloat { (fontSize * 1.9).rounded(.up) }
}
