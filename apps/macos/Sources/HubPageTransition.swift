import SwiftUI

struct HubPageTransition<Page: Hashable, Content: View>: View {
    let selection: Page
    var animate = true
    var order: ((Page) -> Int)? = nil
    @ViewBuilder let content: (Page) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previousSelection: Page?
    @State private var movingForward = true

    private var pageTransition: AnyTransition {
        if reduceMotion { return .identity }
        let enterOffset: CGFloat = movingForward ? 14 : -14
        let exitOffset: CGFloat = movingForward ? -10 : 10
        return .asymmetric(
            insertion: .offset(y: enterOffset).combined(with: .opacity),
            removal: .offset(y: exitOffset).combined(with: .opacity)
        )
    }

    var body: some View {
        ZStack {
            content(selection)
                .id(selection)
                .transition(pageTransition)
        }
        .clipped()
        .onChange(of: selection) { oldValue, newValue in
            if let order {
                movingForward = order(newValue) >= order(oldValue)
            }
            previousSelection = oldValue
        }
        .animation(reduceMotion || !animate ? nil : .easeOut(duration: 0.18), value: selection)
    }
}
