import UIKit

/// Where to scroll so a focused field sits above the keyboard.
package enum KeyboardScroll {
    /// Rects are in the scroll view's bounds coordinate space, the same space as
    /// `convert(_:to: scrollView)`. Returns nil when the field is already in view
    /// or the content cannot move any further. `contentInset` is the scroll view's `adjustedContentInset`:
    /// the offset may go as far as `-top` and as far as the content plus `bottom`.
    package static func targetOffset(
        fieldRect: CGRect,
        bounds: CGRect,
        contentSize: CGSize,
        contentOffset: CGPoint,
        keyboardFrame: CGRect,
        padding: CGFloat = 24,
        contentInset: UIEdgeInsets = .zero
    ) -> CGPoint? {
        let visibleTop = bounds.minY
        let visibleBottom = min(bounds.maxY, keyboardFrame.minY)
        let topLimit = visibleTop + padding
        let bottomLimit = visibleBottom - padding

        // Positive: the field extends below the keyboard. Negative maxDelta: it starts above the visible top.
        let minDelta = fieldRect.maxY - bottomLimit
        let maxDelta = fieldRect.minY - topLimit

        let delta: CGFloat
        if minDelta > 0 {
            delta = minDelta
        } else if maxDelta < 0 {
            delta = maxDelta
        } else {
            return nil
        }

        var offset = contentOffset
        offset.y += delta
        let minOffsetY = -contentInset.top
        let maxOffsetY = max(minOffsetY, contentSize.height - bounds.height + contentInset.bottom)
        offset.y = min(max(minOffsetY, offset.y), maxOffsetY)
        if abs(offset.y - contentOffset.y) < 0.5 {
            return nil
        }
        return offset
    }
}
