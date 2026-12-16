import SwiftUI

extension View {
    func readerToolbarAppearance(_ scheme: ColorScheme) -> some View {
        toolbarBackground(.automatic, for: .navigationBar)
            .toolbarColorScheme(scheme, for: .navigationBar)
    }
}

// Use just one interactive system glass surface. Its tint and symbol color
// come from the reader's appearance, not the content-dependent bar traits.
struct ReaderTrailingControl<Content: View>: ToolbarContent {
    let scheme: ColorScheme
    var circular = true
    @ViewBuilder let content: () -> Content

    @ToolbarContentBuilder var body: some ToolbarContent {
        #if compiler(>=6.2)
        if #available(iOS 26, *), !AppAppearance.forceTraditional {
            ToolbarItem(placement: .navigationBarTrailing) {
                content()
                    .buttonStyle(.glass(.regular.tint(
                        scheme == .dark ? Color.black.opacity(0.62) : Color.white.opacity(0.72)
                    )))
                    .buttonBorderShape(circular ? .circle : .capsule)
                    .controlSize(.large)
                    .environment(\.colorScheme, scheme)
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigationBarTrailing) { content() }
        }
        #else
        ToolbarItem(placement: .navigationBarTrailing) { content() }
        #endif
    }
}
