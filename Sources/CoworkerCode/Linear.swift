import Foundation

/// Linear through its GraphQL API with a personal API key (Linear › Settings › Security & access › Personal API keys),
/// kept in the Keychain. Used by the bug reporter (BugReport.swift) to file issues, with the window's picture attached.
@MainActor
enum Linear {
    static let keyName = "linear-api-key"
    static let endpoint = URL(string: "https://api.linear.app/graphql")!

    struct Team: Codable, Hashable, Identifiable { var id: String; var name: String; var key: String }
    struct Issue: Codable, Hashable { var identifier: String; var url: String }
    struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }

    static var key: String? { SecretStore.get(keyName).flatMap { $0.trimmed.isEmpty ? nil : $0.trimmed } }
    static var connected: Bool { key != nil && team != nil }

    /// The team bugs are filed in.
    static var team: Team? {
        get { UserDefaults.standard.data(forKey: "linearTeam").flatMap { try? JSONDecoder().decode(Team.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "linearTeam") }
    }

    static func request(_ query: String, _ variables: JSON = [:], key: String? = nil) async throws -> JSON {
        guard let k = key ?? self.key else { throw Failure(message: "Linear isn't connected. Add an API key in Settings › Linear.") }
        var r = URLRequest(url: endpoint, timeoutInterval: 20)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Personal API keys go as they are; OAuth tokens need "Bearer".
        r.setValue(k.hasPrefix("lin_oauth") ? "Bearer \(k)" : k, forHTTPHeaderField: "Authorization")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let (data, resp) = try await URLSession.shared.data(for: r)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? JSON ?? [:]
        if let errs = json.a("errors") as? [JSON], let first = errs.first {
            throw Failure(message: "Linear: " + (first.s("message") ?? "error"))
        }
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let d = json.d("data") else {
            throw Failure(message: "Linear answered \((resp as? HTTPURLResponse)?.statusCode ?? 0).")
        }
        return d
    }

    static func teams(key: String? = nil) async throws -> [Team] {
        let d = try await request("query { teams(first: 50) { nodes { id name key } } }", key: key)
        let nodes = (d.d("teams")?.a("nodes") as? [JSON]) ?? []
        return nodes.compactMap { n in
            guard let id = n.s("id"), let name = n.s("name") else { return nil }
            return Team(id: id, name: name, key: n.s("key") ?? "")
        }
    }

    /// The issue's input; a label named "Bug" in the team is added when there is one.
    static func issueInput(title: String, description: String, teamId: String, labelIds: [String]) -> JSON {
        var input: JSON = ["title": title, "description": description, "teamId": teamId]
        if !labelIds.isEmpty { input["labelIds"] = labelIds }
        return input
    }

    static func createIssue(title: String, description: String, team: Team) async throws -> Issue {
        let label: String? = (try? await bugLabel(team: team)) ?? nil
        let labels = label.map { [$0] } ?? []
        let d = try await request("""
            mutation($input: IssueCreateInput!) { issueCreate(input: $input) { success issue { identifier url } } }
            """, ["input": issueInput(title: title, description: description, teamId: team.id, labelIds: labels)])
        guard let i = d.d("issueCreate")?.d("issue"), let id = i.s("identifier"), let url = i.s("url") else {
            throw Failure(message: "Linear didn't create the issue.")
        }
        return Issue(identifier: id, url: url)
    }

    private static var labelCache: [String: String?] = [:]

    static func bugLabel(team: Team) async throws -> String? {
        if let c = labelCache[team.id] { return c }
        let d = try await request("""
            query($team: String!) { team(id: $team) { labels(first: 100) { nodes { id name } } } }
            """, ["team": team.id])
        let nodes = (d.d("team")?.d("labels")?.a("nodes") as? [JSON]) ?? []
        let id = nodes.first { ($0.s("name") ?? "").lowercased() == "bug" }?.s("id")
        labelCache[team.id] = id
        return id
    }

    /// Uploads a PNG to Linear's storage and returns its address for the issue's description.
    static func upload(png: Data, name: String) async throws -> String {
        let d = try await request("""
            mutation($size: Int!, $name: String!) { fileUpload(contentType: "image/png", filename: $name, size: $size) {
              success uploadFile { uploadUrl assetUrl headers { key value } } } }
            """, ["size": png.count, "name": name])
        guard let f = d.d("fileUpload")?.d("uploadFile"), let up = f.s("uploadUrl").flatMap(URL.init(string:)),
              let asset = f.s("assetUrl") else { throw Failure(message: "Linear gave no upload address.") }
        var r = URLRequest(url: up, timeoutInterval: 60)
        r.httpMethod = "PUT"
        r.setValue("image/png", forHTTPHeaderField: "Content-Type")
        r.setValue("public, max-age=31536000", forHTTPHeaderField: "Cache-Control")
        for h in (f.a("headers") as? [JSON]) ?? [] { if let k = h.s("key"), let v = h.s("value") { r.setValue(v, forHTTPHeaderField: k) } }
        let (_, resp) = try await URLSession.shared.upload(for: r, from: png)
        guard let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else {
            throw Failure(message: "The picture's upload failed.")
        }
        return asset
    }
}
