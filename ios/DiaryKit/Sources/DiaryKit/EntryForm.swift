import Foundation

public enum EntryKind: String, Codable, Sendable, CaseIterable { case meal, exercise, basal }

/// The slider's position: dragged or typed (`follow` false: typed, may lie outside), or the "0" button.
public struct SliderChoice: Equatable, Sendable {
    public var units: Double?
    public var follow = true
    public var zero = false
    /// A split divided by hand: the part for later, kept while the total moves.
    public var later: Double?
}

extension DoseSlider {
    /// The slider's dose: the chosen one, else the server's recommendation.
    public func units(_ choice: SliderChoice?, clamp: Bool = false) -> Double {
        if choice?.zero == true { return 0 }
        let value = choice?.units ?? recommendedUnits.value
        return clamp || choice?.follow != false ? max(minUnits.value, min(maxUnits.value, value)) : value
    }

    /// With a split the part given now; nil without one.
    public func firstPart(_ units: Double, later chosen: Double? = nil) -> Double? {
        if let chosen, firstPercent != nil { return max(0, units - chosen) }
        if let later = laterUnits { return max(0, units - later.value) }
        return firstPercent.map { (units * $0.value / 100 * 2 + 0.5).rounded(.down) / 2 }
    }

    /// The server's corridor moved to the chosen dose, as the web page draws it (web/ui/dose.tsx sliderLanding).
    public func landing(_ units: Double) -> [Double]? {
        guard let expectedMgdl, let isfMgdlPerUnit, corridorMgdl.count == 5 else { return nil }
        let center = expectedMgdl.value + (normalUnits.value - units) * isfMgdlPerUnit.value
        var land = corridorMgdl.map { (center + $0.value).rounded() }
        land[2] = center.rounded()
        return land
    }
}

/// The entry form without its screen: what was typed, the request it makes and how the server's answer
/// settles into it. The doses come from the server; this mirrors web/ui/entry-state.ts.
public struct EntryForm: Sendable {
    public var kind: EntryKind
    /// nil while the entry is "now".
    public var chosenTime: Date?
    public var carbs = ""
    public var insulin = ""
    public var finger = ""
    /// The finger value is typed in mmol/L; the API always gets mg/dL.
    public var fingerInMmol = false
    public var notes = ""
    public var certainty: Certainty = .known
    public var fast = false
    /// "Spätanstieg": the server adds the late surcharge, with a split in the second part.
    public var late = false
    public var fatLevel: FatLevel = .normal
    /// The meal agent's estimate behind the carbs; its fat and protein replace the level above.
    public var estimate: TakenEstimate?
    /// "static" or "fpe" (calculated from the estimate's fat and protein).
    public var surchargeMode = "static"
    public var withBasal = true
    public var basalUnits = ""
    public var sportKind = "jogging"
    public var duration = ""
    public var sportEffect = SportEffect()
    /// A dish taken from the quick picks; an estimate names its own.
    public var dish: QuickPick?
    public var entryAs: String?
    public var split: Bool?
    public var secondPart: Bool?
    public var closeMeal = false
    /// Where the phone is, for the place chip of a meal entered for now; never stored.
    public var position: Fix?
    /// A place id; `noPlace` when none was chosen on purpose.
    public var place: Int?
    public var noPlace = false
    public private(set) var slider: SliderChoice?
    public private(set) var doseChoice: String?
    public private(set) var preview: EntryPreview?
    /// Kept until the entry is saved, so sending it again never stores it twice.
    public internal(set) var eventID = UUID().uuidString.lowercased()
    public private(set) var basalEventID = UUID().uuidString.lowercased()
    private var sliderKey: JSONValue?

    public init(kind: EntryKind = .meal) { self.kind = kind }

