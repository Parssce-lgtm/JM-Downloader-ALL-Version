import SwiftUI

struct SearchActivityArtwork: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Group {
            if #available(iOS 17, *), !reduceMotion {
                PhaseAnimator([0, 1, 2, 3]) { phase in
                    artwork(phase: phase == 3 ? 1 : phase)
                } animation: { _ in .smooth(duration: 0.65, extraBounce: 0.08) }
            } else { artwork(phase: 1) }
        }.frame(width: 100, height: 68).accessibilityHidden(true)
    }
    private func artwork(phase: Int) -> some View {
        ZStack {
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(0..<3) { book in
                    Image(systemName: "book.closed")
                        .font(.system(size: 27, weight: .light))
                        .opacity(book == phase ? 1 : 0.25)
                        .offset(y: book == phase ? -5 : 0)
                }
            }.offset(y: -4)
            Image(systemName: "magnifyingglass")
                .font(.system(size: 26, weight: .semibold))
                .shadow(color: Color(uiColor: .systemBackground), radius: 2)
                .offset(x: CGFloat(phase - 1) * 29, y: 17)
        }.foregroundStyle(.primary).symbolRenderingMode(.monochrome)
    }
}

enum SearchDisplayProgress {
    static func percent(startedAt: Date, now: Date) -> Int {
        let elapsed = max(0, now.timeIntervalSince(startedAt))
        return min(95, max(3, Int(95 - 92 * exp(-elapsed / 12))))
    }
}

struct SimulatedSearchProgressText: View {
    let startedAt: Date
    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 0.5)) { context in
            Text(String(format: tr("正在搜索 · %ld%%"), SearchDisplayProgress.percent(startedAt: startedAt, now: context.date)))
                .monospacedDigit().accessibilityIdentifier("simulatedSearchProgress")
        }
    }
}
