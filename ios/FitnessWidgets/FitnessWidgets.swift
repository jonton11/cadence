import SwiftUI
import WidgetKit

@main
struct FitnessWidgets: WidgetBundle {
    var body: some Widget {
        WorkoutLiveActivity()
        WorkoutHomeWidget()
        PinnedRoutineWidget()
    }
}

struct WorkoutHomeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: HomeWidgetKind.workout, provider: HomeWidgetProvider()) { entry in
            HomeWidgetFace(entry: entry, kind: .workout)
        }
        .configurationDisplayName("Workout")
        .description("See your next workout or tap your next set to enter reps.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct PinnedRoutineWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: HomeWidgetKind.routine, provider: HomeWidgetProvider()) { entry in
            HomeWidgetFace(entry: entry, kind: .routine)
        }
        .configurationDisplayName("Dailies")
        .description("Follow your daily routine.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct HomeWidgetEntry: TimelineEntry {
    var date: Date
    var snapshot: HomeWidgetSnapshot?
    var placeholder: Bool

    static func current(date: Date, store: HomeWidgetStore = .live) -> Self {
        Self(date: date, snapshot: store.read(at: date), placeholder: false)
    }

    static func placeholder(date: Date) -> Self {
        Self(date: date, snapshot: nil, placeholder: true)
    }
}

