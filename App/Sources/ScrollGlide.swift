import SwiftUI

/// Stops a scroll view's glide after a flick.
///
/// While a scroll view still glides, SwiftUI drops a scroll asked for through `ScrollPosition` or
/// `ScrollViewProxy`: the glide runs to its end first. UIKit stops a glide when the offset is set, so the
/// underlying `UIScrollView` is set to where it already is. `ScrollGlideAnchor`, put inside the scroll
/// view's content, finds that scroll view. A no-op on macOS.
@MainActor
final class ScrollGlide {
    #if os(iOS)
        weak var scrollView: UIScrollView?
    #endif

    /// Stops the glide, if the scroll view is gliding. Its scroll phase then turns idle.
    func stop() {
        #if os(iOS)
            guard let scrollView, scrollView.isDecelerating else { return }
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        #endif
    }
}

#if os(iOS)
    /// An empty view, put inside a scroll view's content, that hands the `UIScrollView` hosting it to a
    /// `ScrollGlide`.
    struct ScrollGlideAnchor: UIViewRepresentable {
        let glide: ScrollGlide

        func makeUIView(context: Context) -> AnchorView {
            let view = AnchorView()
            view.glide = glide
            view.isUserInteractionEnabled = false
            return view
        }

        func updateUIView(_ view: AnchorView, context: Context) {
            view.glide = glide
            view.attach()
        }

        final class AnchorView: UIView {
            weak var glide: ScrollGlide?

            override func didMoveToWindow() {
                super.didMoveToWindow()
                attach()
            }

            /// Hands the nearest enclosing scroll view to the glide.
            func attach() {
                var ancestor = superview
                while let view = ancestor, !(view is UIScrollView) {
                    ancestor = view.superview
                }
                if let scrollView = ancestor as? UIScrollView {
                    glide?.scrollView = scrollView
                }
            }
        }
    }
#else
    /// No glide to stop on macOS.
    struct ScrollGlideAnchor: View {
        let glide: ScrollGlide

        var body: some View {
            EmptyView()
        }
    }
#endif
