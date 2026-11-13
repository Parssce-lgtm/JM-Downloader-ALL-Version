import SwiftUI

struct ComicThumbnailFace<Cover: View>: View {
    let title: String
    let cardWidth: CGFloat
    @ViewBuilder let cover: () -> Cover

    var body: some View {
        let inset: CGFloat = 6
        let width = cardWidth - inset * 2
        let cardShape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(spacing: 6) {
            Color.clear.frame(width: width, height: width * 1.5)
                .overlay { cover() }
                .clipShape(cardShape.inset(by: inset))
            Text(title)
                .font(.caption)
                .lineLimit(1, reservesSpace: true)
                .truncationMode(.tail)
                .frame(width: width, alignment: .leading)
        }
        .padding(inset)
        .frame(width: cardWidth)
        .modifier(ComicCardStyle())
        .clipShape(cardShape)
        .contentShape(cardShape)
    }
}

struct ThumbnailProgressButton: View {
    let job: DownloadJob
    let tint: Color
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let exporting = job.state == .exporting
        let progress = min(1, max(0, job.displayProgress))
        Button(action: action) {
            ZStack {
                Circle().strokeBorder(.primary.opacity(0.16), lineWidth: 2)
                if progress > 0 {
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .scaleEffect(x: exporting ? -1 : 1)
                        .padding(1)
                }
                Image(systemName: job.state.isRunning ? "pause.fill" : "play.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 30, height: 30)
            .background(.regularMaterial, in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .linear(duration: 0.15), value: progress)
        .accessibilityLabel(job.state.isRunning ? "暂停任务" : "继续下载")
        .accessibilityValue("\(job.state.label) \(Int(progress * 100))%")
        .accessibilityIdentifier("thumbnailProgress-" + job.comic.id)
    }
}
