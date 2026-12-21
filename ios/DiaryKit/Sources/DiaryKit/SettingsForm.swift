import Foundation

/// One setting the app lets the user change. The ranges and checks live on the server (SettingsInput); the
/// form only sends what was changed, which the server lays over the stored settings.
public struct SettingField: Sendable, Identifiable {
    public struct Option: Sendable, Hashable {
        public let key: String
        public let label: String
        public init(_ key: String, _ label: String) { (self.key, self.label) = (key, label) }
    }
    public enum Kind: Sendable {
        /// Stored in mg/dL, shown in the display unit.
        case glucose
        /// A number; `whole` ones are sent as integers.
        case number(whole: Bool)
        case choice([Option])
        /// A choice of integers, such as the lookback days.
        case days([Int])
        case toggle
        /// Minutes after midnight, shown as a clock time.
        case clock
    }

    public let key: String
    public let label: String
    public let unit: String?
    public let kind: Kind
    public var id: String { key }

    public init(_ key: String, _ label: String, _ kind: Kind, unit: String? = nil) {
        (self.key, self.label, self.kind, self.unit) = (key, label, kind, unit)
    }
}

/// A sport kind in the settings: built-in ones by their name, own ones with an editable one.
public struct SportSetting: Sendable, Identifiable, Equatable {
    public let key: String
    public var name: String
    public let own: Bool
    public var shown: Bool
    /// The drop as typed in the display unit: 40 lowers, −40 raises.
    public var drop: String
    public var minutes: String
    public var id: String { key }
}

public struct SettingsForm: Sendable {
    public static let builtInSports = [("jogging", "Joggen"), ("gym", "Gym"), ("light_cardio", "Leichtes Cardio"), ("racing", "Rennsport")]

    public private(set) var stored: [String: JSONValue]
    public var text: [String: String] = [:]
    public var flags: [String: Bool] = [:]
    public var clocks: [String: Date] = [:]
    public var sports: [SportSetting] = []
    private var opened: (text: [String: String], flags: [String: Bool], clocks: [String: Date], sports: [SportSetting])
    private let units: Units
    private let fields: [SettingField]

    public init(settings: [String: JSONValue], fields: [SettingField], units: Units) {
        (stored, self.fields, self.units) = (settings, fields, units)
        for field in fields {
            let value = settings[field.key]
            switch field.kind {
            case .glucose: text[field.key] = value?.double.map { units.glucose($0) } ?? ""
            case .number: text[field.key] = value?.double.map { units.number($0, digits: 2) } ?? ""
            case .choice, .days: text[field.key] = value.map(Self.plain) ?? ""
            case .toggle: flags[field.key] = value == .bool(true)
            case .clock: clocks[field.key] = Self.clock(Int(value?.double ?? 0))
            }
        }
        let effects = settings["sport_effects_mgdl"]
        let durations = settings["sport_durations_minutes"]
        let custom = settings["sport_custom"]
        var hidden = Set<String>()
        if case .array(let keys)? = settings["sport_hidden"] { hidden = Set(keys.compactMap(\.text)) }
        let own: [(String, String)] = if case .object(let names)? = custom { names.keys.sorted().map { ($0, names[$0]?.text ?? "") } } else { [] }
        sports = (Self.builtInSports.map { ($0.0, $0.1, false) } + own.map { ($0.0, $0.1, true) }).map { key, name, own in
            SportSetting(
                key: key, name: name, own: own, shown: !hidden.contains(key),
                drop: units.glucose(effects?[key]?.double ?? 40), minutes: units.number(durations?[key]?.double ?? 300, digits: 0))
        }
        opened = (text, flags, clocks, sports)
    }

    private static func plain(_ value: JSONValue) -> String {
        switch value {
        case .int(let number): String(number)
        case .number(let number): number.rounded() == number ? String(Int(number)) : String(number)
        case .string(let string): string
        case .bool(let flag): String(flag)
        default: ""
        }
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }
    /// A clock time on a fixed day, so the picker shows it in any zone.
    static func clock(_ minute: Int) -> Date { Date(timeIntervalSince1970: Double(minute) * 60) }
    static func minute(_ date: Date) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    public var changed: Bool {
        text != opened.text || flags != opened.flags || sports != opened.sports
            || clocks.mapValues(Self.minute) != opened.clocks.mapValues(Self.minute)
    }

