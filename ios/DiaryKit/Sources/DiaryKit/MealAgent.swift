import Foundation

// The meal agent's chat (app/services/agent.py). It estimates carbs, fat and protein and never names a dose.

public struct AgentInfo: Codable, Sendable {
    public struct Limits: Codable, Sendable {
        public let photos: Int
        public let sessionPhotos: Int
        public let text: Int
    }
    public let available: Bool
    public let transcribeAvailable: Bool
    public let limits: Limits
}

public struct Estimate: Codable, Hashable, Sendable {
    public struct Item: Codable, Hashable, Sendable {
        public let name: String
        public let amount: String
        public let carbsG: Double
    }
    public struct Dish: Codable, Hashable, Sendable {
        public let name: String
        public let new: Bool
        public let hint: String?
    }
    public struct Source: Codable, Hashable, Sendable {
        public let url: String
        public let title: String?
    }
    public let items: [Item]
    public let carbsG: Double
    public let carbsLowG: Double?
    public let carbsHighG: Double?
    public let historyAdjustmentG: Double?
    public let fatG: Double?
    public let proteinG: Double?
    public let certainty: Certainty
    public let fast: Bool
    /// "Spätanstieg": pasta or a rich dish whose rise comes late (older servers leave it out).
    public let late: Bool?
    public let dish: Dish?
    public let description: String
    public let sources: [Source]?
    public let lookups: [String]?
    public let portion: Double?
}

/// The agent's mix scaled to the portion picked: it gets the mix right more often than the amount.
public struct Portion: Equatable, Sendable {
    public let carbs: Double
    public let fat: Double?
    public let protein: Double?
    public let kcal: Double?

    public init(of estimate: Estimate, times portion: Double) {
        carbs = (estimate.carbsG * portion).rounded()
        fat = estimate.fatG.map { ($0 * portion).rounded() }
        protein = estimate.proteinG.map { ($0 * portion).rounded() }
        kcal =
            if let fat, let protein { ((4 * carbs + 9 * fat + 4 * protein) / 10).rounded() * 10 } else { nil }
    }

    /// The slider's ends: 0.5× to 1.5×, wider where the agent's own range is.
    public static func range(of estimate: Estimate) -> ClosedRange<Double> {
        func ratio(_ grams: Double?) -> Double { estimate.carbsG > 0 ? (grams ?? estimate.carbsG) / estimate.carbsG : 1 }
        return min(0.5, (ratio(estimate.carbsLowG) * 20).rounded(.down) / 20)...max(
            1.5, (ratio(estimate.carbsHighG) * 20).rounded(.up) / 20)
    }
    /// Steps of 0.05, caught by 1×.
    public static func snap(_ value: Double) -> Double { abs(value - 1) <= 0.03 ? 1 : (value * 20).rounded() / 20 }
}

/// One row of the chat: the user's words with their photos' numbers, or an answer in short.
public struct ChatRow: Codable, Hashable, Sendable {
    public let role: String
    public let text: String?
    public let photos: [Int]?
    public let carbsG: Double?
    public let carbsLowG: Double?
    public let carbsHighG: Double?
    public let reasoning: String?
    public let question: String?
}

public struct EstimateResult: Codable, Sendable {
    public let sessionId: String
    public let estimate: Estimate
    public let conversation: [ChatRow]
    public let photos: Int
}

/// A turn running on the server: running, done, error, or unknown when the server does not have it.
public struct AgentJob: Codable, Sendable {
    /// What a turn sent with "Nur eintragen" saved.
    public struct Saved: Codable, Sendable { public let carbs: Num? }
    public let status: String
    public let result: EstimateResult?
    public let error: String?
    public let saved: Saved?
}

public struct AgentSession: Codable, Sendable {
    public struct Session: Codable, Sendable {
        public let sessionId: String
        public let photos: Int
        public let estimate: Estimate?
        public let conversation: [ChatRow]
        public let canContinue: Bool
        /// The surcharge calculated from the estimate's fat and protein, beside the static one.
        public let fpe: CalculatedSurcharge?
    }
    public let session: Session?
}

