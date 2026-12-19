import DiaryKit
import Foundation
import HealthKit
import Observation
import SwiftUI

/// Enters finished workouts as sport and writes steps and workouts to a file for an evaluation. It writes nothing there.
@MainActor @Observable
final class Health {
    private(set) var exported: String?
    private(set) var found: [(name: String, count: Int)] = []
    private(set) var busy = false
    private(set) var rules: WorkoutImport
    private(set) var status: String?
    private let store = HKHealthStore()
    private let file = URL.applicationSupportDirectory.appending(path: "sport-import.json")
    private var running = false

    var available: Bool { HKHealthStore.isHealthDataAvailable() }

    private static let read: Set<HKObjectType> = [
        .workoutType(), HKQuantityType(.stepCount), HKQuantityType(.activeEnergyBurned), HKQuantityType(.heartRate),
        HKQuantityType(.distanceWalkingRunning),
    ]

    init() {
        rules = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(WorkoutImport.self, from: $0) }
            ?? WorkoutImport(since: .now)
    }

    private func save(_ change: (inout WorkoutImport) -> Void) throws {
        var next = rules
        change(&next)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        rules = next
    }

    /// Turned on again, it starts from that moment.
    func turn(on: Bool, _ model: AppModel) async {
        do {
            try save {
                $0.on = on
                if on { $0.since = .now }
            }
            status = nil
        } catch { status = "Die Einstellung konnte nicht gesichert werden." }
        await enter(model)
    }

    /// iOS wakes the app for a new workout. On a locked phone the data is not readable; the next opening catches up.
    func observe(_ model: AppModel) {
        guard available else { return }
        do { try save { _ in } } catch { status = "Die Einstellung konnte nicht gesichert werden." }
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

    /// Enters every finished workout WorkoutImport knows a kind for.
    func enter(_ model: AppModel) async {
        guard rules.on, available, model.signedIn, !running else { return }
        running = true
        defer { running = false }
        do {
            if UIApplication.shared.applicationState == .active {
                try await store.requestAuthorization(toShare: [], read: Self.read)
            }
            let workouts = try await workouts(since: rules.since.addingTimeInterval(-86400))
            if model.settings == nil { await model.refresh() }
            guard let custom = model.settings?.settings.sportCustom else { return }
            var entered = false
            for workout in rules.due(workouts, custom: custom) {
                guard let kind = WorkoutImport.kind(of: workout, custom: custom) else { continue }
                let day = model.day(of: workout.start)
                let payload: DayPayload = try await model.call { try await $0.get("/api/day", ["date": day]) }
                var new: WorkoutImport.Entered?
                if !WorkoutImport.recorded(workout, kind: kind, in: payload.timeline) {
                    let form = EntryForm(workout: workout, kind: kind)
                    let body = form.saveBody(day: day, now: .now)
                    let saved: EntrySaved = try await model.call { try await $0.post(form.savePath, .object(body)) }
                    new = saved.id.map {
                        .init(id: $0, day: saved.day, text: "\(model.sportName(kind)), \(workout.minutes) min ab \(Day.clock(workout.start))")
                    }
                    entered = true
                }
                try save {
                    $0.done.insert(workout.id)
                    if let new { $0.unseen.append(new) }
                }
            }
            status = nil
            if entered { await model.changed() }
        } catch is CancellationError {
        } catch { status = "Noch nicht eingetragen, der nächste Versuch folgt beim Öffnen: \(model.message(error))" }
    }

    /// What was entered since the user last looked; none while the app is in the background.
    func takeUnseen() -> [WorkoutImport.Entered] {
        guard UIApplication.shared.applicationState == .active, !rules.unseen.isEmpty else { return [] }
        let entered = rules.unseen
        do { try save { $0.unseen = [] } } catch { return [] }
        return entered
    }

    /// Writes the steps and workouts of the last 180 days to a file in the app; nothing is sent.
    func export() async {
        busy = true
        defer { busy = false }
        do {
            // iOS never tells whether reading was allowed: a refusal looks like no data.
            try await store.requestAuthorization(toShare: [], read: Self.read)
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
            let workouts = try await workouts(since: start)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let folder = URL.documentsDirectory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try encoder.encode(HealthExport(createdAt: .now, steps: steps, workouts: workouts)).write(
                to: folder.appending(path: "health-export.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            found = Dictionary(grouping: workouts) { "\(Self.name($0.type)), \($0.source)" }
                .map { ($0.key, $0.value.count) }.sorted { $0.1 > $1.1 }
            let days = Set(steps.map { Calendar.current.startOfDay(for: $0.at) }).count
            exported = days == 0 && workouts.isEmpty
                ? "Nichts gefunden. Prüfe die Freigabe in der Health-App unter Profil, Apps, Tagebuch."
                : "Bereit: Schritte von \(days) Tagen und \(workouts.count) Trainings."
        } catch { exported = "Die Daten konnten nicht gelesen werden: \(error.localizedDescription)" }
    }

    private func workouts(since: Date) async throws -> [HealthWorkout] {
        let query = HKSampleQueryDescriptor(
            predicates: [.workout(HKQuery.predicateForSamples(withStart: since, end: nil))],
            sortDescriptors: [SortDescriptor(\.startDate)])
        return try await query.result(for: store).map { workout in
            func value(_ type: HKQuantityTypeIdentifier, _ unit: HKUnit, average: Bool = false) -> Double? {
                let statistics = workout.statistics(for: HKQuantityType(type))
                return (average ? statistics?.averageQuantity() : statistics?.sumQuantity())?.doubleValue(for: unit)
            }
            return HealthWorkout(
                id: workout.uuid, type: Int(workout.workoutActivityType.rawValue), start: workout.startDate, end: workout.endDate,
                source: workout.sourceRevision.source.name, app: workout.sourceRevision.source.bundleIdentifier,
                device: workout.device?.model, activeSeconds: workout.duration,
                energyKcal: value(.activeEnergyBurned, .kilocalorie()),
                averageHeartRate: value(.heartRate, .count().unitDivided(by: .minute()), average: true),
                distanceMeters: value(.distanceWalkingRunning, .meter()))
        }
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
                    get: { health.rules.on }, set: { on in Task { await health.turn(on: on, model) } }))
            } footer: {
                Text(health.status ?? "Strong wird als Gym eingetragen, Laufen als Joggen, Radfahren als leichtes Cardio und Slopes als Ski. Sport, den du schon eingetragen hast, kommt nicht doppelt dazu.")
            }
            Section {
                Button { Task { await health.export() } } label: {
                    if health.busy { ProgressView() } else { Text("Daten bereitstellen") }
                }.disabled(health.busy)
            } footer: {
                Text(health.exported ?? "Legt Schritte und Trainings der letzten 180 Tage als Datei in der App ab. Nichts wird verschickt.")
            }
            if !health.found.isEmpty {
                Section("Gefundene Trainings") {
                    ForEach(health.found, id: \.name) { LabeledContent($0.name, value: "\($0.count)") }
                }
            }
        }
        .navigationTitle("Apple Health")
        .inlineTitle()
    }
}
