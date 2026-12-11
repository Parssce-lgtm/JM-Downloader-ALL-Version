import ActivityKit
import SwiftUI
import WidgetKit

@main
struct DownloadIsland: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            VStack(alignment: .leading) {
                HStack {
                    Text(context.state.finished ? context.state.localized("下载完成") : context.state.localized("正在下载") + " · " + String(context.state.total))
                    Spacer()
                    status(context.state)
                }
                ProgressView(value: Double(context.state.percent), total: 100)
            }.padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 8) {
                        if context.state.finished {
                            Text(context.state.localized("下载完成")).font(.headline)
                            Spacer()
                        } else {
                            Group {
                                if let data = context.state.cover, let cover = UIImage(data: data) {
                                    Image(uiImage: cover).resizable().scaledToFill()
                                } else { Image(systemName: "book.closed") }
                            }
                            .frame(width: 36, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .offset(y: -6)
                            .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(context.state.title ?? context.state.localized("漫画下载")).font(.headline).lineLimit(2)
                                Text(context.state.localized(context.state.stage?.label ?? "正在下载")).font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        status(context.state)
                            .fixedSize(horizontal: true, vertical: false)
                            .offset(y: context.state.finished ? 0 : -6)
                    }.accessibilityElement(children: .combine)
                }
            } compactLeading: {
                Image(systemName: context.state.symbol)
            } compactTrailing: {
                status(context.state)
            } minimal: {
                if context.state.finished { Image(systemName: "checkmark") }
                else { ProgressView(value: Double(context.state.percent), total: 100).progressViewStyle(.circular) }
            }
        }
    }

    @ViewBuilder private func status(_ state: DownloadActivityAttributes.ContentState) -> some View {
        if state.finished { Image(systemName: "checkmark").accessibilityLabel(state.localized("下载完成")) }
        else { Text("\(state.percent)%").monospacedDigit() }
    }
}