    /// A new own kind; its key never changes, its name can.
    public mutating func addSport() {
        var number = 1
        while sports.contains(where: { $0.key == "own_\(number)" }) { number += 1 }
        sports.append(SportSetting(key: "own_\(number)", name: "", own: true, shown: true, drop: units.glucose(40), minutes: "300"))
    }
    /// Only a kind not saved yet; a saved one is hidden instead, so its sessions keep their name and effect.
    public mutating func dropSport(_ key: String) {
        guard !opened.sports.contains(where: { $0.key == key }) else { return }
        sports.removeAll { $0.key == key }
    }
    public func isNew(_ key: String) -> Bool { !opened.sports.contains { $0.key == key } }

    static func number(_ text: String) -> Double? {
        Double(text.replacing(",", with: ".").replacing("−", with: "-").trimmingCharacters(in: .whitespaces))
    }

    /// What was changed, for POST /api/settings. Throws the field whose text is no number.
    public func changes() throws(SettingsFormError) -> [String: JSONValue] {
        var body: [String: JSONValue] = [:]
        for field in fields {
            let key = field.key
            switch field.kind {
            case .glucose:
                guard text[key] != opened.text[key] else { continue }
                guard let value = Self.number(text[key] ?? "") else { throw .notANumber(field.label) }
                body[key] = .string(EntryForm.plain((value * (units.mmol ? Units.mgdlPerMmol : 1)).rounded()))
            case .number(let whole):
                guard text[key] != opened.text[key] else { continue }
                guard let value = Self.number(text[key] ?? "") else { throw .notANumber(field.label) }
                body[key] = whole ? .int(Int(value.rounded())) : .string(EntryForm.plain(value))
            case .choice:
                if text[key] != opened.text[key] { body[key] = .optional(text[key]) }
            case .days:
                if text[key] != opened.text[key], let days = Int(text[key] ?? "") { body[key] = .int(days) }
            case .toggle:
                if flags[key] != opened.flags[key] { body[key] = .bool(flags[key] ?? false) }
            case .clock:
                let minute = clocks[key].map(Self.minute)
                if minute != opened.clocks[key].map(Self.minute), let minute { body[key] = .int(minute) }
            }
        }
        if sports != opened.sports {
            var effects: [String: JSONValue] = [:], durations: [String: JSONValue] = [:], custom: [String: JSONValue] = [:]
            for sport in sports {
                guard let drop = Self.number(sport.drop) else { throw .notANumber(sport.name.isEmpty ? "Sport" : sport.name) }
                guard let minutes = Self.number(sport.minutes) else { throw .notANumber(sport.name.isEmpty ? "Sport" : sport.name) }
                let old = opened.sports.first { $0.key == sport.key }
                // An unchanged effect keeps its stored value, so rounding to mmol/L moves nothing.
                effects[sport.key] = old?.drop == sport.drop
                    ? stored["sport_effects_mgdl"]?[sport.key] ?? .string(EntryForm.plain(drop))
                    : .string(EntryForm.plain((drop * (units.mmol ? Units.mgdlPerMmol : 1)).rounded()))
                durations[sport.key] = .int(Int(minutes.rounded()))
                if sport.own { custom[sport.key] = .string(sport.name.trimmingCharacters(in: .whitespaces)) }
            }
            body["sport_effects_mgdl"] = .object(effects)
            body["sport_durations_minutes"] = .object(durations)
            body["sport_custom"] = .object(custom)
            body["sport_hidden"] = .array(sports.filter { !$0.shown }.map { .string($0.key) })
        }
        return body
    }
}

public enum SettingsFormError: Error, Equatable {
    case notANumber(String)
    public var message: String { switch self { case .notANumber(let label): "„\(label)“ ist keine Zahl" } }
}
