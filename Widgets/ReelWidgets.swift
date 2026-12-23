import ActivityKit
import SwiftUI
import WidgetKit

@main
struct ReelWidgets: WidgetBundle {
    var body: some Widget { ReelLiveActivity() }
}

/// How far the video is, in the Dynamic Island and on the Lock Screen.
struct ReelLiveActivity: Widget {
    private static let tint = Color(red: 1, green: 0.42, blue: 0.21)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ReelAttributes.self) { context in
            HStack(spacing: 14) {
                Ring(state: context.state, stale: context.isStale, tint: Self.tint).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.title).font(.headline).lineLimit(1)
                    Text(status(context)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                if !context.state.isDone { Text(percent(context.state)).font(.title3.weight(.semibold)).monospacedDigit() }
            }
            .padding(16)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Ring(state: context.state, stale: context.isStale, tint: Self.tint).frame(width: 36, height: 36).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !context.state.isDone { Text(percent(context.state)).font(.title3.weight(.semibold)).monospacedDigit().padding(.trailing, 4) }
                }
                DynamicIslandExpandedRegion(.center) { Text(context.attributes.title).font(.headline).lineLimit(1) }
                DynamicIslandExpandedRegion(.bottom) { Text(status(context)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
            } compactLeading: {
                Image(systemName: symbol(context)).foregroundStyle(Self.tint)
            } compactTrailing: {
                if context.state.isDone { Text("Done").foregroundStyle(Self.tint) } else { Text(percent(context.state)).monospacedDigit().foregroundStyle(Self.tint) }
            } minimal: {
                Ring(state: context.state, stale: context.isStale, tint: Self.tint)
            }
        }
    }

    private func percent(_ s: ReelAttributes.ContentState) -> String { "\(Int(min(max(s.part, 0), 1) * 100))%" }

    /// iOS marks it stale when the app hasn't reported for a while: it was stopped.
    private func status(_ c: ActivityViewContext<ReelAttributes>) -> String {
        c.isStale && !c.state.isDone ? "Open GPX to Reel to carry on" : c.state.status
    }

    private func symbol(_ c: ActivityViewContext<ReelAttributes>) -> String {
        c.state.isDone ? "checkmark" : c.state.isWaiting || c.isStale ? "pause.fill" : "map.fill"
    }
}

private struct Ring: View {
    let state: ReelAttributes.ContentState
    let stale: Bool
    let tint: Color

    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.25), lineWidth: 3)
            Circle().trim(from: 0, to: state.isDone ? 1 : min(max(state.part, 0), 1)).stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
            Image(systemName: state.isDone ? "checkmark" : state.isWaiting || stale ? "pause.fill" : "map.fill").font(.caption2.weight(.bold)).foregroundStyle(tint)
        }
        .padding(2)
    }
}
