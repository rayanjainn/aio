import AppKit

struct GHRepo: Identifiable, Equatable, Sendable {
    var id: String { fullName }
    let fullName: String
    let description: String
    let isPrivate: Bool
    let isFork: Bool
    let isArchived: Bool
    let stars: Int
    let language: String
    let pushed: Date?
    let defaultBranch: String

    init?(_ j: [String: Any]) {
        guard let name = j["full_name"] as? String else { return nil }
        fullName = name
        description = j["description"] as? String ?? ""
        isPrivate = j["private"] as? Bool ?? false
        isFork = j["fork"] as? Bool ?? false
        isArchived = j["archived"] as? Bool ?? false
        stars = j["stargazers_count"] as? Int ?? 0
        language = j["language"] as? String ?? ""
        pushed = GitHubService.parseDate(j["pushed_at"] as? String)
        defaultBranch = j["default_branch"] as? String ?? "main"
    }
}

struct GHHit: Equatable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let url: String
    let symbol: String
    var tag = ""
}

/// Everything beyond the inbox: your repositories (cached), stars, and live searches for repositories, pull
/// requests, issues, code, people, Actions runs and gists. Searches are cached for a minute and debounced by the
/// palette, because GitHub allows 30 searches a minute (10 for code).
@MainActor
final class GitHubIndex {
    static let shared = GitHubIndex()

    private(set) var repos: [GHRepo] = []
    private var reposAt: Date?
    private(set) var starred: [GHRepo] = []
    private var starredAt: Date?
    private var cache: [String: (at: Date, value: [GHHit])] = [:]
    private var repoCache: [String: (at: Date, value: [GHRepo])] = [:]

    private var token: String { GitHubService.shared.token }

    /// Your repositories (owned, collaborator, organisations), most recently pushed first. Refreshed every 10 min.
    func loadRepos(force: Bool = false) async {
        if !force, let at = reposAt, Date().timeIntervalSince(at) < 600 { return }
        let t = token
        guard !t.isEmpty else { return }
        var all: [GHRepo] = []
        for page in 1...3 {
            guard let list = try? await GitHubService.json("/user/repos?per_page=100&sort=pushed&affiliation=owner,collaborator,organization_member&page=\(page)", token: t) as? [[String: Any]] else { break }
            all += list.compactMap(GHRepo.init)
            if list.count < 100 { break }
        }
        if !all.isEmpty { repos = all; reposAt = Date() }
    }

    func loadStarred() async {
        if let at = starredAt, Date().timeIntervalSince(at) < 600 { return }
        let t = token
        guard !t.isEmpty, let list = try? await GitHubService.json("/user/starred?per_page=100", token: t) as? [[String: Any]] else { return }
        starred = list.compactMap(GHRepo.init); starredAt = Date()
    }

    func searchRepos(_ q: String) async throws -> [GHRepo] {
        let key = "repo:" + q
        if let c = repoCache[key], Date().timeIntervalSince(c.at) < 60 { return c.value }
        let obj = try await GitHubService.json("/search/repositories?q=\(Self.enc(q))&per_page=12", token: token) as? [String: Any]
        let out = ((obj?["items"] as? [[String: Any]]) ?? []).compactMap(GHRepo.init)
        repoCache[key] = (Date(), out)
        return out
    }

