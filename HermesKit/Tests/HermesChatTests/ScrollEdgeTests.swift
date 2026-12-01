import Testing

@testable import HermesChat

@Suite("Scroll edge")
struct ScrollEdgeTests {
    // The composer's top edge sits at y = 600 on screen.

    @Test("content ending at the composer is at the bottom")
    func atEnd() {
        #expect(ScrollEdge.isNearBottom(contentEnd: 600, visibleEnd: 600))
    }

    @Test("content ending a few points under the composer still counts as the bottom")
    func withinTolerance() {
        #expect(ScrollEdge.isNearBottom(contentEnd: 630, visibleEnd: 600))
    }

    @Test("content going on under the composer is not at the bottom")
    func scrolledUp() {
        #expect(!ScrollEdge.isNearBottom(contentEnd: 700, visibleEnd: 600))
        #expect(!ScrollEdge.isNearBottom(contentEnd: 5_000, visibleEnd: 600))
    }

    @Test("content shorter than the screen, ending above the composer, is at the bottom")
    func shortContent() {
        #expect(ScrollEdge.isNearBottom(contentEnd: 200, visibleEnd: 600))
    }
}

@Suite("Drag back")
struct DragBackTests {
    @Test("dragging towards older lines past the distance counts, a small or downward drag does not")
    func dragBack() {
        #expect(ScrollEdge.isDraggingBack(from: 1_000, to: 980))
        #expect(!ScrollEdge.isDraggingBack(from: 1_000, to: 995))
        #expect(!ScrollEdge.isDraggingBack(from: 1_000, to: 1_100))
    }
}

@Suite("Scroll metrics")
struct ScrollMetricsTests {
    // An iPhone screen: 874 points high, a 106-point navigation bar, a 95-point composer, and a
    // keyboard that adds 336 points under the composer. The container is what is left between them.

    func metrics(content: Double, offset: Double? = nil, keyboard: Bool = false) -> ScrollMetrics {
        let bottom: Double = keyboard ? 431 : 95
        return ScrollMetrics(
            contentHeight: content,
            offset: offset ?? -106,
            containerHeight: 874 - 106 - bottom,
            topInset: 106,
            bottomInset: bottom
        )
    }

    /// The offset that brings the end of the content to the top of the composer.
    func endOffset(content: Double, keyboard: Bool = false) -> Double {
        content + (keyboard ? 431 : 95) - 874
    }

    @Test("values measured in the simulator: at the end, then 16 points short of it")
    func measured() {
        let atEnd = ScrollMetrics(contentHeight: 1648, offset: 1068, containerHeight: 498, topInset: 82, bottomInset: 98)
        #expect(atEnd.isNearBottom)
        #expect(!atEnd.fitsInView)
        let short = ScrollMetrics(contentHeight: 1648, offset: 1052, containerHeight: 498, topInset: 82, bottomInset: 98)
        #expect(short.isNearBottom)
        let atTop = ScrollMetrics(contentHeight: 1648, offset: -82, containerHeight: 498, topInset: 82, bottomInset: 98)
        #expect(!atTop.isNearBottom)
    }

    @Test("a short conversation fits and is at the bottom")
    func shortContent() {
        let short = metrics(content: 300)
        #expect(short.fitsInView)
        #expect(short.isNearBottom)
    }

    @Test("a long conversation scrolled to its end is at the bottom, scrolled up it is not")
    func longContent() {
        // The end: the offset that brings the bottom of the content to the top of the composer.
        let end = metrics(content: 2_000, offset: endOffset(content: 2_000))
        #expect(!end.fitsInView)
        #expect(end.isNearBottom)
        #expect(!metrics(content: 2_000, offset: 500).isNearBottom)
    }

    @Test("the keyboard opening over a short conversation that still fits scrolls nothing")
    func keyboardOverShortContent() {
        #expect(ScrollEdge.follow(from: metrics(content: 300), to: metrics(content: 300, keyboard: true)) == .none)
    }

    @Test("the keyboard opening over a conversation it no longer fits in follows the end")
    func keyboardOverMediumContent() {
        #expect(ScrollEdge.follow(from: metrics(content: 500), to: metrics(content: 500, keyboard: true)) == .end)
    }

    @Test("the keyboard opening at the end of a long conversation follows the end")
    func keyboardOpensAtEnd() {
        let offset = endOffset(content: 2_000)
        let follow = ScrollEdge.follow(
            from: metrics(content: 2_000, offset: offset),
            to: metrics(content: 2_000, offset: offset, keyboard: true)
        )
        #expect(follow == .end)
    }

    @Test("the keyboard closing at the end of a long conversation goes back to the end, not past it")
    func keyboardClosesAtEnd() {
        let offset = endOffset(content: 2_000, keyboard: true)
        let closed = metrics(content: 2_000, offset: offset)
        #expect(closed.offset > closed.endOffset)
        #expect(ScrollEdge.follow(from: metrics(content: 2_000, offset: offset, keyboard: true), to: closed) == .end)
    }

    @Test("the keyboard closing over a conversation that fits again goes back to the top")
    func keyboardClosesOverMediumContent() {
        let offset = endOffset(content: 500, keyboard: true)
        let follow = ScrollEdge.follow(
            from: metrics(content: 500, offset: offset, keyboard: true),
            to: metrics(content: 500, offset: offset)
        )
        #expect(follow == .top)
    }

    @Test("the keyboard closing while the reader is scrolled up, away from the end, leaves the transcript")
    func keyboardClosesScrolledUp() {
        let follow = ScrollEdge.follow(
            from: metrics(content: 2_000, offset: 500, keyboard: true),
            to: metrics(content: 2_000, offset: 500)
        )
        #expect(follow == .none)
    }

    @Test("the keyboard opening while the reader is scrolled up leaves the transcript where it is")
    func keyboardScrolledUp() {
        let follow = ScrollEdge.follow(
            from: metrics(content: 2_000, offset: 500),
            to: metrics(content: 2_000, offset: 500, keyboard: true)
        )
        #expect(follow == .none)
    }

    @Test("a short conversation that grows past the screen follows the end")
    func contentStopsFitting() {
        #expect(ScrollEdge.follow(from: metrics(content: 600), to: metrics(content: 900)) == .end)
    }

    @Test("a short conversation that grows past the screen while nothing arrives stays where it is")
    func unfoldedBlockStaysPut() {
        #expect(ScrollEdge.follow(from: metrics(content: 600), to: metrics(content: 900), followsGrowth: false) == .none)
        // The keyboard still pulls the end up.
        #expect(
            ScrollEdge.follow(from: metrics(content: 500), to: metrics(content: 500, keyboard: true), followsGrowth: false)
                == .end
        )
    }

    @Test("a long conversation growing under the reader is left to the existing scroll logic")
    func longContentGrows() {
        let offset = endOffset(content: 2_000)
        let follow = ScrollEdge.follow(
            from: metrics(content: 2_000, offset: offset),
            to: metrics(content: 2_300, offset: offset)
        )
        #expect(follow == .none)
    }

    @Test("the end offset is the top of content that fits")
    func endOffsetOfShortContent() {
        #expect(metrics(content: 300).endOffset == -106)
        #expect(metrics(content: 2_000).endOffset == endOffset(content: 2_000))
    }
}
