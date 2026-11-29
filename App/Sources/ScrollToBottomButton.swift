import HermesChat
import SwiftUI

/// The round arrow that brings a conversation back to its newest message. It floats just above the
/// composer and shows only while the reader is scrolled away from the bottom.
struct ScrollToBottomButton: View {
    static let size: CGFloat = 40

    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: Self.size, height: Self.size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Scroll to bottom")
    }
}

extension View {
    /// Floats the scroll-to-bottom button above this view (the composer inset), centered, while
    /// `isVisible` is `true`. The button sits wholly above the view's top edge, and does not change the
    /// view's height, so the messages do not jump.
    func scrollToBottomButton(isVisible: Bool, action: @escaping () -> Void) -> some View {
        overlay(alignment: .top) {
            if isVisible {
                ScrollToBottomButton(action: action)
                    .offset(y: -(ScrollToBottomButton.size + 10))
                    .transition(.scale.combined(with: .opacity))
            }
        }
    }
}