    /// Pull requests or issues. Without qualifiers it searches the ones involving you; `all …` searches everywhere.
    func searchIssues(_ q: String, pr: Bool) async throws -> [GHHit] {
        var text = q.trimmingCharacters(in: .whitespaces)
        var scope = "involves:@me "
        if text.lowercased().hasPrefix("all ") || text.lowercased() == "all" { text = String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces); scope = "" }
        if text.contains(":") { scope = "" }
        let query = (pr ? "is:pr " : "is:issue ") + scope + text + " archived:false"
        return try await cached("issues:" + query) {
            let obj = try await GitHubService.json("/search/issues?q=\(Self.enc(query))&sort=updated&per_page=15", token: self.token) as? [String: Any]
            return ((obj?["items"] as? [[String: Any]]) ?? []).compactMap { i in
                guard let url = i["html_url"] as? String else { return nil }
                let repo = (i["repository_url"] as? String).map { $0.components(separatedBy: "/repos/").last ?? $0 } ?? ""
                let state = i["state"] as? String ?? ""
                let isDraft = i["draft"] as? Bool ?? false
                let merged = ((i["pull_request"] as? [String: Any])?["merged_at"] as? String) != nil
                let when = GitHubService.parseDate(i["updated_at"] as? String).map { " · " + $0.formatted(.relative(presentation: .named)) } ?? ""
                let symbol = pr ? (merged ? "arrow.triangle.merge" : state == "closed" ? "xmark.circle" : "arrow.triangle.pull")
                                : (state == "closed" ? "checkmark.circle" : "smallcircle.filled.circle")
                return GHHit(id: url, title: i["title"] as? String ?? "", subtitle: "\(repo) #\(i["number"] as? Int ?? 0)\(when)", url: url, symbol: symbol,
                             tag: merged ? "Merged" : isDraft ? "Draft" : state.capitalized)
            }
        }
    }

    func searchCode(_ q: String) async throws -> [GHHit] {
        try await cached("code:" + q) {
            let obj = try await GitHubService.json("/search/code?q=\(Self.enc(q))&per_page=15", token: self.token) as? [String: Any]
            return ((obj?["items"] as? [[String: Any]]) ?? []).compactMap { i in
                guard let url = i["html_url"] as? String else { return nil }
                let repo = (i["repository"] as? [String: Any])?["full_name"] as? String ?? ""
                return GHHit(id: url, title: i["name"] as? String ?? "", subtitle: "\(repo) · \(i["path"] as? String ?? "")", url: url, symbol: "doc.text.magnifyingglass")
            }
        }
    }

    func searchUsers(_ q: String) async throws -> [GHHit] {
        try await cached("user:" + q) {
            let obj = try await GitHubService.json("/search/users?q=\(Self.enc(q))&per_page=10", token: self.token) as? [String: Any]
            return ((obj?["items"] as? [[String: Any]]) ?? []).compactMap { i in
                guard let login = i["login"] as? String, let url = i["html_url"] as? String else { return nil }
                return GHHit(id: url, title: login, subtitle: (i["type"] as? String ?? "User") + " · github.com/" + login, url: url,
                             symbol: (i["type"] as? String) == "Organization" ? "building.2" : "person.crop.circle")
            }
        }
    }

    /// Latest workflow runs: one repository, or across your six most recently pushed ones.
    func runs(repo: String?) async throws -> [GHHit] {
        if repos.isEmpty { await loadRepos() }
        let targets = repo.map { [$0] } ?? Array(repos.filter { !$0.isArchived }.prefix(6).map(\.fullName))
        return try await cached("runs:" + targets.joined(separator: ",")) {
            var all: [(Date, GHHit)] = []
            try await withThrowingTaskGroup(of: [(Date, GHHit)].self) { group in
                let t = self.token
                for r in targets {
                    group.addTask {
                        guard let obj = try? await GitHubService.json("/repos/\(r)/actions/runs?per_page=\(repo == nil ? 3 : 15)", token: t) as? [String: Any] else { return [] }
                        return ((obj["workflow_runs"] as? [[String: Any]]) ?? []).compactMap { w in
                            guard let url = w["html_url"] as? String else { return nil }
                            let status = w["status"] as? String ?? "", conclusion = w["conclusion"] as? String ?? ""
                            let created = GitHubService.parseDate(w["created_at"] as? String) ?? .distantPast
                            let symbol = status != "completed" ? "clock" : conclusion == "success" ? "checkmark.circle.fill"
                                : conclusion == "failure" ? "xmark.octagon.fill" : conclusion == "cancelled" ? "slash.circle" : "minus.circle"
                            let label = status != "completed" ? status.replacingOccurrences(of: "_", with: " ").capitalized : conclusion.capitalized
                            let branch = w["head_branch"] as? String ?? ""
                            return (created, GHHit(id: url, title: "\(w["name"] as? String ?? "Workflow") · \(branch)",
                                                   subtitle: "\(r) · \(w["display_title"] as? String ?? "") · \(created.formatted(.relative(presentation: .named)))",
                                                   url: url, symbol: symbol, tag: label))
                        }
                    }
                }
                for try await part in group { all += part }
            }
            return all.sorted { $0.0 > $1.0 }.prefix(15).map(\.1)
        }
    }

    func gists() async throws -> [GHHit] {
        try await cached("gists") {
            let list = try await GitHubService.json("/gists?per_page=50", token: self.token) as? [[String: Any]] ?? []
            return list.compactMap { g in
                guard let url = g["html_url"] as? String else { return nil }
                let files = (g["files"] as? [String: Any])?.keys.sorted() ?? []
                let desc = (g["description"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? files.first ?? "Gist"
                return GHHit(id: url, title: desc, subtitle: files.joined(separator: ", "), url: url, symbol: "chevron.left.forwardslash.chevron.right",
                             tag: (g["public"] as? Bool ?? false) ? "" : "Secret")
            }
        }
    }

    // MARK: actions (each one is something you picked in ⌘K)

    func perform(_ id: String) {
        let t = token
        guard !t.isEmpty else { return }
        if id == "gh.readall" {
            Task {
                do {
                    _ = try await GitHubService.json("/notifications", token: t, method: "PUT", body: Data("{}".utf8))
                    Toast.show("checkmark.circle", "All GitHub notifications marked as read")
                } catch { Toast.show("exclamationmark.triangle", "GitHub: \(error.localizedDescription)") }
                GitHubService.shared.refresh()
            }
        } else if id.hasPrefix("gh.star:") || id.hasPrefix("gh.unstar:") {
            let star = id.hasPrefix("gh.star:")
            let repo = String(id.drop(while: { $0 != ":" }).dropFirst())
            Task {
                do {
                    _ = try await GitHubService.json("/user/starred/\(repo)", token: t, method: star ? "PUT" : "DELETE")
                    starredAt = nil
                    Toast.show(star ? "star.fill" : "star", star ? "Starred \(repo)" : "Unstarred \(repo)")
                } catch {
                    // PUT/DELETE answer 204 with no body; JSON parsing of nothing is not a failure.
                    if (error as NSError).domain == NSCocoaErrorDomain { starredAt = nil; Toast.show(star ? "star.fill" : "star", star ? "Starred \(repo)" : "Unstarred \(repo)") }
                    else { Toast.show("exclamationmark.triangle", "GitHub: \(error.localizedDescription)") }
                }
            }
        } else if id == "gh.gist" {
            guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { Toast.show("doc.on.clipboard", "Copy some text first"); return }
            let body: [String: Any] = ["description": "From AIO", "public": false, "files": ["snippet.txt": ["content": text]]]
            Task {
                do {
                    let obj = try await GitHubService.json("/gists", token: t, method: "POST", body: try JSONSerialization.data(withJSONObject: body)) as? [String: Any]
                    if let url = obj?["html_url"] as? String {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url, forType: .string)
                        Toast.show("link", "Secret gist created, link copied")
                    }
                    cache["gists"] = nil
                } catch { Toast.show("exclamationmark.triangle", "GitHub: \(error.localizedDescription) (the token needs the gist scope)") }
            }
        }
    }

    // MARK: helpers

    private func cached(_ key: String, _ load: () async throws -> [GHHit]) async throws -> [GHHit] {
        if let c = cache[key], Date().timeIntervalSince(c.at) < 60 { return c.value }
        let v = try await load()
        if cache.count > 80 { cache.removeAll() }
        cache[key] = (Date(), v)
        return v
    }

    nonisolated static func enc(_ s: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=#")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// "owner/name" (exactly one slash, GitHub's allowed characters).
    nonisolated static func isRepoName(_ s: String) -> Bool {
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return false }
        let ok = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return s.unicodeScalars.allSatisfy { ok.contains($0) || $0 == "/" }
    }
}