/// A dish cooked ahead and not eaten up (app/services/prepared.py `_dish_view`).
public struct PreparedDish: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let carbsG: Double
    public let portions: Double
    public let weightG: Double?
    public let carbsPerPortionG: Double
    /// convertFromSnakeCase turns "carbs_per_100g" into this spelling.
    public let carbsPer100G: Double?
    public let leftPortions: Double
    public let leftG: Double?

    /// What a share names before the server scales the pot, rounded like prepared.take.
    public func carbs(portions eaten: Double) -> Double { (carbsG * eaten / portions).rounded() }
    public func carbs(grams: Double) -> Double? { weightG.map { (carbsG * grams / $0).rounded() } }
}

public struct PreparedList: Codable, Sendable { public let dishes: [PreparedDish] }

public struct PreparedShare: Codable, Hashable, Sendable {
    public let id: String
    public let share: Double
}

/// POST /api/prepared/take: the share as an estimate of its own session, taken over like the chat's.
public struct PreparedTaken: Codable, Sendable {
    public let session: String
    public let estimate: Estimate
    public let portion: Double
    public let prepared: PreparedShare
}

public struct CalculatedSurcharge: Codable, Sendable {
    public struct Fixed: Codable, Sendable {
        public let plain: Num
        public let fat: Num
    }
    public let mgdl: Num
    public let staticMgdl: Fixed?
}

public struct Transcript: Codable, Sendable { public let text: String }

/// An estimate the entry form took over, fat and protein already scaled to the portion.
public struct TakenEstimate: Codable, Hashable, Sendable {
    public let session: String
    public let dish: String
    public let description: String
    public let fatG: Double?
    public let proteinG: Double?
    public let portion: Double
    public let range: String
    /// A share of a dish cooked ahead, recorded as eaten when the entry is saved.
    public var prepared: PreparedShare?

    public init(_ estimate: Estimate, session: String, portion: Double) {
        let values = Portion(of: estimate, times: portion)
        self.session = session
        dish = estimate.dish?.name ?? ""
        description = estimate.description
        fatG = values.fat
        proteinG = values.protein
        self.portion = portion
        range = "\(Int(estimate.carbsLowG ?? estimate.carbsG))–\(Int(estimate.carbsHighG ?? estimate.carbsG)) g"
    }
}

/// What the chat keeps on the device, so a closed app loses neither words, photos nor an answer on its way.
public struct ChatDraft: Codable, Equatable, Sendable {
    public struct Turn: Codable, Equatable, Sendable {
        public let id: String
        public let text: String
        public let photos: [Data]
        public init(id: String = UUID().uuidString.lowercased(), text: String, photos: [Data]) {
            self.id = id
            self.text = text
            self.photos = photos
        }
    }
    public static let maxAge: TimeInterval = 6 * 3600
    public var session: String?
    public var text = ""
    public var photos: [Data] = []
    public var job: Turn?
    public var portion: Double?
    public var certainty: Certainty?
    public var fast: Bool?
    public var late: Bool?
    public var savedAt = Date.now
    public init() {}
    public var isEmpty: Bool { session == nil && text.isEmpty && photos.isEmpty && job == nil }
}

public struct ChatDraftStore: Sendable {
    private let file: URL
    public init(file: URL) { self.file = file }

    /// Removes the drafts of saved meals ("Nachbessern") nobody came back to; their photos are large.
    public static func purge(in folder: URL, prefix: String, now: Date = .now) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.lastPathComponent.hasPrefix(prefix) {
            let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let changed, now.timeIntervalSince(changed) >= ChatDraft.maxAge { try? FileManager.default.removeItem(at: file) }
        }
    }

    public func load(now: Date = .now) -> ChatDraft? {
        guard let data = try? Data(contentsOf: file), let draft = try? JSONDecoder().decode(ChatDraft.self, from: data)
        else { return nil }
        return now.timeIntervalSince(draft.savedAt) < ChatDraft.maxAge ? draft : nil
    }
    /// An empty draft removes the file.
    public func save(_ draft: ChatDraft) throws {
        if draft.isEmpty {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            return
        }
        var draft = draft
        draft.savedAt = .now
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        try JSONEncoder().encode(draft).write(to: file, options: options)
    }
}
