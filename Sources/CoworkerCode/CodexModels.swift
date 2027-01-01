import Foundation
import os

/// The GPT models each ChatGPT account offers, in its own words (`model/list`): what they are called, how hard each can
/// think, which one the plan starts on. The picker had a list written by hand; when OpenAI moved on, none of the models
/// in it was on the plans any more and Codex had no model to pick.
enum CodexModels {
    struct Model: Codable, Equatable { var id: String; var name: String; var efforts: [String]; var isDefault: Bool }

    private static let key = "codexModelsSeen"
    /// By account; kept across launches, so the picker is right before the first Codex chat starts. Also read by the
    /// app's MCP server, a process of its own, when a chat asks for a sub-session on "sol".
    private static let store = OSAllocatedUnfairLock<[String: [Model]]>(initialState:
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([String: [Model]].self, from: $0) } ?? [:])
    static var seen: [String: [Model]] { store.withLock { $0 } }

    @MainActor static func note(_ data: [JSON], account: String) {
        let list = parse(data)
        guard !list.isEmpty else { return }
        let offeredIds = Set(list.map(\.id))
        let kept = CodexEngine.unsupported.subtracting(offeredIds)
        if kept != CodexEngine.unsupported { CodexEngine.unsupported = kept }
        guard seen[account] != list else { return }
        let all = store.withLock { $0[account] = list; return $0 }
        if let d = try? JSONEncoder().encode(all) { UserDefaults.standard.set(d, forKey: key) }
        AppModel.shared.usage.codexModels[account] = list.map(\.id)
    }

    /// A check's made-up account.
    static func forget(_ account: String) {
        let all = store.withLock { $0[account] = nil; return $0 }
        if let d = try? JSONEncoder().encode(all) { UserDefaults.standard.set(d, forKey: key) }
    }

    /// The newest model of a family ("sol", "terra") the accounts offer.
    static func family(_ word: String) -> String? { active(offered).first { $0.name.lowercased().split(separator: " ").contains(Substring(word)) }?.id }

    static func parse(_ data: [JSON]) -> [Model] {
        data.filter { $0.b("hidden") != true }.compactMap { m in
            guard let id = m.s("model") ?? m.s("id") else { return nil }
            let efforts = ((m.a("supportedReasoningEfforts") as? [JSON]) ?? []).compactMap { $0.s("reasoningEffort") }
            return Model(id: id, name: spoken(m.s("displayName") ?? id), efforts: efforts, isDefault: m.b("isDefault") == true)
        }
    }

    /// "GPT-6-Astra" and "gpt-6-astra" as the app writes them: "GPT-6 Astra".
    static func spoken(_ name: String) -> String {
        let parts = name.split(separator: "-").map(String.init)
        guard parts.count >= 3, parts[0].lowercased() == "gpt" else { return name.hasPrefix("gpt") ? "GPT" + name.dropFirst(3) : name }
        return "GPT-" + parts[1] + " " + parts.dropFirst(2).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// Every account's models: the one plans start on first, then in the order OpenAI lists them.
    static var offered: [Model] {
        var out: [Model] = []
        for list in seen.sorted(by: { $0.key < $1.key }).map(\.value) { for m in list where !out.contains(where: { $0.id == m.id }) { out.append(m) } }
        return out.filter(\.isDefault) + out.filter { !$0.isDefault }
    }

    /// Older GPT models hidden from the picker once a newer one of the same family is offered.
    static let replacedBy: [String: [String]] = [
        "gpt-6.1-sol": ["gpt-6.2-sol"],
        "gpt-6-astra": ["gpt-6.3-astra", "gpt-6.2-astra"],
        "gpt-6-sol": ["gpt-6.2-sol", "gpt-6.1-sol"],
        "gpt-5.6-luna": ["gpt-6-luna"],
    ]

    /// Drops superseded GPT models when their newer replacement is in the same list.
    static func active(_ list: [Model]) -> [Model] {
        let ids = Set(list.map(\.id))
        return list.filter { m in !(replacedBy[m.id]?.contains(where: ids.contains) ?? false) }
    }

    static func find(_ id: String) -> Model? { seen.values.lazy.compactMap { $0.first { $0.id == id } }.first }

    /// The model an account's plan starts on, else the first it offers.
    static func planDefault(_ account: String, besides: Set<String>) -> String? {
        let list = (seen[account] ?? []).filter { !besides.contains($0.id) }
        return (list.first(where: \.isDefault) ?? list.first)?.id
    }

    /// The effort to ask for: the one picked, or the nearest the model has.
    static func effort(_ picked: String, model: String) -> String { clamp(picked, to: find(model)?.efforts ?? []) }

    static let ladder = ["minimal", "low", "medium", "high", "xhigh", "max", "ultra", "persistent"]
    static func clamp(_ picked: String, to has: [String]) -> String {
        guard !has.isEmpty, !has.contains(picked), let at = ladder.firstIndex(of: picked) else { return picked }
        // Down first (asking for less never fails for lack of plan), else up.
        return ladder[..<at].last { has.contains($0) } ?? ladder[at...].first { has.contains($0) } ?? picked
    }
}
