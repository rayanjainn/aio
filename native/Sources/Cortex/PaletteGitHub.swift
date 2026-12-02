import AppKit

/// ⌘K → `gh …`: the GitHub inbox plus repository, pull request, issue, code, people, stars, Actions and gist
/// search, and actions on a repository. Instant rows come from caches; live searches arrive a moment later.
extension PaletteModel {
    static func isGitHubQuery(_ lower: String) -> Bool {
        lower == "gh" || lower.hasPrefix("gh ") || lower == "github" || lower.hasPrefix("github ")
    }

    func githubRows(_ q: String) -> [PaletteRow] {
        let gh = GitHubService.shared
        guard gh.connected || !gh.token.isEmpty else {
            return [PaletteRow(id: "gh.connect", title: "Connect GitHub", subtitle: "Settings → Connections: inbox, repos, PRs, issues, code, Actions — all from ⌘K",
                               symbol: "link.circle", iconPath: nil, tag: "", kind: .command("app.settings"), section: "GitHub")]
        }
        let words = q.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
        let sub = words.count > 1 ? words[1].lowercased() : ""
        let arg = words.count > 2 ? words[2].trimmingCharacters(in: .whitespaces) : ""
        let drill = q.hasSuffix(" ")
        switch sub {
        case "": gh.refresh(); return githubCommands() + inboxRows(filter: "")
        case "repo", "repos", "r": return repoRows(arg, drill: drill)
        case "pr", "prs", "pulls", "pull": return issueRows(arg, pr: true)
        case "issue", "issues", "i": return issueRows(arg, pr: false)
        case "code", "c": return codeRows(arg)
        case "user", "users", "u", "people": return userRows(arg)
        case "star", "stars", "starred": return starRows(arg)
        case "run", "runs", "actions", "ci": return runRows(arg)
        case "gist", "gists": return gistRows(arg)
        case "new", "create": return newRows(arg)
        case "inbox", "notifications", "n": gh.refresh(); return inboxRows(filter: arg, readAll: true)
        default:
            // Free text: your inbox and repos match instantly, then GitHub's repository and PR/issue search.
            let text = words.dropFirst().joined(separator: " ")
            var out = inboxRows(filter: text.lowercased()) + localRepoRows(text, limit: 6)
            out.append(loadingRow("Searching GitHub for “\(text)”…"))
            late(delay: 0.35) { [weak self] in
                guard let self else { return [] }
                let known = Set(out.map(\.id))
                async let repos = try? GitHubIndex.shared.searchRepos(text)
                async let prs = try? GitHubIndex.shared.searchIssues(text, pr: true)
                async let issues = try? GitHubIndex.shared.searchIssues(text, pr: false)
                var rows = ((await repos) ?? []).map { self.repoRow($0, section: "Repositories on GitHub") }
                rows += ((await prs) ?? []).map { self.hitRow($0, section: "Pull requests") }
                rows += ((await issues) ?? []).map { self.hitRow($0, section: "Issues") }
                rows = rows.filter { !known.contains($0.id) }
                if let u = URL(string: "https://github.com/search?q=" + GitHubIndex.enc(text)) {
                    rows.append(PaletteRow(id: "gh.web", title: "Search github.com for “\(text)”", subtitle: "Everything, in the browser", symbol: "safari",
                                           iconPath: nil, tag: "", kind: .web(u.absoluteString), section: "More"))
                }
                return rows
            }
            return out
        }
    }

    // MARK: sections

    private func githubCommands() -> [PaletteRow] {
        let list: [(String, String, String, String)] = [
            ("gh repo ", "Repositories", "Yours first, then all of GitHub · ⌘↩ on one for its actions", "book.closed"),
            ("gh pr ", "Pull requests", "Involving you;  gh pr all <words>  for everyone's, or use qualifiers (repo:, author:)", "arrow.triangle.pull"),
            ("gh issue ", "Issues", "Involving you;  gh issue all <words>  for everyone's", "smallcircle.filled.circle"),
            ("gh code ", "Code", "Search code:  gh code fetchUser repo:owner/name", "doc.text.magnifyingglass"),
            ("gh runs ", "Actions runs", "Latest CI runs across your repos, or  gh runs owner/name", "bolt.horizontal.circle"),
            ("gh stars ", "Your stars", "Repositories you starred", "star"),
            ("gh user ", "People & orgs", "Find a user or organisation", "person.crop.circle"),
            ("gh gist ", "Gists", "Your gists; create a secret gist from the clipboard", "chevron.left.forwardslash.chevron.right"),
            ("gh new ", "New…", "Repository, issue or gist", "plus.circle"),
            ("gh inbox ", "Inbox", "Notifications; mark all as read", "bell"),
        ]
        return list.map { PaletteRow(id: "ghcmd:\($0.0)", title: $0.1, subtitle: $0.2, symbol: $0.3, iconPath: nil, tag: $0.0.trimmingCharacters(in: .whitespaces),
                                     kind: .command("query:" + $0.0), section: "GitHub") }
    }

