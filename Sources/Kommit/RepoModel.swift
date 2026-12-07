import AppKit
import Foundation

/// History selection id for the "Uncommitted changes" row.
let workingID = "WORKING"

@MainActor
final class RepoModel: ObservableObject {
    /// The live model (used by the debug snapshot hook).
    static weak var current: RepoModel?
    @Published var repo: URL?
    @Published var commits: [Commit] = []
    @Published var graph: [GraphRow] = []
    @Published var headID: String?
    @Published var branches: [String] = []          // local
    @Published var remoteBranches: [String] = []    // e.g. origin/main
    @Published var currentBranch: String?           // nil when detached
    @Published var selected: String? = workingID { didSet { if selected != oldValue { loadSelection() } } }

    // Middle pane: the "base" commit (HEAD for working changes, parent for a commit).
    @Published var baseTitle = ""
    @Published var baseInfo: [String] = []

    // Right pane.
    @Published var unstaged: [FileDiff] = []
    @Published var staged: [FileDiff] = []
    @Published var untracked: [String] = []
    @Published var commitChanges: [FileDiff] = []
    @Published var commitInfo: [String] = []
    @Published var commitMessage = ""
    @Published var changesTitle = ""

    @Published var error: String?

    /// File tab last clicked in either pane; both panes show it when they contain it.
    @Published var selectedFile: String?

    var isWorking: Bool { selected == workingID }

    /// e.g. "1 staged file" or "2 unstaged files, 1 untracked file" (Sublime Merge style).
    var workingSummary: String {
        let parts = [(unstaged.count, "unstaged"), (staged.count, "staged"), (untracked.count, "untracked")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1) file\($0.0 == 1 ? "" : "s")" }
        return parts.isEmpty ? "No changes" : parts.joined(separator: ", ")
    }

    init() {
        defer { RepoModel.current = self }
        // Path argument > last opened repo > current directory. Finder launches pass "-psn_…" args.
        let arg = CommandLine.arguments.dropFirst().first { !$0.hasPrefix("-") }
        let path = arg
            ?? UserDefaults.standard.string(forKey: "lastRepo")
            ?? UserDefaults(suiteName: "local.gitmin")?.string(forKey: "lastRepo")   // pre-rename name
            ?? FileManager.default.currentDirectoryPath
        open(URL(fileURLWithPath: path), quiet: arg == nil)
    }

