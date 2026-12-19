import DiaryKit
import Foundation
import HealthKit
import Observation
import SwiftUI

/// Reads workouts and steps from Apple Health; it never writes there.
@MainActor @Observable
final class Health {
    private(set) var rules: WorkoutImport
    /// The workout types of the last 90 days and how often each occurred.
    private(set) var types: [(type: Int, count: Int)] = []
    private(set) var status: String?
    private(set) var exported: String?
    private(set) var busy = false

    private let store = HKHealthStore()
    private let file = URL.applicationSupportDirectory.appending(path: "workout-import.json")
    private var running = false
    private var observing = false

    init() {
        rules = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(WorkoutImport.self, from: $0) } ?? WorkoutImport()
    }

    var available: Bool { HKHealthStore.isHealthDataAvailable() }
    var on: Bool { rules.since != nil }

    private static let read: Set<HKObjectType> = [.workoutType(), HKQuantityType(.stepCount)]

    /// iOS shows its sheet once. It never tells whether reading was allowed: a refusal looks like no data.
    func authorize() async throws { try await store.requestAuthorization(toShare: [], read: Self.read) }

    func turn(on: Bool, _ model: AppModel) async {
        if on {
            do {
                try await authorize()
                try save { $0.since = .now }
                await loadTypes()
                observe(model)
            } catch { status = "Apple Health konnte nicht geöffnet werden: \(error.localizedDescription)" }
        } else {
            do {
                try save { $0.since = nil }
                try await store.disableAllBackgroundDelivery()
            } catch { status = error.localizedDescription }
        }
    }

    func assign(_ type: Int, to kind: String?, _ model: AppModel) async {
        do { try save { $0.kinds[type] = kind } } catch {
            status = "Die Zuordnung konnte nicht gesichert werden."
            return
        }
        await enter(model)
    }

    private func save(_ change: (inout WorkoutImport) -> Void) throws {
        var next = rules
        change(&next)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        rules = next
    }

    func loadTypes() async {
        do {
            let workouts = try await workouts(since: .now.addingTimeInterval(-90 * 86400))
            types = Dictionary(grouping: workouts, by: \.type).map { ($0.key, $0.value.count) }.sorted { $0.1 > $1.1 }
        } catch { status = "Trainings konnten nicht gelesen werden: \(error.localizedDescription)" }
    }

    private func workouts(since: Date) async throws -> [HealthWorkout] {
        let query = HKSampleQueryDescriptor(
            predicates: [.workout(HKQuery.predicateForSamples(withStart: since, end: nil))],
            sortDescriptors: [SortDescriptor(\.startDate)])
        return try await query.result(for: store).map {
            HealthWorkout(id: $0.uuid, type: Int($0.workoutActivityType.rawValue), start: $0.startDate, end: $0.endDate)
        }
    }

    /// iOS wakes the app for a new workout. On a locked phone the data is not readable; the next opening catches up.
    func observe(_ model: AppModel) {
        guard on, available, !observing else { return }
        observing = true
        let query = HKObserverQuery(sampleType: .workoutType(), predicate: nil) { @Sendable _, finished, _ in
            nonisolated(unsafe) let finished = finished
            Task { @MainActor in
                await self.enter(model)
                finished()
            }
        }
        store.execute(query)
        Task {
            do { try await store.enableBackgroundDelivery(for: .workoutType(), frequency: .immediate) } catch {
                status = "Im Hintergrund klappt es nicht, Trainings werden beim Öffnen der App eingetragen."
            }
        }
    }

    /// Enters every finished workout of an assigned type since the switch was turned on.
    func enter(_ model: AppModel) async {
        guard let since = rules.since, available, model.signedIn, !running else { return }
        running = true
        defer { running = false }
        do {
            var entered: [String] = []
            for workout in rules.due(try await workouts(since: since.addingTimeInterval(-86400))) {
                guard let form = rules.form(for: workout) else { continue }
                let day = model.day(of: workout.start)
                let payload: DayPayload = try await model.call { try await $0.get("/api/day", ["date": day]) }
                if !WorkoutImport.recorded(workout, in: payload.timeline) {
                    let body = form.saveBody(day: day, now: .now)
                    let _: EntrySaved = try await model.call { try await $0.post(form.savePath, .object(body)) }
                    entered.append("\(model.sportName(form.sportKind)), \(workout.minutes) min ab \(Day.clock(workout.start))")
                }
                try save { $0.done.insert(workout.id) }
            }
            if !entered.isEmpty {
                status = "Zuletzt eingetragen: " + entered.joined(separator: "; ")
                model.announce("Sport aus Apple Health eingetragen:\n" + entered.joined(separator: "\n"))
                await model.changed()
            }
        } catch is CancellationError {
        } catch { status = "Noch nicht eingetragen, der nächste Versuch folgt beim Öffnen: \(model.message(error))" }
    }

    /// Writes the steps of the last 180 days to a file in the app; nothing is sent.
    func export() async {
        busy = true
        defer { busy = false }
        do {
            try await authorize()
            let start = Calendar.current.startOfDay(for: .now.addingTimeInterval(-180 * 86400))
            let query = HKStatisticsCollectionQueryDescriptor(
                predicate: .quantitySample(
                    type: HKQuantityType(.stepCount), predicate: HKQuery.predicateForSamples(withStart: start, end: nil)),
                options: .cumulativeSum, anchorDate: start, intervalComponents: DateComponents(minute: 15))
            var steps: [HealthExport.Steps] = []
            try await query.result(for: store).enumerateStatistics(from: start, to: .now) { bucket, _ in
                if let sum = bucket.sumQuantity() {
                    steps.append(.init(at: bucket.startDate, count: Int(sum.doubleValue(for: .count()).rounded())))
                }
            }
            let export = HealthExport(createdAt: .now, steps: steps, workouts: try await workouts(since: start))
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let folder = URL.documentsDirectory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try encoder.encode(export).write(
                to: folder.appending(path: "health-export.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            let days = Set(steps.map { Calendar.current.startOfDay(for: $0.at) }).count
            exported = days == 0
                ? "Keine Schritte gefunden. Prüfe die Freigabe in der Health-App unter Profil, Apps, Tagebuch."
                : "Bereit: Schritte von \(days) Tagen und \(export.workouts.count) Trainings."
        } catch { exported = "Schritte konnten nicht gelesen werden: \(error.localizedDescription)" }
    }

    static func name(_ type: Int) -> String {
        switch HKWorkoutActivityType(rawValue: UInt(type)) {
        case .running: "Laufen"
        case .walking: "Gehen"
        case .cycling: "Radfahren"
        case .hiking: "Wandern"
        case .swimming: "Schwimmen"
        case .traditionalStrengthTraining: "Krafttraining"
        case .functionalStrengthTraining: "Funktionelles Krafttraining"
        case .coreTraining: "Core-Training"
        case .highIntensityIntervalTraining: "Intervalltraining"
        case .mixedCardio: "Gemischtes Cardio"
        case .elliptical: "Crosstrainer"
        case .rowing: "Rudern"
        case .stairClimbing: "Treppensteigen"
        case .yoga: "Yoga"
        case .cooldown: "Cool-down"
        case .soccer: "Fußball"
        case .tennis: "Tennis"
        case .badminton: "Badminton"
        case .climbing: "Klettern"
        case .other: "Sonstiges"
        default: "Trainingsart \(type)"
        }
    }
}

struct HealthSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let health = model.health
        List {
            Section {
                Toggle("Trainings automatisch eintragen", isOn: Binding(
                    get: { health.on }, set: { on in Task { await health.turn(on: on, model) } }))
            } footer: {
                Text("Trainings ab dem Einschalten werden mit der zugeordneten Sportart gespeichert. Ihre Wirkung zählt dann wie bei Sport, den du selbst einträgst. Ist zu der Zeit schon Sport eingetragen, kommt nichts dazu.")
            }
            if health.on {
                Section {
                    if health.types.isEmpty {
                        Text("Keine Trainings aus den letzten 90 Tagen gefunden.").foregroundStyle(.secondary)
                    }
                    ForEach(health.types, id: \.type) { row in
                        Picker(selection: Binding(
                            get: { health.rules.kinds[row.type] },
                            set: { kind in Task { await health.assign(row.type, to: kind, model) } })
                        ) {
                            Text("Nicht eintragen").tag(String?.none)
                            ForEach(model.sportKinds, id: \.self) { Text(model.sportName($0)).tag(Optional($0)) }
                        } label: {
                            Text(Health.name(row.type))
                            Text("\(row.count)× in 90 Tagen")
                        }
                    }
                } header: { Text("Sportart zuordnen") } footer: { if let status = health.status { Text(status) } }
            }
            Section {
                Button { Task { await health.export() } } label: {
                    if health.busy { ProgressView() } else { Text("Schritte bereitstellen") }
                }.disabled(health.busy)
            } header: { Text("Auswertung der Schritte") } footer: {
                Text(health.exported ?? "Legt die Schritte und Trainings der letzten 180 Tage als Datei in der App ab. Sie werden nicht verschickt und ändern keine Berechnung.")
            }
        }
        .navigationTitle("Apple Health")
        .inlineTitle()
        .task { if health.on { await health.loadTypes() } }
    }
}
