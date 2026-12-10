import Foundation

/// Where a picture badge sits in a line of words, on the Mac and the iPhone: how far its bottom is from the baseline
/// so its middle is the line's middle. Rounded to whole points, so its edges stay sharp.
public enum BadgeFit {
    public static func offset(height: Double, middle: Double) -> Double {
        (middle - height / 2).rounded()
    }
}
