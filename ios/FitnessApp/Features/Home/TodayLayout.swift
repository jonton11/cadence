import SwiftUI

struct TodayLayout: Equatable {
    enum Card: String, CaseIterable, Codable {
        case health, nutrition, pinnedRoutine, workout

        var title: String {
            switch self {
            case .health: "Health"
            case .nutrition: "Nutrition"
            case .pinnedRoutine: "Pinned routine"
            case .workout: "Workout"
            }
        }

        var icon: String {
            switch self {
            case .health: "heart.fill"
            case .nutrition: "fork.knife"
            case .pinnedRoutine: "pin.fill"
            case .workout: "dumbbell.fill"
            }
        }
    }

    struct Item: Identifiable, Codable, Equatable {
        let id: Card
        var isVisible = true
    }

    var items: [Item]

    init(data: Data = Data()) {
        let saved = (try? JSONDecoder().decode([Item].self, from: data)) ?? []
        var seen = Set<Card>()
        items = saved.filter { seen.insert($0.id).inserted }
        for card in Card.allCases where !seen.contains(card) {
            items.append(Item(id: card))
        }
    }

    func encoded() throws -> Data {
        try JSONEncoder().encode(items)
    }

    func visibleCards(healthEnabled: Bool, nutritionEnabled: Bool, hasPin: Bool, hasActiveWorkout: Bool) -> [Card] {
        items.compactMap { item in
            switch item.id {
            case .health: item.isVisible && healthEnabled ? .health : nil
            case .nutrition: item.isVisible && healthEnabled && nutritionEnabled ? .nutrition : nil
            case .pinnedRoutine: item.isVisible && hasPin ? .pinnedRoutine : nil
            case .workout: item.isVisible || hasActiveWorkout ? .workout : nil
            }
        }
    }
}

struct TodayLayoutEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var data: Data
    @State private var draft: TodayLayout
    @State private var failed = false

    init(data: Binding<Data>) {
        _data = data
        _draft = State(initialValue: TodayLayout(data: data.wrappedValue))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($draft.items) { $item in
                        Toggle(isOn: $item.isVisible) {
                            Label(item.id.title, systemImage: item.id.icon)
                        }
                        .frame(minHeight: 40)
                    }
                    .onMove { draft.items.move(fromOffsets: $0, toOffset: $1) }
                } header: {
                    Text("Show on Today")
                } footer: {
                    Text("Drag to reorder. Hidden sections stay available elsewhere. Workouts in progress always appear here.")
                }
                Section {
                    Button("Reset to Default") { draft = TodayLayout() }
                        .disabled(draft == TodayLayout())
                }
                if failed {
                    Text("Couldn’t save layout. Try again.").foregroundStyle(FitnessPalette.danger)
                }
            }
            .environment(\.editMode, .constant(.active))
            .fitnessChrome()
            .navigationTitle("Edit Today")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            data = try draft.encoded()
                            dismiss()
                        } catch {
                            failed = true
                        }
                    }
                }
            }
        }
    }
}
