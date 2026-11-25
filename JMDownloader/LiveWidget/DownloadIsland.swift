import ActivityKit
import SwiftUI
import WidgetKit

@main
struct DownloadIsland: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            VStack(alignment: .leading) {
                HStack {
                    Text(context.state.finished ? "下载完成" : "正在下载 · \(context.state.total) 部漫画")
                    Spacer()
                    status(context.state)
                }
                ProgressView(value: Double(context.state.percent), total: 100)
            }.padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: "arrow.down.circle") }
                DynamicIslandExpandedRegion(.trailing) { status(context.state) }
            } compactLeading: {
                Image(systemName: "arrow.down.circle")
            } compactTrailing: {
                status(context.state)
            } minimal: {
                if context.state.finished { Image(systemName: "checkmark") }
                else { ProgressView(value: Double(context.state.percent), total: 100).progressViewStyle(.circular) }
            }
        }
    }

    @ViewBuilder private func status(_ state: DownloadActivityAttributes.ContentState) -> some View {
        if state.finished { Image(systemName: "checkmark").accessibilityLabel("全部完成") }
        else { Text("\(state.percent)%").monospacedDigit() }
    }
}