struct HomeWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> HomeWidgetEntry {
        .placeholder(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (HomeWidgetEntry) -> Void) {
        completion(.current(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HomeWidgetEntry>) -> Void) {
        let now = Date()
        let current = HomeWidgetEntry.current(date: now)
        let reload = HomeWidgetTimeline.reloadDate(after: now, snapshot: current.snapshot, calendar: .current)
        let boundary = HomeWidgetEntry.current(date: reload)
        completion(Timeline(entries: [current, boundary], policy: .after(reload)))
    }
}

enum HomeWidgetFaceKind {
    case workout
    case routine
}

struct HomeWidgetFace: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.colorScheme) private var colorScheme
    var entry: HomeWidgetEntry
    var kind: HomeWidgetFaceKind

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .widgetURL(link)
            .containerBackground(.background, for: .widget)
    }

    private var content: some View {
        if entry.placeholder {
            return AnyView(layout(
                kicker: kind == .workout ? "Up next" : "Dailies",
                title: kind == .workout ? "Workout" : "Routine",
                detail: "",
                marks: Marks(completed: 0, current: 0, total: 0, showsSteps: false)
            ))
        }
        guard let snapshot = entry.snapshot else {
            return AnyView(layout(
                kicker: kind == .workout ? "Workout" : "Routine",
                title: "Open Cadence",
                detail: family == .systemSmall ? "" : "Your plan will show here.",
                marks: Marks(completed: 0, current: nil, total: 0, showsSteps: false)
            ))
        }
        switch kind {
        case .workout:
            let workout = snapshot.workout
            let marks = workout.kind == .resume && workout.total > 0
                ? Marks(completed: workout.completed, current: nil, total: workout.total, showsSteps: false)
                : Marks(
                    completed: workout.completed,
                    current: workout.stepIndex,
                    total: workout.showsStepMarks ? workout.stepCount : 0,
                    showsSteps: workout.showsStepMarks
                )
            if let target = workout.nextSet {
                return AnyView(nextSet(target, workout: workout, marks: marks))
            }
            if workout.kind == .resume {
                return AnyView(layout(
                    kicker: "Ready to finish",
                    title: workout.title,
                    detail: "Review workout",
                    marks: Marks(completed: 0, current: nil, total: 0, showsSteps: false)
                ))
            }
            return AnyView(layout(
                kicker: workout.kicker,
                title: workout.title,
                detail: workout.detail,
                marks: marks
            ))
        case .routine:
            let routine = snapshot.routine
            let started = routine.sessionID != nil
            if routine.completedToday == true && entry.date < snapshot.reloadAt {
                return AnyView(HStack(spacing: 6) {
                    layout(kicker: routine.kicker, title: routine.title, detail: routine.resultSummary ?? routine.detail,
                           marks: Marks(completed: 0, current: nil, total: 0, showsSteps: false))
                    Spacer(minLength: 0)
                    Image(systemName: "checkmark.circle.fill").font(.title2)
                        .foregroundStyle(accent).widgetAccentable().accessibilityLabel("Completed")
                })
            }
            if routine.readyToFinish == true {
                return AnyView(layout(kicker: "Ready to finish", title: routine.title, detail: "Review routine",
                                      marks: Marks(completed: 0, current: nil, total: 0, showsSteps: false)))
            }
            return AnyView(layout(
                kicker: routine.kicker,
                title: routine.title,
                detail: routine.detail,
                marks: Marks(
                    completed: routine.completed,
                    current: started ? min(routine.completed, max(routine.total - 1, 0)) : nil,
                    total: started ? routine.total : 0,
                    showsSteps: started && routine.total > 0 && routine.total <= 8
                )
            ))
        }
    }

    private func nextSet(_ target: HomeWidgetSnapshot.NextSet, workout: HomeWidgetSnapshot.Workout, marks: Marks) -> some View {
        let small = family == .systemSmall
        let prescription = [target.reps, target.load].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(small ? target.label : workout.title)
                    .lineLimit(1)
                Spacer(minLength: 3)
                if !small { Text("Log reps") }
                Image(systemName: "arrow.up.right.circle.fill")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(accent)
            .widgetAccentable()
            Spacer(minLength: 0)
            Text(target.exercise)
                .font(small ? .headline : .title3.bold())
                .lineLimit(2)
                .minimumScaleFactor(0.75)
            Text(small ? prescription : "\(target.label)  ·  \(prescription)")
                .font(small ? .caption : .subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            markRow(marks)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(workout.title), \(target.exercise), \(target.label), \(prescription), \(workout.detail)")
        .accessibilityHint("Open Cadence to log reps")
    }

    private var link: URL {
        guard let snapshot = entry.snapshot, !entry.placeholder else { return HomeWidgetLink.home.url }
        switch kind {
        case .workout:
            return HomeWidgetLink.workout(snapshot.workout).url
        case .routine:
            return HomeWidgetLink.routine(snapshot.routine).url
        }
    }

    private func layout(kicker: String, title: String, detail: String, marks: Marks) -> some View {
        let label = [kicker, title, detail].filter { !$0.isEmpty }.joined(separator: ", ")
        return ViewThatFits(in: .vertical) {
            stacked(kicker: kicker, title: title, detail: detail, marks: marks, showsDetail: true, showsMarks: true)
            stacked(kicker: kicker, title: title, detail: detail, marks: marks, showsDetail: family != .systemSmall, showsMarks: true)
            stacked(kicker: kicker, title: title, detail: detail, marks: marks, showsDetail: false, showsMarks: false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    private func stacked(
        kicker: String,
        title: String,
        detail: String,
        marks: Marks,
        showsDetail: Bool,
        showsMarks: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(kicker)
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent)
                .widgetAccentable()
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            if showsDetail, !detail.isEmpty, family != .systemSmall {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            if showsMarks, marks.total > 0 {
                markRow(marks)
            }
        }
    }

    private func markRow(_ marks: Marks) -> some View {
        Group {
            if marks.showsSteps && marks.total <= (family == .systemSmall ? 10 : 17) {
                HStack(spacing: 4) {
                    ForEach(0..<marks.total, id: \.self) { index in
                        Capsule()
                            .fill(index == marks.current ? accent : Color.primary.opacity(index < marks.completed ? 0.45 : 0.18))
                            .frame(width: index == marks.current ? (family == .systemSmall ? 14 : 18) : (family == .systemSmall ? 7 : 10),
                                   height: index == marks.current ? 7 : 5)
                            .widgetAccentable(index == marks.current)
                    }
                }
            } else {
                Capsule()
                    .fill(Color.primary.opacity(0.15))
                    .frame(height: 5)
                    .overlay(alignment: .leading) {
                        GeometryReader { geometry in
                            Capsule()
                                .fill(accent)
                                .frame(width: geometry.size.width * progress(marks))
                                .widgetAccentable()
                        }
                    }
            }
        }
        .accessibilityHidden(true)
    }

    private func progress(_ marks: Marks) -> CGFloat {
        guard marks.total > 0 else { return 0 }
        return min(1, max(0, CGFloat((marks.current.map { $0 + 1 }) ?? marks.completed) / CGFloat(marks.total)))
    }

    private var accent: Color {
        guard renderingMode == .fullColor else { return .primary }
        if colorScheme == .dark {
            return Color(red: 0.769, green: 0.835, blue: 0.565)
        }
        return Color(red: 0.345, green: 0.388, blue: 0.224)
    }
}

private struct Marks {
    var completed: Int
    var current: Int?
    var total: Int
    var showsSteps: Bool
}