    private func inboxRows(filter: String, readAll: Bool = false) -> [PaletteRow] {
        let gh = GitHubService.shared
        var out: [PaletteRow] = []
        let groups: [(String, [GHItem])] = [("Waiting for your review", gh.reviewRequests), ("Notifications", gh.notifications),
                                            ("Your pull requests", gh.myPRs), ("Assigned to you", gh.assigned)]
        for (section, items) in groups {
            for item in items where filter.isEmpty || item.title.lowercased().contains(filter) || item.repo.lowercased().contains(filter) {
                let symbol = item.kind == "review" ? "eye" : item.kind == "pr" ? "arrow.triangle.pull" : item.kind == "issue" ? "smallcircle.filled.circle" : "bell"
                out.append(PaletteRow(id: "gh:\(item.id)", title: item.title,
                                      subtitle: item.repo + (item.number > 0 ? " #\(item.number)" : "") + (item.updated.map { " · " + $0.formatted(.relative(presentation: .named)) } ?? ""),
                                      symbol: symbol, iconPath: nil, tag: "", kind: .web(item.url.absoluteString), section: section))
            }
        }
        if readAll && !gh.notifications.isEmpty {
            out.insert(PaletteRow(id: "gh.readall", title: "Mark all notifications as read", subtitle: "\(gh.notifications.count) unread", symbol: "envelope.open",
                                  iconPath: nil, tag: "", kind: .command("gh.readall"), section: "Notifications"), at: 0)
        }
        if readAll && out.isEmpty {
            out.append(PaletteRow(id: "gh.clear", title: "Inbox zero", subtitle: "No notifications, reviews, PRs or assigned issues", symbol: "checkmark.circle",
                                  iconPath: nil, tag: "", kind: .web("https://github.com/notifications"), section: "GitHub"))
        }
        return out
    }

    private func repoRows(_ arg: String, drill: Bool) -> [PaletteRow] {
        if GitHubIndex.isRepoName(arg), drill || GitHubIndex.shared.repos.contains(where: { $0.fullName.caseInsensitiveCompare(arg) == .orderedSame }) {
            return repoActions(arg)
        }
        Task { await GitHubIndex.shared.loadRepos() }
        var out = localRepoRows(arg, limit: arg.isEmpty ? 30 : 12)
        guard !arg.isEmpty else {
            if out.isEmpty { out.append(loadingRow("Loading your repositories…")) }
            return out
        }
        out.append(loadingRow("Searching GitHub…"))
        let known = Set(out.map(\.id))
        late(delay: 0.3) { [weak self] in
            guard let self else { return [] }
            do {
                let found = try await GitHubIndex.shared.searchRepos(arg).map { self.repoRow($0, section: "On GitHub") }.filter { !known.contains($0.id) }
                return found.isEmpty && known.isEmpty ? [self.emptyRow("No repositories match “\(arg)”")] : found
            } catch { return [self.errorRow(error)] }
        }
        return out
    }