    /// A typed number, with comma or point; nil when empty or no number.
    public static func number(_ text: String) -> Double? {
        let value = Double(text.replacing(",", with: ".").trimmingCharacters(in: .whitespaces))
        return value.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }
    /// A number as the API reads it.
    public static func plain(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
    private static func field(_ text: String) -> JSONValue {
        .string(text.replacing(",", with: ".").trimmingCharacters(in: .whitespaces))
    }

    public var carbGrams: Double { kind == .meal ? Self.number(carbs) ?? 0 : 0 }
    public var insulinUnits: Double { kind == .meal ? Self.number(insulin) ?? 0 : 0 }
    public var fingerMgdl: Double? {
        Self.number(finger).map { fingerInMmol ? ($0 * Units.mgdlPerMmol).rounded() : $0 }
    }
    public var dose: Dose? { kind == .meal && preview?.dose.available == true ? preview?.dose : nil }
    /// The usual basal dose the server offers with an entry before breakfast ends.
    public var basalOffer: Double { kind == .meal ? preview?.basalUnits.value ?? 0 : 0 }
    public var selectedPlace: Int? { noPlace ? nil : place ?? preview?.place?.placeId }
    public var canSave: Bool {
        switch kind {
        case .meal:
            let readable = [carbs, insulin, finger].allSatisfy { $0.isEmpty || Self.number($0) != nil }
            return readable && (carbGrams > 0 || insulinUnits > 0 || (Self.number(finger) ?? 0) > 0)
        case .exercise: return (Self.number(duration) ?? 0) >= 1 && sportEffect.valid
        case .basal: return (Self.number(basalUnits) ?? 0) > 0
        }
    }

    /// The preview request; saving sends the same fields, so the server re-checks the same marks.
    public func previewBody(day: String, now: Date) -> [String: JSONValue] {
        let eats = carbGrams > 0
        return [
            "day": .string(day), "at": .string(Instant.text(chosenTime ?? now)), "mode": .string(kind.rawValue),
            "carbs": Self.field(carbs), "as": .optional(entryAs),
            "finger_mgdl": kind == .meal ? .optional(fingerMgdl) : .null,
            "split": .optional(split), "second_part": eats ? .optional(secondPart) : .null,
            "close_meal": .bool(closeMeal), "carbs_certainty": eats ? .string(certainty.rawValue) : .null,
            "fast": .bool(eats && fast), "late": .bool(eats && late), "fpe_level": eats && estimate == nil ? .string(fatLevel.rawValue) : .null,
            "fat_g": eats ? .optional(estimate?.fatG) : .null, "protein_g": eats ? .optional(estimate?.proteinG) : .null,
            "surcharge_mode": eats ? .string(surchargeMode) : .null,
            // places.rs decides whether the position fits the entry time (within 30 min of now and of the fix).
            "position": eats ? position?.json ?? .null : .null,
            "place_id": !eats ? .null : noPlace ? "none" : .optional(selectedPlace),
        ]
    }

    /// The answer to `body`. New input puts the slider back on the recommendation.
    public mutating func receive(_ answer: EntryPreview, for body: [String: JSONValue]) {
        preview = answer
        var key = body
        if chosenTime == nil { key["at"] = .null }
        // The suggested place comes with the answer; only a chosen one is new input.
        if place == nil && !noPlace { key["place_id"] = .null }
        // Where the phone is moves the suggested place, not what was typed.
        key["position"] = .null
        if sliderKey != .object(key) {
            sliderKey = .object(key)
            if slider?.follow != false { slider = nil }
        }
        settle()
    }

    /// Without a current answer no dose may look current: what the help filled in goes with it.
    public mutating func dropPreview() {
        preview = nil
        if doseChoice != nil || slider?.follow != false { insulin = "" }
        doseChoice = nil
        if slider?.follow != false { slider = nil }
    }

    /// The agent only fills the form; the dose help calculates as always.
    public mutating func take(
        _ estimate: Estimate, session: String, portion: Double, certainty: Certainty, fast: Bool, late: Bool = false
    ) {
        carbs = Self.plain(Portion(of: estimate, times: portion).carbs)
        self.certainty = certainty
        self.fast = fast
        self.late = late
        self.estimate = TakenEstimate(estimate, session: session, portion: portion)
    }

    /// A share of a dish cooked ahead fills the form like an estimate from the chat.
    public mutating func take(_ taken: PreparedTaken) {
        let estimate = taken.estimate
        take(estimate, session: taken.session, portion: taken.portion, certainty: estimate.certainty, fast: estimate.fast,
            late: estimate.late ?? false)
        self.estimate?.prepared = taken.prepared
    }

    /// A quick pick fills the dish and its usual carbs; the dose help calculates as always.
    public mutating func take(_ pick: QuickPick) {
        carbs = pick.carbsG.map(Self.plain) ?? ""
        estimate = nil
        dish = pick
    }

    public mutating func slide(to units: Double) {
        slider = SliderChoice(units: units, later: slider?.later)
        doseChoice = nil
        settle()
    }

    /// Moves a split's parts against each other; the total stays.
    public mutating func divide(later: Double) {
        slider = SliderChoice(units: slider?.units, later: later)
        doseChoice = nil
        settle()
    }

    /// "0" beside the slider; a second tap goes back to the recommendation.
    public mutating func toggleZero() {
        slider = slider?.zero == true ? nil : SliderChoice(units: 0, zero: true)
        doseChoice = nil
        settle()
    }

    /// Hands the dose back to the help, after a drag, "0" or own units.
    public mutating func useRecommendation() {
        slider = nil
        doseChoice = nil
        if dose?.slider == nil { insulin = "" }
        settle()
    }

    public mutating func choose(_ option: DoseOption) {
        guard option.savable else { return }
        doseChoice = option.variant
        settle()
    }

    /// Own units stop the help from filling the field; an emptied field hands the dose back to it.
    public mutating func type(insulin text: String) {
        guard text != insulin else { return }
        insulin = text
        doseChoice = nil
        if text.isEmpty { slider = nil } else {
            let whole = dose?.slider?.firstPercent == nil ? Self.number(text) : nil
            slider = SliderChoice(units: whole ?? slider?.units, follow: false)
        }
    }

    /// The field holds a suggestion (slider or option), not typed units.
    public var followsSuggestion: Bool { doseChoice != nil || slider?.follow != false }

    private mutating func settle() {
        guard let dose else { return }
        if let help = dose.slider, slider?.follow != false {
            let units = help.units(slider)
            insulin = Self.plain(help.firstPart(units, later: slider?.later) ?? units)
        }
        guard let choice = doseChoice else { return }
        if let option = dose.options?.first(where: { $0.variant == choice && $0.savable }) {
            insulin = Self.plain(option.units.value)
        } else {
            doseChoice = nil
            insulin = ""
        }
    }

    /// The tapped dose is no longer current: it has to be chosen again.
    public mutating func doseExpired() {
        doseChoice = nil
        if slider?.follow != false { insulin = "" }
    }

    public func saveBody(day: String, now: Date) -> [String: JSONValue] {
        if kind == .basal {
            return [
                "at": .string(Instant.text(chosenTime ?? now)), "units": Self.field(basalUnits),
                "event_id": .string(basalEventID), "notes": .string(notes),
            ]
        }
        var body = previewBody(day: day, now: now)
        let basal = basalOffer > 0 && withBasal
        let option = dose?.options?.first { $0.variant == doseChoice }
        let tapped = option.flatMap { $0.units.value == insulinUnits ? $0 : nil }
        body["insulin"] = kind == .meal ? Self.field(insulin) : ""
        body["with_basal"] = .bool(basal)
        body["sport_kind"] = .string(sportKind)
        // Only an own value is stored on the session; else it follows its kind's setting.
        body["sport_effect_mgdl"] = kind == .exercise ? .optional(sportEffect.change(mmol: fingerInMmol).map(Self.plain)) : .null
        body["sport_minutes"] = kind == .exercise ? .optional(sportEffect.minutes.map { Int($0) }) : .null
        body["duration_minutes"] = kind == .exercise ? Self.field(duration) : 0
        body["notes"] = .string(notes)
        body["event_id"] = .string(eventID)
        body["basal_event_id"] = basal ? .string(basalEventID) : .null
        body["dose_check"] = tapped == nil ? .null : .optional(dose?.check)
        body["dose_variant"] = .optional(doseChoice)
        body["dose_shown"] =
            tapped.map {
                ["units": .string(Self.plain($0.units.value)),
                 "later_units": .optional($0.laterUnits.map { Self.plain($0.value) })]
            } ?? .null
        body["dose_total_units"] =
            if kind == .meal, let help = dose?.slider, help.firstPercent != nil, slider?.follow != false {
                .number(help.units(slider))
            } else { .null }
        if let estimate, carbGrams > 0 {
            body["dish_name"] = .string(estimate.dish)
            body["description"] = .string(estimate.description)
            body["agent_session"] = .string(estimate.session)
            body["portion"] = .number(estimate.portion)
            if let prepared = estimate.prepared {
                body["prepared_id"] = .string(prepared.id)
                body["prepared_share"] = .number(prepared.share)
            }
        } else if let dish, carbGrams > 0 {
            body["dish_id"] = .int(dish.dishId)
        }
        return body
    }
    public var savePath: String { kind == .basal ? "/api/basal" : "/api/entry" }
}

/// A position of the phone as places.rs reads it.
public struct Fix: Equatable, Sendable {
    public let lat: Double
    public let lon: Double
    public let accuracy: Double
    public let at: Date

    public init(lat: Double, lon: Double, accuracy: Double, at: Date) {
        (self.lat, self.lon, self.accuracy, self.at) = (lat, lon, accuracy, at)
    }

    public var json: JSONValue {
        ["lat": .number(lat), "lon": .number(lon), "accuracy_m": .number(accuracy.rounded()), "captured_at": .string(Instant.text(at))]
    }
}
