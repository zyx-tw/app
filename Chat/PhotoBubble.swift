import SwiftUI
import ZyxUI

/// A picture that is its own bubble: as big as the picture in proportion, inside `Control.photoWidth` by
/// `Control.photoHeight`, filled edge to edge and cut by the bubble's corners, with no room and no fill around it.
/// A tall screenshot is as tall as the cap, and as narrow as it is in proportion.
public enum PhotoBubble {
    /// The size a picture of `size` takes, in proportion, inside the cap.
    public static func fit(_ size: CGSize, width: CGFloat = Control.photoWidth, height: CGFloat = Control.photoHeight) -> CGSize {
        guard size.width > 0, size.height > 0 else { return CGSize(width: width, height: height) }
        let scale = min(width / size.width, height / size.height, 1)
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }
}

public extension ChatRun {
    /// The place of one of `count` bubbles of a message in a run that is `self` as a whole: a message of pictures
    /// and words reads as one run, joined to the bubbles around it as the message is.
    func part(_ index: Int, of count: Int) -> ChatRun {
        guard count > 1 else { return self }
        let opensRun = self == .alone || self == .first
        let closesRun = self == .alone || self == .last
        if index == 0 { return opensRun ? .first : .middle }
        if index == count - 1 { return closesRun ? .last : .middle }
        return .middle
    }
}