    private func repoActions(_ r: String) -> [PaletteRow] {
        let name = r.split(separator: "/").last.map(String.init) ?? r
        let web = "https://github.com/" + r
        let starred = GitHubIndex.shared.starred.contains { $0.fullName == r }
        func row(_ id: String, _ title: String, _ sub: String, _ symbol: String, _ kind: RowKind) -> PaletteRow {
            PaletteRow(id: "ghrepo:\(r):\(id)", title: title, subtitle: sub, symbol: symbol, iconPath: nil, tag: "", kind: kind, section: r)
        }
        Task { await GitHubIndex.shared.loadStarred() }
        let clone = "mkdir -p ~/Developer && cd ~/Developer && { [ -d '\(name)' ] || git clone 'https://github.com/\(r).git'; } && cd '\(name)' && open ."
        return [
            row("open", "Open on GitHub", web, "safari", .web(web)),
            row("pulls", "Pull requests", web + "/pulls", "arrow.triangle.pull", .web(web + "/pulls")),
            row("issues", "Issues", web + "/issues", "smallcircle.filled.circle", .web(web + "/issues")),
            row("actions", "Actions", "Latest runs here:  gh runs \(r)", "bolt.horizontal.circle", .command("query:gh runs \(r)")),
            row("code", "Search code in \(name)", "gh code … repo:\(r)", "doc.text.magnifyingglass", .command("query:gh code repo:\(r) ")),
            row("dev", "Open in github.dev", "Browser editor", "chevron.left.forwardslash.chevron.right", .web("https://github.dev/" + r)),
            row("https", "Copy clone URL", "https://github.com/\(r).git", "doc.on.doc", .copy("https://github.com/\(r).git")),
            row("ssh", "Copy SSH clone URL", "git@github.com:\(r).git", "key", .copy("git@github.com:\(r).git")),
            row("clone", "Clone to ~/Developer", "Runs git clone in Terminal and opens the folder", "arrow.down.circle", .shell(clone)),
            row("newissue", "New issue", web + "/issues/new", "plus.circle", .web(web + "/issues/new")),
            row("releases", "Releases", web + "/releases", "shippingbox", .web(web + "/releases")),
            row("star", starred ? "Unstar" : "Star", starred ? "Remove from your stars" : "Add to your stars", starred ? "star.slash" : "star",
                .command(starred ? "gh.unstar:\(r)" : "gh.star:\(r)")),
        ]
    }

    private func issueRows(_ arg: String, pr: Bool) -> [PaletteRow] {
        let gh = GitHubService.shared
        let filter = arg.lowercased()
        let local = (pr ? gh.reviewRequests + gh.myPRs : gh.assigned).filter { filter.isEmpty || $0.title.lowercased().contains(filter) || $0.repo.lowercased().contains(filter) }
        var out = local.map { item in
            PaletteRow(id: "gh:\(item.url.absoluteString)", title: item.title, subtitle: "\(item.repo) #\(item.number)", symbol: pr ? "arrow.triangle.pull" : "smallcircle.filled.circle",
                       iconPath: nil, tag: item.kind == "review" ? "Review" : "", kind: .web(item.url.absoluteString), section: pr ? "Yours" : "Assigned to you")
        }
        out.append(loadingRow("Searching \(pr ? "pull requests" : "issues")…"))
        let known = Set(out.map(\.id))
        late(delay: 0.35) { [weak self] in
            guard let self else { return [] }
            do {
                let hits = try await GitHubIndex.shared.searchIssues(arg, pr: pr).map { self.hitRow($0, section: pr ? "Pull requests" : "Issues") }.filter { !known.contains($0.id) }
                return hits.isEmpty && known.isEmpty ? [self.emptyRow("Nothing found. Try  gh \(pr ? "pr" : "issue") all \(arg)")] : hits
            } catch { return [self.errorRow(error)] }
        }
        return out
    }

    private func codeRows(_ arg: String) -> [PaletteRow] {
        guard arg.replacingOccurrences(of: "repo:", with: "").split(separator: " ").contains(where: { !$0.contains(":") && $0.count >= 2 }) else {
            return [hint("Type what to find:  gh code useState  or  gh code fetchUser repo:owner/name")]
        }
        late(delay: 0.5) { [weak self] in
            guard let self else { return [] }
            do {
                let hits = try await GitHubIndex.shared.searchCode(arg).map { self.hitRow($0, section: "Code") }
                return hits.isEmpty ? [self.emptyRow("No code matches")] : hits
            } catch { return [self.errorRow(error)] }
        }
        return [loadingRow("Searching code…")]
    }

    private func userRows(_ arg: String) -> [PaletteRow] {
        guard arg.count >= 2 else { return [hint("Type a name:  gh user torvalds")] }
        late(delay: 0.35) { [weak self] in
            guard let self else { return [] }
            do {
                let hits = try await GitHubIndex.shared.searchUsers(arg).map { self.hitRow($0, section: "People") }
                return hits.isEmpty ? [self.emptyRow("No one by that name")] : hits
            } catch { return [self.errorRow(error)] }
        }
        return [loadingRow("Searching people…")]
    }

