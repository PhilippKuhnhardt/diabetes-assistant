import Foundation

/// A sport session's effect as typed: its kind's setting, an own value or none, and how long it acts
/// (mirrors web/ui/sport.tsx). The server spreads it over the meals it reaches.
public struct SportEffect: Equatable, Sendable {
    public enum Mode: String, CaseIterable, Sendable { case standard, own, none }
    public var mode = Mode.standard
    /// The own effect as a drop in the display unit: 40 lowers, −20 raises.
    public var drop = ""
    public var ownMinutes = false
    public var hours = ""

    public init() {}

    /// The fields of a saved session.
    public init(_ item: TimelineItem, units: Units) {
        if item.sportEffectCustom == true, let effect = item.sportEffectMgdl?.value {
            mode = effect == 0 ? .none : .own
            if effect != 0 { drop = units.glucose(effect) }
        }
        if item.sportMinutesCustom == true, let minutes = item.sportMinutes?.value {
            ownMinutes = true
            hours = units.number(minutes / 60, digits: 2)
        }
    }

    private static func signed(_ text: String) -> Double? {
        Double(text.replacing(",", with: ".").replacing("−", with: "-").trimmingCharacters(in: .whitespaces))
    }

    /// False while an own value is no number: the default must not be stored in its place.
    public var valid: Bool {
        (mode != .own || Self.signed(drop) != nil) && (mode == .none || !ownMinutes || (EntryForm.number(hours) ?? 0) > 0)
    }

    /// The signed glucose change in mg/dL (− lowers); nil follows the kind's setting.
    public func change(mmol: Bool) -> Double? {
        switch mode {
        case .standard: nil
        case .none: 0
        case .own: Self.signed(drop).map { -($0 * (mmol ? Units.mgdlPerMmol : 1)).rounded() }
        }
    }

    /// nil follows the kind's setting.
    public var minutes: Double? {
        mode == .none || !ownMinutes ? nil : EntryForm.number(hours).map { ($0 * 60).rounded() }
    }
}
