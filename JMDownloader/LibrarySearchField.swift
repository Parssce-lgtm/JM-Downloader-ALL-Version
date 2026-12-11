import SwiftUI

struct LibrarySearchField: View {
    @Environment(\.colorScheme) private var colorScheme
    let prompt: String
    @Binding var query: String
    let focused: FocusState<Bool>.Binding
    let fieldID: String
    let submitID: String
    let submit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $query)
                .focused(focused)
                .submitLabel(.search)
                .onSubmit(submit)
                .accessibilityIdentifier(fieldID)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .accessibilityLabel(tr("清除搜索"))
            }
            Button(tr("搜索"), action: submit)
                .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier(submitID)
        }
        .font(.subheadline)
        .buttonStyle(.plain)
        .tint(.primary)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.background, in: Capsule())
        .overlay {
            if colorScheme == .dark {
                Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }
}