    private func starRows(_ arg: String) -> [PaletteRow] {
        let idx = GitHubIndex.shared
        let f = arg.lowercased()
        let rows = idx.starred.filter { f.isEmpty || $0.fullName.lowercased().contains(f) || $0.description.lowercased().contains(f) }
            .prefix(30).map { repoRow($0, section: "Your stars") }
        if idx.starred.isEmpty {
            late(delay: 0) { [weak self] in
                guard let self else { return [] }
                await GitHubIndex.shared.loadStarred()
                return GitHubIndex.shared.starred.filter { f.isEmpty || $0.fullName.lowercased().contains(f) }.prefix(30).map { self.repoRow($0, section: "Your stars") }
            }
            return [loadingRow("Loading your stars…")]
        }
        return Array(rows)
    }

    private func runRows(_ arg: String) -> [PaletteRow] {
        let repo = GitHubIndex.isRepoName(arg) ? arg : nil
        late(delay: 0.1) { [weak self] in
            guard let self else { return [] }
            do {
                let hits = try await GitHubIndex.shared.runs(repo: repo)
                    .filter { arg.isEmpty || repo != nil || $0.title.lowercased().contains(arg.lowercased()) || $0.subtitle.lowercased().contains(arg.lowercased()) }
                    .map { self.hitRow($0, section: repo.map { "Actions · \($0)" } ?? "Actions · your recent repos") }
                return hits.isEmpty ? [self.emptyRow("No workflow runs")] : hits
            } catch { return [self.errorRow(error)] }
        }
        return [loadingRow("Loading Actions runs…")]
    }

    private func gistRows(_ arg: String) -> [PaletteRow] {
        let f = arg.lowercased()
        late(delay: 0.1) { [weak self] in
            guard let self else { return [] }
            do {
                return try await GitHubIndex.shared.gists().filter { f.isEmpty || $0.title.lowercased().contains(f) || $0.subtitle.lowercased().contains(f) }
                    .map { self.hitRow($0, section: "Your gists") }
            } catch { return [self.errorRow(error)] }
        }
        return [PaletteRow(id: "gh.gistnew", title: "New secret gist from the clipboard", subtitle: "Creates it and copies the link", symbol: "plus.circle",
                           iconPath: nil, tag: "", kind: .command("gh.gist"), section: "Gists"),
                loadingRow("Loading your gists…")]
    }

    private func newRows(_ arg: String) -> [PaletteRow] {
        let parts = arg.split(separator: " ", maxSplits: 2).map(String.init)
        let what = parts.first?.lowercased() ?? ""
        if what == "repo" || what == "repository" {
            let name = parts.dropFirst().joined(separator: " ")
            return [PaletteRow(id: "gh.newrepo", title: name.isEmpty ? "New repository" : "New repository “\(name)”", subtitle: "Opens github.com/new to choose the details",
                               symbol: "plus.rectangle.on.folder", iconPath: nil, tag: "", kind: .web("https://github.com/new" + (name.isEmpty ? "" : "?name=" + GitHubIndex.enc(name))), section: "New")]
        }
        if what == "issue" {
            if parts.count >= 2, GitHubIndex.isRepoName(parts[1]) {
                let title = parts.count > 2 ? parts[2] : ""
                return [PaletteRow(id: "gh.newissue", title: "New issue in \(parts[1])" + (title.isEmpty ? "" : ": \(title)"), subtitle: "Opens the issue form, title filled in",
                                   symbol: "plus.circle", iconPath: nil, tag: "", kind: .web("https://github.com/\(parts[1])/issues/new" + (title.isEmpty ? "" : "?title=" + GitHubIndex.enc(title))), section: "New")]
            }
            let f = parts.count >= 2 ? parts[1].lowercased() : ""
            return GitHubIndex.shared.repos.filter { f.isEmpty || $0.fullName.lowercased().contains(f) }.prefix(10).map { r in
                PaletteRow(id: "gh.newissue:\(r.fullName)", title: "New issue in \(r.fullName)", subtitle: "Then type the title", symbol: "plus.circle",
                           iconPath: nil, tag: "", kind: .command("query:gh new issue \(r.fullName) "), section: "Pick a repository")
            }
        }
        if what == "gist" {
            return [PaletteRow(id: "gh.gistnew", title: "New secret gist from the clipboard", subtitle: "Creates it and copies the link", symbol: "plus.circle",
                               iconPath: nil, tag: "", kind: .command("gh.gist"), section: "New")]
        }
        return [
            PaletteRow(id: "gh.new.repo", title: "Repository", subtitle: "gh new repo <name>", symbol: "plus.rectangle.on.folder", iconPath: nil, tag: "", kind: .command("query:gh new repo "), section: "New"),
            PaletteRow(id: "gh.new.issue", title: "Issue", subtitle: "gh new issue <owner/repo> <title>", symbol: "plus.circle", iconPath: nil, tag: "", kind: .command("query:gh new issue "), section: "New"),
            PaletteRow(id: "gh.new.gist", title: "Gist from the clipboard", subtitle: "gh new gist", symbol: "chevron.left.forwardslash.chevron.right", iconPath: nil, tag: "", kind: .command("query:gh new gist"), section: "New"),
        ]
    }

