import DiaryKit
import Foundation
import HealthKit
import Observation
import SwiftUI

/// Reads workouts and steps from Apple Health for an evaluation. It writes nothing there and enters nothing in the diary.
@MainActor @Observable
final class Health {
    private(set) var exported: String?
    private(set) var found: [(name: String, count: Int)] = []
    private(set) var busy = false
    private let store = HKHealthStore()

    var available: Bool { HKHealthStore.isHealthDataAvailable() }

    /// The first version could enter workouts by itself; its switch must not stay on unseen.
    func dropImport() async {
        let file = URL.applicationSupportDirectory.appending(path: "workout-import.json")
        guard available, FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            try await store.disableAllBackgroundDelivery()
            try FileManager.default.removeItem(at: file)
        } catch { exported = error.localizedDescription }
    }

    /// Writes the steps and workouts of the last 180 days to a file in the app; nothing is sent.
    func export() async {
        busy = true
        defer { busy = false }
        do {
            // iOS never tells whether reading was allowed: a refusal looks like no data.
            try await store.requestAuthorization(toShare: [], read: [
                .workoutType(), HKQuantityType(.stepCount), HKQuantityType(.activeEnergyBurned),
                HKQuantityType(.heartRate), HKQuantityType(.distanceWalkingRunning),
            ])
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
                source: workout.sourceRevision.source.name, device: workout.device?.model, activeSeconds: workout.duration,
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
                Button { Task { await health.export() } } label: {
                    if health.busy { ProgressView() } else { Text("Daten bereitstellen") }
                }.disabled(health.busy)
            } footer: {
                Text(health.exported ?? "Legt Schritte und Trainings der letzten 180 Tage als Datei in der App ab. Nichts wird verschickt oder ins Tagebuch eingetragen.")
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
