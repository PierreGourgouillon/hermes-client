/// Where a scroll view stands relative to the end of its content.
public enum ScrollEdge {
    /// Default distance, in points, under which the reader counts as being at the bottom.
    public static let defaultTolerance = 40.0

    /// Whether the end of the content is in view, give or take `tolerance` points.
    ///
    /// Both positions are vertical coordinates in the same space, growing downwards:
    /// - Parameters:
    ///   - contentEnd: Where the content ends (the bottom of the last message).
    ///   - visibleEnd: Where the visible part ends: the top of whatever covers the bottom of the
    ///     scroll view, such as the floating composer.
    public static func isNearBottom(
        contentEnd: Double,
        visibleEnd: Double,
        tolerance: Double = defaultTolerance
    ) -> Bool {
        contentEnd <= visibleEnd + tolerance
    }

    /// Distance, in points, the reader drags back towards older lines before the keyboard hides.
    public static let dragBackDistance = 12.0

    /// Whether a drag that started at offset `start` and is now at `offset` went back towards older lines
    /// (up the transcript) by more than `dragBackDistance`.
    public static func isDraggingBack(from start: Double, to offset: Double) -> Bool {
        offset < start - dragBackDistance
    }

    /// Where a change of the scroll view's geometry should scroll it, if anywhere.
    ///
    /// - The visible part changed size (the keyboard opened or closed) and left the content scrolled past
    ///   its end: the scroll view does not pull it back by itself, which leaves blank space under the last
    ///   line. It goes back to the end, or to the top when the content now fits.
    /// - The reader was at the bottom, and either the visible part got shorter (the keyboard opened, the
    ///   composer grew) or the content stopped fitting in it (a message was sent, a reply grew): the end
    ///   follows, so the newest line stays just above the composer.
    ///
    /// Content that still fits is otherwise left alone: it has nowhere to scroll, and asking a scroll view
    /// to bring its end to the bottom then moves the content out of its bounds.
    ///
    /// `followsGrowth` is `false` when nothing is arriving (no reply streams): content that stops fitting then
    /// grew because the reader unfolded a block, and the transcript stays where the reader is looking.
    public static func follow(
        from old: ScrollMetrics, to new: ScrollMetrics, followsGrowth: Bool = true
    ) -> ScrollFollow {
        let resized = abs(new.visibleHeight - old.visibleHeight) > 0.5
        if resized, new.offset > new.endOffset + 0.5 {
            return new.fitsInView ? .top : .end
        }
        guard old.isNearBottom, !new.fitsInView, !new.isNearBottom else { return .none }
        let stoppedFitting = old.fitsInView && followsGrowth
        return new.visibleHeight < old.visibleHeight || stoppedFitting ? .end : .none
    }
}

/// Where to scroll after a change of the scroll view's geometry, see `ScrollEdge.follow(from:to:)`.
public enum ScrollFollow: Equatable, Sendable {
    /// Leave the scroll view where it is.
    case none
    /// Scroll to the end of the content.
    case end
    /// Scroll to the top of the content, which fits.
    case top
}

/// The vertical geometry of a scroll view, as SwiftUI's `ScrollGeometry` reports it, in points.
///
/// Measured on iOS 27: `containerSize` is the part of the scroll view not covered by its insets (the
/// navigation bar above, the composer and the keyboard below), and the content offset is `-topInset`
/// when the first line is at the top of that part.
public struct ScrollMetrics: Equatable, Sendable {
    /// Height of the whole content, insets excluded.
    public var contentHeight: Double
    /// The content offset: `-topInset` when the first line is at the top of the visible part.
    public var offset: Double
    /// Height of the visible part: the scroll view less what covers its top and bottom.
    public var containerHeight: Double
    /// What covers the top of the scroll view, such as the navigation bar.
    public var topInset: Double
    /// What covers the bottom of the scroll view, such as the composer and the keyboard.
    public var bottomInset: Double

    public init(contentHeight: Double, offset: Double, containerHeight: Double, topInset: Double, bottomInset: Double) {
        self.contentHeight = contentHeight
        self.offset = offset
        self.containerHeight = containerHeight
        self.topInset = topInset
        self.bottomInset = bottomInset
    }

    /// Height of the part of the scroll view not covered by its insets.
    public var visibleHeight: Double {
        containerHeight
    }

    /// The offset of the end of the content: its bottom at the bottom of the visible part, or its top at
    /// the top when it fits.
    public var endOffset: Double {
        max(contentHeight - visibleHeight, 0) - topInset
    }

    /// Whether the whole content fits in the visible part: there is then nothing to scroll.
    public var fitsInView: Bool {
        contentHeight <= visibleHeight + 0.5
    }

    /// Whether the end of the content is in view, give or take `ScrollEdge.defaultTolerance`.
    /// Content that fits is always at the bottom.
    public var isNearBottom: Bool {
        // Both in content coordinates: where the content ends, and where the visible part ends.
        fitsInView
            || ScrollEdge.isNearBottom(
                contentEnd: contentHeight,
                visibleEnd: offset + topInset + visibleHeight
            )
    }
}
