import SwiftUI

// Keep the scroll view at its full size. Only the space reserved in the form
// and the clipping boundary move, so the top edge stays attached to the button.
private struct RevealLayout: Layout {
    var fraction: CGFloat
    var animatableData: CGFloat {
        get { fraction }
        set { fraction = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(.init(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * fraction)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: .init(width: bounds.width, height: nil))
    }
}

struct ExpandingPanel<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let expanded: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        RevealLayout(fraction: expanded ? 1 : 0) {
            content()
                .transaction { $0.animation = nil }
                .padding(.top, 6)
        }
        .clipShape(.rect(cornerRadius: 9))
        .animation(reduceMotion ? nil : .easeInOut(duration: expanded ? 0.29 : 0.22), value: expanded)
        .allowsHitTesting(expanded)
        .disabled(!expanded)
        .accessibilityHidden(!expanded)
    }
}
