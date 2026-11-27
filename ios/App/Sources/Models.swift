import Foundation

/// The viewer's API shapes, mirrored from viewer/src/types.ts. Decoding is
/// lenient where the server may add fields later: unknown keys are ignored.

enum HandbackStatus: String, Decodable {
    case decide, test, access, failed, fyi, done

    var label: String {
        switch self {
        case .decide: "Decide"
        case .test: "Test"
        case .access: "Needs access"
        case .failed: "Failed"
        case .fyi: "FYI"
        case .done: "Done"
        }
    }

    /// Waiting on the user, while the handback is still open.
    var needsYou: Bool { self == .decide || self == .test || self == .access }
}

struct HandbackOption: Decodable, Identifiable, Hashable {
    let id: String
    let label: String
    let detail: String?
    let pros: [String]?
    let cons: [String]?
    /// Thumbnail: index into the handback's media.
    let media: Int?
    let recommended: Bool?
}

struct HandbackAsk: Decodable, Identifiable, Hashable {
    enum Kind: String, Decodable { case choice, steps, access, text }
    let id: String
    let kind: Kind
    let question: String
    let options: [HandbackOption]
    let steps: [String]
    let need: String?
    /// A steps ask of actions to do rather than steps to try.
    let todo: Bool

    enum CodingKeys: String, CodingKey { case id, kind, question, options, steps, need, checklist }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(Kind.self, forKey: .kind)
        question = try c.decode(String.self, forKey: .question)
        options = try c.decodeIfPresent([HandbackOption].self, forKey: .options) ?? []
        steps = try c.decodeIfPresent([String].self, forKey: .steps) ?? []
        need = try c.decodeIfPresent(String.self, forKey: .need)
        todo = try c.decodeIfPresent(String.self, forKey: .checklist) == "todo"
    }

    /// How the checklist's marks read: Works/Broken for a test, Done/Stuck for a to-do.
    var stepWords: StepWords { todo ? .todo : .test }
}

struct HandbackReply: Decodable, Identifiable, Hashable {
    let id: String
    let askId: String
    let optionId: String?
    let text: String?
    /// A checklist answered step by step.
    let steps: [StepResult]?
    /// What the user drew, served from /api/sketches/:name.
    let sketch: String?
    let createdAt: Date
    let deliveredAt: Date?
    let readAt: Date?

    var deliveryLabel: String {
        if readAt != nil { return "The agent read it" }
        if deliveredAt != nil { return "Sent to the agent" }
        return "Waiting to reach the agent"
    }
}

enum StepResult: String, Codable, Hashable { case works, broken }

struct StepWords {
    let works: String
    let broken: String
    let note: String
    let allWorks: String
    let someBroken: (String) -> String

    static let test = StepWords(works: "Works", broken: "Broken", note: "What broke? (optional)", allWorks: "Everything works", someBroken: { "Step \($0) broken" })
    static let todo = StepWords(works: "Done", broken: "Stuck", note: "Where did you get stuck? (optional)", allWorks: "All done", someBroken: { "Stuck on step \($0)" })
}

struct HandbackLink: Decodable, Hashable {
    let label: String
    let url: URL
}

/// A screenshot or recording the agent attached: usually the result itself.
struct HandbackMedia: Decodable, Hashable {
    enum Kind: String, Decodable { case image, video }
    let name: String
    let type: Kind
    let bytes: Int
    /// `artifacts purge` deleted the file to free space; the handback keeps its place.
    let purgedAt: Date?
}

struct Handback: Decodable, Identifiable, Hashable {
    enum State: String, Decodable { case open, answered, superseded, dismissed }

    let id: String
    let projectId: String
    let projectName: String
    let createdAt: Date
    let status: HandbackStatus
    let title: String
    let summary: String
    let did: [String]
    let asks: [HandbackAsk]
    let links: [HandbackLink]
    let agent: String?
    let hasHtml: Bool?
    let visualEntry: FeedEntry?
    let media: [HandbackMedia]?
    /// Components to draw. A type this build doesn't know is skipped, not fatal.
    let blocks: [HandbackBlock]?
    let replies: [HandbackReply]
    let state: State
    let dismissedAt: Date?
    /// Set when the server put it aside: "agent_closed" or "agent_resumed" (answered in the terminal).
    let handledElsewhere: String?

    var needsYou: Bool { state == .open && status.needsYou }

    /// The last time anything happened to it: posted, answered, or set aside.
    var updatedAt: Date {
        ([createdAt, dismissedAt].compactMap { $0 } + replies.map(\.createdAt)).max() ?? createdAt
    }

    /// How a dismissed handback is labelled, and the line under its title.
    var setAside: (chip: String, note: String) {
        switch handledElsewhere {
        case "agent_resumed":
            ("Answered in terminal", "The agent went back to work after posting this, so it was answered in the terminal. You can still answer it here.")
        case "agent_closed":
            ("Agent closed", "The agent that posted this has closed, so an answer here won't reach it.")
        default:
            ("Dismissed", "You dismissed this. The agent wasn't told; you can still answer it.")
        }
    }

    func reply(for ask: HandbackAsk) -> HandbackReply? {
        replies.last { $0.askId == ask.id }
    }

    var unansweredAsks: [HandbackAsk] {
        asks.filter { ask in !replies.contains { $0.askId == ask.id } }
    }

    /// "project · agent", with the agent's name spelled one way.
    var origin: String {
        [projectName, AgentName.display(agent)].compactMap { $0 }.joined(separator: " · ")
    }
}

enum AgentName {
    /// Agents report themselves as "claude-code", "Claude Code", "codex"…:
    /// show one name each, and keep any label after it.
    static func display(_ agent: String?) -> String? {
        guard let agent = agent?.trimmingCharacters(in: .whitespaces), !agent.isEmpty else { return nil }
        let lower = agent.lowercased()
        for (prefix, name) in [("claude-code", "Claude Code"), ("claude code", "Claude Code"), ("claude_code", "Claude Code"), ("codex", "Codex"), ("claude", "Claude Code")]
        where lower.hasPrefix(prefix) {
            let rest = agent.dropFirst(prefix.count)
            if let next = rest.first, next.isLetter || next.isNumber { continue }
            return name + rest
        }
        return agent
    }
}

struct FeedEntry: Decodable, Identifiable, Hashable {
    let id: String
    let projectId: String
    let projectName: String
    let slug: String
    let rev: Int
    let title: String
    let tags: [String]
    let type: String
    let entry: String
    let submittedAt: Date
    /// `artifacts purge` deleted the stored files to free space; the entry stays so the history reads true.
    let purgedAt: Date?
}

struct FeedPage: Decodable {
    let entries: [FeedEntry]
    let pinned: [FeedEntry]?
    /// Faceted counts: each counts what matches every other filter, so picking
    /// a project narrows the tags while the other projects stay listed.
    let projects: [ProjectFacet]
    let tags: [TagFacet]
}

struct ProjectFacet: Decodable, Hashable {
    let projectId: String
    let projectName: String
    let count: Int
}

struct TagFacet: Decodable, Hashable {
    let tag: String
    let count: Int
}

struct HandbackList: Decodable {
    let handbacks: [Handback]
}

extension JSONDecoder {
    /// The server writes ISO 8601 with milliseconds.
    static let api: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = ISO8601.withFraction.date(from: text) ?? ISO8601.plain.date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: try decoder.singleValueContainer(), debugDescription: "Not an ISO 8601 date: \(text)")
        }
        return decoder
    }()
}

private enum ISO8601 {
    static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    static let plain = ISO8601DateFormatter()
}