    // MARK: rows

    private func localRepoRows(_ text: String, limit: Int) -> [PaletteRow] {
        let words = text.lowercased().split(separator: " ").map(String.init)
        return GitHubIndex.shared.repos.filter { r in
            let hay = (r.fullName + " " + r.description + " " + r.language).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }.prefix(limit).map { repoRow($0, section: "Your repositories") }
    }

    func repoRow(_ r: GHRepo, section: String) -> PaletteRow {
        var bits: [String] = []
        if !r.description.isEmpty { bits.append(r.description) }
        if !r.language.isEmpty { bits.append(r.language) }
        if r.stars > 0 { bits.append("★ \(r.stars)") }
        if let p = r.pushed { bits.append(p.formatted(.relative(presentation: .named))) }
        let tag = r.isArchived ? "Archived" : r.isPrivate ? "Private" : r.isFork ? "Fork" : ""
        return PaletteRow(id: "repo:\(r.fullName)", title: r.fullName, subtitle: bits.joined(separator: " · "), symbol: r.isPrivate ? "lock" : "book.closed",
                          iconPath: nil, tag: tag, kind: .repo(r.fullName), section: section)
    }

    private func hitRow(_ h: GHHit, section: String) -> PaletteRow {
        PaletteRow(id: "ghhit:\(h.id)", title: h.title, subtitle: h.subtitle, symbol: h.symbol, iconPath: nil, tag: h.tag, kind: .web(h.url), section: section)
    }

    private func loadingRow(_ text: String) -> PaletteRow {
        PaletteRow(id: "gh.loading", title: text, subtitle: "", symbol: "ellipsis", iconPath: nil, tag: "", kind: .copy(""), section: "GitHub")
    }
    private func emptyRow(_ text: String) -> PaletteRow {
        PaletteRow(id: "gh.none", title: text, subtitle: "", symbol: "magnifyingglass", iconPath: nil, tag: "", kind: .copy(""), section: "GitHub")
    }
    private func hint(_ text: String) -> PaletteRow {
        PaletteRow(id: "gh.hint", title: text, subtitle: "", symbol: "lightbulb", iconPath: nil, tag: "", kind: .copy(""), section: "GitHub")
    }
    private func errorRow(_ error: Error) -> PaletteRow {
        let code = (error as NSError).code
        let text = code == 403 || code == 429 ? "GitHub search limit reached — try again in a minute" : code == 401 ? "GitHub token expired — reconnect in Settings → Connections" : "GitHub: \(error.localizedDescription)"
        return PaletteRow(id: "gh.error", title: text, subtitle: "", symbol: "exclamationmark.triangle", iconPath: nil, tag: "", kind: .command("app.settings"), section: "GitHub")
    }

    /// Runs `work` after `delay` if the query hasn't changed, then swaps the "Searching…" row for its results.
    private func late(delay: Double, _ work: @escaping @MainActor () async -> [PaletteRow]) {
        let gen = currentGeneration
        Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard let self, self.currentGeneration == gen else { return }
            let rows = await work()
            self.appendLate(rows, gen: gen, removing: "gh.loading")
        }
    }
}