    func pickRepo() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL, quiet: Bool = false) {
        do {
            let top = try runGit(url, ["rev-parse", "--show-toplevel"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            repo = URL(fileURLWithPath: top)
            UserDefaults.standard.set(top, forKey: "lastRepo")
            infoCache = [:]; detailsCache = [:]
            selected = workingID
            reload()
        } catch {
            if !quiet { self.error = "Not a git repository: \(url.path)" }
        }
    }

    // MARK: Loading (all git runs off the main thread)

    private var commitsByID: [String: Commit] = [:]
    /// Commit details never change for a given hash, so they're cached.
    private var infoCache: [String: [String]] = [:]
    private var detailsCache: [String: (info: [String], files: [FileDiff])] = [:]
    /// Bumped on each load; a result is dropped if a newer load started meanwhile.
    private var reloadGen = 0, workingGen = 0, selectionGen = 0

    /// Runs a read-only git command on a background thread.
    private func read(_ args: [String]) async -> String {
        guard let repo else { return "" }
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: (try? runGit(repo, args)) ?? "")
            }
        }
    }

    /// Writes go through one serial queue, in click order, so two never touch the index at once.
    private static let writeQueue = DispatchQueue(label: "kommit.write", qos: .userInitiated)

    /// Runs a git command that changes the repo; returns git's error message, if any.
    private func write(_ args: [String], input: String? = nil) async -> String? {
        guard let repo else { return nil }
        return await withCheckedContinuation { cont in
            Self.writeQueue.async {
                do { _ = try runGit(repo, args, input: input); cont.resume(returning: nil) }
                catch { cont.resume(returning: error.localizedDescription) }
            }
        }
    }

    func reload() {
        guard repo != nil else { return }
        reloadGen += 1
        let gen = reloadGen
        let sep = "\u{1f}"
        Task {
            // All local/remote branches and tags (not stashes), newest first, for the branch graph.
            async let logOut = read(["log", "-n", "500", "--date-order", "--branches", "--remotes", "--tags", "HEAD",
                                     "--format=%H\(sep)%h\(sep)%s\(sep)%an\(sep)%ar\(sep)%P\(sep)%D"])
            async let refsOut = read(["for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes"])
            let (log, refs) = await (logOut, refsOut)
            guard gen == reloadGen else { return }

            commits = splitLines(log).compactMap { line in
                let f = line.components(separatedBy: sep)
                guard f.count == 7 else { return nil }
                return Commit(id: f[0], short: f[1], subject: f[2], author: f[3], date: f[4],
                              parents: f[5].split(separator: " ").map(String.init),
                              refs: f[6].isEmpty ? [] : f[6].components(separatedBy: ", "))
            }
            commitsByID = Dictionary(commits.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            // HEAD and the current branch come from the log's decorations ("HEAD -> main" / "HEAD").
            headID = nil; currentBranch = nil
            for c in commits {
                if let r = c.refs.first(where: { $0 == "HEAD" || $0.hasPrefix("HEAD -> ") }) {
                    headID = c.id
                    currentBranch = r.hasPrefix("HEAD -> ") ? String(r.dropFirst(8)) : nil
                    break
                }
            }
            graph = layoutGraph(commits, head: headID)
            let refNames = splitLines(refs)
            branches = refNames.filter { $0.hasPrefix("refs/heads/") }.map { String($0.dropFirst(11)) }
            remoteBranches = refNames.filter { $0.hasPrefix("refs/remotes/") && !$0.hasSuffix("/HEAD") }
                .map { String($0.dropFirst(13)) }

            prefetch(commits.prefix(40).map(\.id))
            loadWorking()
            if !isWorking && commitsByID[selected ?? ""] == nil {
                selected = workingID   // didSet loads
            } else {
                loadSelection()
            }
        }
    }

    private func loadWorking() {
        guard repo != nil else { return }
        workingGen += 1
        let gen = workingGen
        Task {
            async let u = read(["diff", "--no-color", "--no-ext-diff"])
            async let s = read(["diff", "--cached", "--no-color", "--no-ext-diff"])
            async let n = read(["ls-files", "--others", "--exclude-standard"])
            let (uOut, sOut, nOut) = await (u, s, n)
            // Parsing (incl. word highlights) can be heavy for big diffs: keep it off the main thread.
            let (uFiles, sFiles) = await Task.detached(priority: .userInitiated) {
                (parseDiff(uOut), parseDiff(sOut))
            }.value
            guard gen == workingGen else { return }
            unstaged = uFiles
            staged = sFiles
            untracked = splitLines(nOut)
        }
    }

    private func isHash(_ rev: String) -> Bool { rev.count == 40 && rev.allSatisfy(\.isHexDigit) }

    private func info(_ rev: String) async -> [String] {
        if let hit = infoCache[rev] { return hit }
        // First line: compact metadata; the rest: the full message.
        let out = splitLines(await read(["show", "-s", "--date=format:%Y-%m-%d %H:%M",
                                         "--format=%h · %an · %ad%n%B", rev]))
        if isHash(rev) { infoCache[rev] = out }
        return out
    }

    /// Header lines and per-file diff vs. first parent, from a single `git show`.
    private func details(_ rev: String) async -> (info: [String], files: [FileDiff]) {
        if let hit = detailsCache[rev] { return hit }
        let out = await read(["show", "--no-color", "--no-ext-diff", "--diff-merges=first-parent",
                              "--date=format:%Y-%m-%d %H:%M", "--format=%h · %an · %ad%n%B", rev])
        let result = await Task.detached(priority: .userInitiated) { () -> ([String], [FileDiff]) in
            let lines = splitLines(out)
            let cut = lines.firstIndex { $0.hasPrefix("diff --git ") } ?? lines.count
            var info = Array(lines[..<cut])
            while info.last?.isEmpty == true { info.removeLast() }
            return (info, parseDiff(lines[cut...].joined(separator: "\n")))
        }.value
        if isHash(rev) { detailsCache[rev] = result; infoCache[rev] = result.0 }
        return result
    }

    /// Warms the cache in the background so clicking through history is instant.
    private var prefetching = false
    private func prefetch(_ revs: [String]) {
        let todo = revs.filter { detailsCache[$0] == nil }
        guard !todo.isEmpty, !prefetching else { return }
        prefetching = true
        Task(priority: .utility) {
            for rev in todo where detailsCache[rev] == nil { _ = await details(rev) }
            prefetching = false
        }
    }

    private func baseLines(_ base: String?) async -> [String] {
        guard let base else { return [] }
        return await info(base)
    }

    private func loadSelection() {
        guard repo != nil, let selected else { return }
        selectionGen += 1
        let gen = selectionGen
        let working = selected == workingID
        // Middle pane = base: HEAD for uncommitted changes, the previous commit otherwise.
        let base: String? = working
            ? (commits.isEmpty ? nil : (headID ?? "HEAD"))
            : commitsByID[selected].map { $0.parents.first } ?? "\(selected)^"
        if working {
            changesTitle = "After · uncommitted changes"
        } else {
            let c = commitsByID[selected]
            changesTitle = c.map { "After · \($0.short) \($0.subject)" } ?? "After"
        }
        if let base {
            let c = commitsByID[base]
            let label = working ? "Before · latest commit" : "Before · previous commit"
            baseTitle = "\(label) · \(c?.short ?? String(base.prefix(7))) \(c?.subject ?? "")"
        } else {
            baseTitle = working ? "Before · no commits yet" : "Before · nothing (root commit)"
        }

        if !working, let idx = commits.firstIndex(where: { $0.id == selected }) {
            prefetch(commits[max(0, idx - 5)..<min(commits.count, idx + 20)].map(\.id))
        }
        // Cached → show at once, no flicker.
        let cachedBase = base.flatMap { infoCache[$0] }
        let cachedDetails = working ? nil : detailsCache[selected]
        if let cachedBase { baseInfo = cachedBase } else if base == nil { baseInfo = [] }
        if working { (commitInfo, commitChanges) = ([], []) }
        else if let cachedDetails { (commitInfo, commitChanges) = cachedDetails }
        if (base == nil || cachedBase != nil) && (working || cachedDetails != nil) { return }

        Task {
            async let b: [String] = baseLines(base)
            async let d: (info: [String], files: [FileDiff])? = working ? nil : details(selected)
            let (baseLines, det) = await (b, d)
            guard gen == selectionGen else { return }
            baseInfo = baseLines
            if let det { (commitInfo, commitChanges) = det }
        }
    }

    enum HunkAction { case accept, reject, unstage }

    /// Accept = stage, Reject = discard from the working tree, Unstage = move back out of the index.
    /// With `lines` non-empty, only those +/- lines of the hunk are affected.
    func perform(_ action: HunkAction, _ hunk: Hunk, lines: Set<Int> = []) {
        let reverse = action != .accept
        let patch = lines.isEmpty ? hunk.patch : hunk.partialPatch(lines, reverse: reverse)
        let args: [String] = switch action {
        case .accept: ["apply", "--cached", "--recount", "-"]
        case .reject: ["apply", "-R", "--recount", "-"]
        case .unstage: ["apply", "--cached", "-R", "--recount", "-"]
        }
        run(args, input: patch)
    }

    func stageFile(_ path: String) { run(["add", "--", path]) }

    func unstageFile(_ path: String) {
        Task {
            // `restore --staged` needs a HEAD; fall back to `rm --cached` in a fresh repo.
            if await write(["restore", "--staged", "--", path]) != nil,
               let err = await write(["rm", "--cached", "-q", "--", path]) {
                error = err
            }
            refresh()
        }
    }

    func discardFile(_ path: String) {
        guard confirm("Discard all unstaged changes to \(path)?") else { return }
        run(["restore", "--", path])
    }

    /// Untracked files are moved to the Trash rather than deleted.
    func trashUntracked(_ path: String) {
        guard let repo, confirm("Move \(path) to the Trash?", button: "Move to Trash") else { return }
        do { try FileManager.default.trashItem(at: repo.appendingPathComponent(path), resultingItemURL: nil) }
        catch { self.error = error.localizedDescription }
        refresh()
    }

    /// Appends the file (anchored to the repo root) to the top-level .gitignore.
    func ignore(_ path: String) {
        guard let repo else { return }
        let url = repo.appendingPathComponent(".gitignore")
        var text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        text += "/\(path)\n"
        do { try text.write(to: url, atomically: true, encoding: .utf8) }
        catch { self.error = error.localizedDescription }
        refresh()
    }

    // MARK: Branches

    func checkout(_ branch: String) { runReload(["checkout", branch]) }

    /// Remote branch: switch to the local branch of the same name, creating a tracking one if needed.
    func checkoutRemote(_ remote: String) {
        let local = String(remote.split(separator: "/", maxSplits: 1).last ?? Substring(remote))
        if branches.contains(local) { checkout(local) } else { runReload(["checkout", "--track", remote]) }
    }

    func checkoutDetached(_ rev: String) { runReload(["checkout", "--detach", rev]) }

    func createBranch(at rev: String = "HEAD") {
        guard let name = prompt("New branch at \(rev == "HEAD" ? "HEAD" : String(rev.prefix(7)))",
                                placeholder: "branch-name", ok: "Create & Checkout") else { return }
        runReload(["checkout", "-b", name, rev])
    }

    func deleteBranch(_ name: String) {
        guard confirm("Delete branch \(name)?", button: "Delete") else { return }
        runReload(["branch", "-d", name])   // -d refuses unmerged branches; git's error is shown
    }

    func merge(_ branch: String) {
        guard confirm("Merge \(branch) into \(currentBranch ?? "HEAD")?", button: "Merge") else { return }
        runReload(["merge", "--no-edit", branch])
    }

    private func runReload(_ args: [String]) {
        Task {
            if let err = await write(args) { error = err }
            reload()
        }
    }

    private func prompt(_ title: String, placeholder: String, ok: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = placeholder
        alert.accessoryView = field
        alert.addButton(withTitle: ok)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    func commit() {
        guard !staged.isEmpty, !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let message = commitMessage
        Task {
            if let err = await write(["commit", "-F", "-"], input: message) { error = err }
            else if commitMessage == message { commitMessage = "" }
            reload()
        }
    }

    private func run(_ args: [String], input: String? = nil) {
        Task {
            if let err = await write(args, input: input) { error = err }
            refresh()
        }
    }

    private func refresh() { loadWorking(); loadSelection() }

    private func confirm(_ text: String, button: String = "Discard") -> Bool {
        let alert = NSAlert()
        alert.messageText = text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
