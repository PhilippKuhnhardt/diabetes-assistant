import CoreLocation
import DiaryKit

/// One position for the place chip, asked for while a meal is entered for now (like the web page). It only picks
/// the chip: it is sent with the preview and the save and never kept on the device.
@MainActor
final class Locator: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var waiting: [CheckedContinuation<Fix?, Never>] = []
    private var last: Fix?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    /// A fix of the last five minutes, else a new one; nil when refused or not found.
    func current() async -> Fix? {
        if let last, Date.now.timeIntervalSince(last.at) < 300 { return last }
        switch manager.authorizationStatus {
        case .denied, .restricted: return nil
        default: break
        }
        return await withCheckedContinuation { continuation in
            waiting.append(continuation)
            guard waiting.count == 1 else { return }
            if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() } else { manager.requestLocation() }
        }
    }

    /// For the quick picks: never asks for permission and does not hold them up for long.
    func soon() async -> Fix? {
        guard [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) else { return nil }
        let limit = Task {
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { finish(nil) }
        }
        defer { limit.cancel() }
        return await current()
    }

    private func finish(_ fix: Fix?) {
        if let fix { last = fix }
        let done = waiting
        waiting = []
        for continuation in done { continuation.resume(returning: fix) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            guard !waiting.isEmpty else { return }
            switch status {
            case .authorizedWhenInUse, .authorizedAlways: self.manager.requestLocation()
            case .notDetermined: break
            default: finish(nil)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        let fix = Fix(
            lat: location.coordinate.latitude, lon: location.coordinate.longitude,
            accuracy: location.horizontalAccuracy, at: location.timestamp)
        Task { @MainActor in finish(fix) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        Task { @MainActor in finish(nil) }
    }
}
