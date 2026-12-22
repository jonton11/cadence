import ActivityKit
import SwiftUI
import WidgetKit

struct WorkoutLiveActivity: Widget {
    private typealias Context = ActivityViewContext<WorkoutActivityAttributes>
    private let olive = Color(red: 0.78, green: 0.84, blue: 0.58)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WorkoutActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label(context.attributes.workout, systemImage: "dumbbell.fill")
                        .lineLimit(1)
                    Spacer()
                    count(context)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    prescription(context)
                    Spacer(minLength: 0)
                    if let end = deadline(context) {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text("Rest").font(.caption).foregroundStyle(.secondary)
                            timer(end).font(.title2.bold()).frame(width: 86)
                        }
                    }
                }
                ProgressView(value: progress(context)).tint(.primary)
            }
            .padding(16)
            .widgetURL(HomeWidgetLink.resume(context.attributes.sessionID).url)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.workout, systemImage: "dumbbell.fill")
                        .font(.caption.bold()).lineLimit(1).foregroundStyle(olive)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(context.state.completed)/\(context.state.total) sets")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).padding(.trailing, 8)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        prescription(context)
                        Spacer(minLength: 4)
                        if let end = deadline(context) {
                            timer(end).font(.title3.bold()).foregroundStyle(olive).frame(width: 78)
                        }
                    }.padding(.horizontal, 6)
                }
            } compactLeading: {
                Image(systemName: "dumbbell.fill").foregroundStyle(olive)
            } compactTrailing: {
                if let end = deadline(context) {
                    timer(end).frame(width: 46).font(.caption.bold())
                } else {
                    Text("\(context.state.completed)/\(context.state.total)").font(.caption.monospacedDigit())
                }
            } minimal: {
                if let end = deadline(context) {
                    // When another Live Activity shares the island, prioritize time over branding.
                    timer(end).font(.caption2.bold()).lineLimit(1).frame(maxWidth: 34)
                        .foregroundStyle(olive)
                } else {
                    Image(systemName: context.state.target == nil ? "checkmark" : "dumbbell.fill").foregroundStyle(olive)
                }
            }
            .widgetURL(HomeWidgetLink.resume(context.attributes.sessionID).url)
            .keylineTint(olive)
        }
    }

    private func deadline(_ context: Context) -> Date? {
        guard !context.isStale, let end = context.state.restEnd, end > .now else { return nil }
        return end
    }

    private func timer(_ end: Date) -> some View {
        Text(timerInterval: min(Date.now, end)...end, countsDown: true)
            .monospacedDigit().multilineTextAlignment(.trailing).minimumScaleFactor(0.65)
    }

    private func progress(_ context: Context) -> Double {
        Double(context.state.completed) / Double(max(context.state.total, 1))
    }

    private func count(_ context: Context) -> some View {
        Text("\(context.state.completed) of \(context.state.total) logged")
            .monospacedDigit().fixedSize()
    }

    private func prescription(_ context: Context) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let target = context.state.target {
                Text(target.exercise).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
                Text([target.label, target.reps, target.load].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).lineLimit(2).minimumScaleFactor(0.8)
            } else {
                Text("Ready to finish").font(.headline)
                Text("Review workout in Cadence").font(.subheadline)
            }
        }
    }
}
