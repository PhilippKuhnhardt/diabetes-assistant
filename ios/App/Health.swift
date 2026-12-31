import DiaryKit
import Foundation
import HealthKit
import Observation
import SwiftUI

/// Enters finished workouts as sport and sends every workout with its energy and heart rate to the server, where the
/// read API offers them for evaluating the sport model. It writes nothing to Apple Health.
@MainActor @Observable
final class Health {
    /// What the last upload did, for the settings screen.
    private(set) var uploaded: String?
    private(set) var busy = false
    private(set) var rules: WorkoutImport
    private(set) var status: String?
    private let store = HKHealthStore()
    private let file = URL.applicationSupportDirectory.appending(path: "sport-import.json")
    /// Where Apple Health's anchored query stopped: only what changed after it is sent again.
    private let anchorFile = URL.applicationSupportDirectory.appending(path: "workout-upload.anchor")
    private var running = false
    private var uploading = false
    /// The first upload reaches back this far.
    private static let backfillDays = 180.0

    var available: Bool { HKHealthStore.isHealthDataAvailable() }

    private static let read: Set<HKObjectType> = [
        .workoutType(), HKQuantityType(.activeEnergyBurned), HKQuantityType(.heartRate), HKQuantityType(.distanceWalkingRunning),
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
                await self.upload(model)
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
                if ProcessInfo.processInfo.environment["STRIP"] != nil { return }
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

    /// Sends the workouts Apple Health added or deleted since the last upload, the first time those of the last 180 days.
    /// The anchor only moves once the server has everything, so a failed attempt is repeated in full.
    func upload(_ model: AppModel, all: Bool = false) async {
        guard available, model.signedIn, !uploading else { return }
        uploading = true
        busy = true
        defer {
            uploading = false
            busy = false
        }
        do {
            if UIApplication.shared.applicationState == .active {
                if ProcessInfo.processInfo.environment["STRIP"] != nil { return }
                try await store.requestAuthorization(toShare: [], read: Self.read)
            }
            let anchor = all ? nil : (try? Data(contentsOf: anchorFile)).flatMap {
                try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: $0)
            }
            let start = Calendar.current.startOfDay(for: .now.addingTimeInterval(-Self.backfillDays * 86400))
            let query = HKAnchoredObjectQueryDescriptor(
                predicates: [.workout(HKQuery.predicateForSamples(withStart: start, end: nil))], anchor: anchor)
            let changes = try await query.result(for: store)
            var workouts: [HealthWorkout] = []
            for workout in changes.addedSamples { workouts.append(try await described(workout)) }
            let deleted = changes.deletedObjects.map(\.uuid)
            for body in WorkoutUpload.bodies(workouts, deleted: deleted) {
                let _: JSONValue = try await model.call { try await $0.post("/api/health/workouts", body) }
            }
            try FileManager.default.createDirectory(at: anchorFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try NSKeyedArchiver.archivedData(withRootObject: changes.newAnchor, requiringSecureCoding: true).write(
                to: anchorFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            if !workouts.isEmpty || !deleted.isEmpty || uploaded == nil {
                uploaded = workouts.isEmpty && deleted.isEmpty
                    ? "Alle Trainings sind auf dem Server."
                    : "\(workouts.count) Trainings gesendet\(deleted.isEmpty ? "" : ", \(deleted.count) gelöscht"), "
                        + Day.clock(.now) + "."
            }
        } catch is CancellationError {
        } catch { uploaded = "Noch nicht gesendet, der nächste Versuch folgt beim Öffnen: \(model.message(error))" }
    }

    /// A workout with its heart rate per minute (read separately: the workout itself only holds the averages).
    private func described(_ workout: HKWorkout) async throws -> HealthWorkout {
        let samples = try await HKSampleQueryDescriptor(
            predicates: [.quantitySample(
                type: HKQuantityType(.heartRate),
                predicate: HKQuery.predicateForSamples(withStart: workout.startDate, end: workout.endDate))],
            sortDescriptors: [SortDescriptor(\.startDate)]
        ).result(for: store)
        let perMinute = HKUnit.count().unitDivided(by: .minute())
        let readings = samples.map { (at: $0.startDate, bpm: $0.quantity.doubleValue(for: perMinute)) }
        return Self.workout(workout, maxHeartRate: workout.statistics(for: HKQuantityType(.heartRate))?
            .maximumQuantity()?.doubleValue(for: perMinute), heartRate: HealthWorkout.perMinute(readings, from: workout.startDate))
    }

    private func workouts(since: Date) async throws -> [HealthWorkout] {
        let query = HKSampleQueryDescriptor(
            predicates: [.workout(HKQuery.predicateForSamples(withStart: since, end: nil))],
            sortDescriptors: [SortDescriptor(\.startDate)])
        return try await query.result(for: store).map { Self.workout($0) }
    }

    private static func workout(_ workout: HKWorkout, maxHeartRate: Double? = nil, heartRate: [[Double]] = []) -> HealthWorkout {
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
            distanceMeters: value(.distanceWalkingRunning, .meter()), maxHeartRate: maxHeartRate, heartRate: heartRate)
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
                Text(health.status ?? "Strong → Gym, Laufen → Joggen, Radfahren → leichtes Cardio, Slopes → Ski")
            }
            Section {
                Button { Task { await health.upload(model, all: true) } } label: {
                    if health.busy { ProgressView() } else { Text("Alle Trainings erneut senden") }
                }.disabled(health.busy)
            } header: {
                Text("Trainings an den Server")
            } footer: {
                Text(health.uploaded ?? "Jedes Training geht mit Energie und Puls an den Server, die ersten 180 Tage rückwirkend. "
                    + "Es dient nur der Auswertung, keine Rechnung nutzt es.")
            }
        }
        .navigationTitle("Apple Health")
        .inlineTitle()
    }
}
