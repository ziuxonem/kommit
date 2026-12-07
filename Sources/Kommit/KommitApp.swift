import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched via `swift run` (no .app bundle).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Debug: KOMMIT_SNAPSHOT=/path/out.png renders the window (incl. title bar) to a PNG and quits.
        if let out = ProcessInfo.processInfo.environment["KOMMIT_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                let win = NSApp.windows.max { $0.frame.width < $1.frame.width }
                // cacheDisplay can't draw the sidebar column, so render the history rows separately.
                if let model = RepoModel.current {
                    let r = ImageRenderer(content: HistoryRows(selectedFocused: false)
                        .environmentObject(model).frame(width: 320).background(.white))
                    r.scale = 2
                    if let img = r.nsImage, let tiff = img.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: out.replacingOccurrences(of: ".png", with: "-history.png")))
                    }
                }
                if let frame = win?.contentView?.superview,
                   let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                    frame.cacheDisplay(in: frame.bounds, to: rep)
                    do { try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out)) }
                    catch { try? "\(error)".write(toFile: out + ".txt", atomically: true, encoding: .utf8) }
                } else {
                    try? "no window among \(NSApp.windows.count): \(NSApp.windows.map { "\($0.frame)" })"
                        .write(toFile: out + ".txt", atomically: true, encoding: .utf8)
                }
                NSApp.terminate(nil)
            }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
}

@main
struct KommitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = RepoModel()

    init() {
        // A repo path argument is ours; don't let AppKit treat it as a file to open
        // (that suppresses the main window).
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])
    }

    var body: some Scene {
        WindowGroup("Kommit") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1100, minHeight: 600)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            SidebarCommands()   // View ▸ Toggle Sidebar (⌃⌘S)
            CommandGroup(after: .sidebar) { WrapLinesToggle().keyboardShortcut("z", modifiers: .option) }
        }
        Settings { SettingsView() }   // Kommit ▸ Settings… (⌘,)
    }
}

/// Diff display preferences, stored in UserDefaults.
enum Prefs {
    static let wrapLines = "wrapLines"
}

struct WrapLinesToggle: View {
    @AppStorage(Prefs.wrapLines) private var wrap = true
    var body: some View { Toggle("Wrap Long Lines", isOn: $wrap) }
}

struct SettingsView: View {
    var body: some View {
        Form {
            WrapLinesToggle()
            Text("When off, each diff line stays on one row and long lines are cut with “…”. Toggle anytime with ⌥Z.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 380)
    }
}

struct ContentView: View {
    @EnvironmentObject var model: RepoModel

    var body: some View {
        NavigationSplitView {
            HistoryPane()
                .navigationSplitViewColumnWidth(min: 240, ideal: 300)
                .toolbar {
                    // In the sidebar's part of the title bar, next to the system sidebar toggle.
                    ToolbarItemGroup {
                        Button { model.pickRepo() } label: { Label("Open…", systemImage: "folder") }
                            .help("Open repository")
                        Button { model.reload() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                            .keyboardShortcut("r").help("Refresh (⌘R)")
                    }
                }
        } detail: {
            // The toolbar is transparent and has nothing over the diff, so the diff runs up into
            // the title-bar strip instead of leaving an empty band.
            DiffView()
                .ignoresSafeArea(.container, edges: .top)
        }
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.reload()
        }
        .alert("Git error", isPresented: Binding(get: { model.error != nil },
                                                 set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }
}

// MARK: - Pane 1: history with branch graph

struct HistoryPane: View {
    @EnvironmentObject var model: RepoModel
    @FocusState private var focused: Bool
    static let rowHeight: CGFloat = 40

    var body: some View {
        Group {
            if model.repo == nil {
                ContentUnavailableView {
                    Label("No repository", systemImage: "folder")
                } actions: {
                    Button("Open…") { model.pickRepo() }
                }
            } else {
                VStack(spacing: 0) {
                    HStack { BranchMenu(); Spacer() }
                        .padding(.horizontal, 10).frame(height: 30)
                    Divider()
                    list
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                HistoryRows(selectedFocused: focused, onSelect: { focused = true })
            }
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { move(-1, proxy); return .handled }
            .onKeyPress(.downArrow) { move(1, proxy); return .handled }
        }
    }

    private func move(_ delta: Int, _ proxy: ScrollViewProxy) {
        let ids = [workingID] + model.commits.map(\.id)
        guard let cur = ids.firstIndex(of: model.selected ?? workingID) else { return }
        let next = ids[max(0, min(ids.count - 1, cur + delta))]
        model.selected = next
        proxy.scrollTo(next)
    }
}

/// The history rows: working-copy row + one row per commit with its graph lanes.
struct HistoryRows: View {
    @EnvironmentObject var model: RepoModel
    var selectedFocused: Bool
    var onSelect: () -> Void = {}

    /// Text starts right after each row's own lanes (like `git log --graph`), capped so many
    /// branches don't push it far right.
    private func graphWidth(_ lanes: Int) -> CGFloat {
        CGFloat(min(max(lanes, 1), GraphCell.maxLanes)) * GraphCell.laneWidth
    }

    var body: some View {
                LazyVStack(alignment: .leading, spacing: 0) {
                    row(id: workingID) {
                        GraphCell(row: .working(linkedToHead: model.headID != nil))
                            .frame(width: graphWidth(1), height: Self.rowHeight, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.workingSummary).lineLimit(1)
                            Text("Commit Changes").font(.caption).italic().foregroundStyle(.secondary)
                        }
                    }
                    ForEach(Array(model.commits.enumerated()), id: \.element.id) { i, c in
                        row(id: c.id) {
                            if i < model.graph.count {
                                GraphCell(row: model.graph[i])
                                    .frame(width: graphWidth(model.graph[i].width), height: Self.rowHeight,
                                           alignment: .leading)
                                    .clipped()
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    ForEach(c.refs, id: \.self) { RefBadge(ref: $0) }
                                    Text(c.subject).lineLimit(1)
                                        .fontWeight(c.id == model.headID ? .bold : .regular)
                                }
                                Text("\(c.short) · \(c.author) · \(c.date)")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .contextMenu { CommitMenu(commit: c) }
                    }
                }
    }

    private static let rowHeight = HistoryPane.rowHeight

    private func row<Content: View>(id: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) { content() }
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, minHeight: Self.rowHeight, maxHeight: Self.rowHeight, alignment: .leading)
            .background(model.selected == id ? Color.accentColor.opacity(selectedFocused ? 0.3 : 0.18) : .clear)
            .contentShape(Rectangle())
            .onTapGesture { model.selected = id; onSelect() }
            .id(id)
    }
}

/// Current branch; switch to another, or create one.
struct BranchMenu: View {
    @EnvironmentObject var model: RepoModel

    var body: some View {
        Menu {
            ForEach(model.branches, id: \.self) { b in
                Button { model.checkout(b) } label: {
                    if b == model.currentBranch { Label(b, systemImage: "checkmark") } else { Text(b) }
                }
            }
            if !model.remoteBranches.isEmpty {
                Menu("Remote") {
                    ForEach(model.remoteBranches, id: \.self) { r in Button(r) { model.checkoutRemote(r) } }
                }
            }
            Divider()
            Button("New Branch…") { model.createBranch() }
        } label: {
            Label(model.currentBranch ?? "detached", systemImage: "arrow.triangle.branch")
                .labelStyle(.titleAndIcon)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Switch or create branch")
    }
}

/// Right-click menu on a history row.
struct CommitMenu: View {
    @EnvironmentObject var model: RepoModel
    let commit: Commit

    var body: some View {
        let names = commit.refs.map { $0.replacingOccurrences(of: "HEAD -> ", with: "") }
        let local = names.filter { model.branches.contains($0) }
        let remote = names.filter { model.remoteBranches.contains($0) }
        ForEach(local, id: \.self) { b in
            if b != model.currentBranch {
                Button("Checkout \(b)") { model.checkout(b) }
                Button("Merge \(b) into \(model.currentBranch ?? "HEAD")…") { model.merge(b) }
                Button("Delete \(b)…") { model.deleteBranch(b) }
                Divider()
            }
        }
        ForEach(remote, id: \.self) { r in
            Button("Checkout \(r) as Local Branch") { model.checkoutRemote(r) }
        }
        Button("Create Branch Here…") { model.createBranch(at: commit.id) }
        Button("Checkout This Commit (Detached)") { model.checkoutDetached(commit.id) }
        Divider()
        Button("Copy Hash") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(commit.id, forType: .string)
        }
    }
}

/// Branch / tag label, like "main", "origin/main", "v1.0".
struct RefBadge: View {
    let ref: String

    var body: some View {
        let isHead = ref.hasPrefix("HEAD -> ") || ref == "HEAD"
        let isTag = ref.hasPrefix("tag: ")
        let name = ref.replacingOccurrences(of: "HEAD -> ", with: "").replacingOccurrences(of: "tag: ", with: "")
        Text(name)
            .font(.caption2.weight(isHead ? .bold : .regular))
            .lineLimit(1)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background((isTag ? Color.yellow : isHead ? Color.accentColor : Color.gray).opacity(0.25),
                        in: Capsule())
    }
}

// MARK: - Panes 2+3: side-by-side diff (before | after) in one scroll view so rows line up

enum HunkKind { case unstaged, staged, readOnly }

struct DiffView: View {
    @EnvironmentObject var model: RepoModel

    private var tabs: [FileTab] {
        guard model.isWorking else {
            return model.commitChanges.map { FileTab(path: $0.path, badge: lineStats($0)) }
        }
        var order: [String] = []
        for p in model.unstaged.map(\.path) + model.staged.map(\.path) + model.untracked where !order.contains(p) {
            order.append(p)
        }
        return order.map { p in
            var b: [String] = []
            if model.untracked.contains(p) { b.append("?") }
            if model.unstaged.contains(where: { $0.path == p }) { b.append("M") }
            if model.staged.contains(where: { $0.path == p }) { b.append("S") }
            return FileTab(path: p, badge: b.joined(separator: " "))
        }
    }

    var body: some View {
        let tabs = self.tabs
        let paths = tabs.map(\.path)
        let current = model.selectedFile.flatMap { paths.contains($0) ? $0 : nil } ?? paths.first
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(model.baseTitle).font(.headline).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8)
                Divider()
                Text(model.changesTitle).font(.headline).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8)
            }
            .frame(height: 38)
            Divider()
            HStack(alignment: .top, spacing: 0) {
                Group {
                    if model.baseInfo.isEmpty { Color.clear } else { CommitInfoView(lines: model.baseInfo) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                Divider()
                Group {
                    if model.isWorking { CommitBox() } else { CommitInfoView(lines: model.commitInfo) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            if let current {
                TabBar(tabs: tabs, current: current) { model.selectedFile = $0 }
                Divider()
                ScrollView {
                    // Every diff row is its own lazy item, so only rows on screen are built.
                    LazyVStack(alignment: .leading, spacing: 0) {
                        FilePath(path: current)
                        if model.isWorking { workingContent(current) } else { commitContent(current) }
                    }
                    .padding(8)
                }
            } else {
                ContentUnavailableView(model.isWorking ? "No uncommitted changes" : "No file changes",
                                       systemImage: model.isWorking ? "checkmark.circle" : "doc")
                    .frame(maxHeight: .infinity)
            }
        }
    }

    /// Selected +/- line indices per hunk; click lines (either side) to act on just those.
    @State private var lineSelection: [UUID: Set<Int>] = [:]

    private func selection(_ id: UUID) -> Binding<Set<Int>> {
        Binding(get: { lineSelection[id] ?? [] }, set: { lineSelection[id] = $0 })
    }

    private func hunkRows(_ hunks: [Hunk], _ kind: HunkKind) -> some View {
        ForEach(hunks) { hunk in
            HunkHeader(hunk: hunk, kind: kind, selected: selection(hunk.id))
                .padding(.top, 10)
            ForEach(Array(zip(hunk.rowIDs, hunk.rows)), id: \.0) { _, row in
                SplitRowView(hunk: hunk, row: row, kind: kind, selected: selection(hunk.id))
            }
        }
    }

    @ViewBuilder
    private func commitContent(_ path: String) -> some View {
        if let f = model.commitChanges.first(where: { $0.path == path }) {
            hunkRows(f.hunks, .readOnly)
        }
    }

    @ViewBuilder
    private func workingContent(_ path: String) -> some View {
        if model.untracked.contains(path) {
            HStack {
                SectionTitle(text: "Untracked")
                Spacer()
                Button("Trash", role: .destructive) { model.trashUntracked(path) }
                Button("Ignore") { model.ignore(path) }
                    .help("Add /\(path) to .gitignore")
                Button("Stage") { model.stageFile(path) }
            }
        }
        if let f = model.unstaged.first(where: { $0.path == path }) {
            HStack {
                SectionTitle(text: "Unstaged · \(f.hunks.count) hunks")
                Spacer()
                Button("Reject File", role: .destructive) { model.discardFile(path) }
                Button("Accept File") { model.stageFile(path) }
            }
            hunkRows(f.hunks, .unstaged)
        }
        if let f = model.staged.first(where: { $0.path == path }) {
            HStack {
                SectionTitle(text: "Staged · \(f.hunks.count) hunks")
                Spacer()
                Button("Unstage File") { model.unstageFile(path) }
            }
            hunkRows(f.hunks, .staged)
        }
    }
}

// MARK: - File tabs

struct FileTab: Identifiable {
    let path: String
    let badge: String
    var id: String { path }
}

struct TabBar: View {
    let tabs: [FileTab]
    let current: String?
    let select: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(tabs) { t in
                    let on = t.path == current
                    Button { select(t.path) } label: {
                        HStack(spacing: 5) {
                            Text((t.path as NSString).lastPathComponent).lineLimit(1)
                            if !t.badge.isEmpty {
                                Text(t.badge).font(.caption2.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(on ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(t.path)
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
        }
    }
}

private func lineStats(_ f: FileDiff) -> String {
    let lines = f.hunks.flatMap(\.lines)
    return "+\(lines.filter { $0.hasPrefix("+") }.count) −\(lines.filter { $0.hasPrefix("-") }.count)"
}

struct FilePath: View {
    let path: String
    var body: some View {
        Text(path).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
            .textSelection(.enabled)
    }
}

/// Fixed-height commit header: metadata line + message collapsed to two lines; "More" expands
/// into a fixed-height scrollable box.
struct CommitInfoView: View {
    let lines: [String]
    @State private var expanded = false

    var body: some View {
        let meta = lines.first ?? ""
        let message = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(meta).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    .textSelection(.enabled)
                Spacer()
                if message.contains("\n") || message.count > 120 {
                    Button(expanded ? "Less" : "More") { expanded.toggle() }
                        .buttonStyle(.link).font(.caption)
                }
            }
            if expanded {
                ScrollView {
                    Text(message).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                .frame(height: 140)
            } else {
                Text(message).lineLimit(2).truncationMode(.tail)
                    .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36, alignment: .topLeading)
            }
        }
        .padding(8)
    }
}

struct CommitBox: View {
    @EnvironmentObject var model: RepoModel

    private var canCommit: Bool {
        !model.staged.isEmpty && !model.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            // A multi-line TextField (not TextEditor): TextEditor's scroll view paints over the
            // headers in the title-bar strip on macOS 26.
            TextField("Commit message", text: $model.commitMessage, axis: .vertical)
                .font(.system(.body, design: .monospaced))
                .lineLimit(3, reservesSpace: true)
                .textFieldStyle(.plain)
                .padding(6)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
            Button("Commit \(model.staged.count) staged file\(model.staged.count == 1 ? "" : "s")") { model.commit() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canCommit)
        }
        .padding(8)
    }
}

struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text).font(.headline).padding(.top, 6)
    }
}

struct PaneHeader: View {
    let title: String
    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.headline).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            Divider()
        }
    }
}

/// A hunk's header bar: range plus Accept / Reject / Unstage (for the hunk, or selected lines).
struct HunkHeader: View {
    @EnvironmentObject var model: RepoModel
    let hunk: Hunk
    let kind: HunkKind
    @Binding var selected: Set<Int>

    private var unit: String { selected.isEmpty ? "Hunk" : "Lines" }

    var body: some View {
        HStack {
            Text(hunk.header).font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            switch kind {
            case .unstaged:
                Button("Reject \(unit)", role: .destructive) { model.perform(.reject, hunk, lines: selected) }
                    .help("Discard from the working tree")
                Button("Accept \(unit)") { model.perform(.accept, hunk, lines: selected) }
                    .buttonStyle(.borderedProminent)
                    .help("Stage")
            case .staged:
                Button("Unstage \(unit)") { model.perform(.unstage, hunk, lines: selected) }
            case .readOnly:
                EmptyView()
            }
        }
        .padding(6)
        .background(.quaternary, in: UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6))
    }
}

/// One aligned row of a hunk: old line on the left, new line on the right.
struct SplitRowView: View {
    let hunk: Hunk
    let row: SplitRow
    let kind: HunkKind
    @Binding var selected: Set<Int>

    var body: some View {
        HStack(spacing: 0) {
            cell(row.old, oldSide: true)
            Divider()
            cell(row.new, oldSide: false)
        }
        .fixedSize(horizontal: false, vertical: true)   // both cells take the taller height
        .overlay(alignment: .leading) { Rectangle().fill(.separator).frame(width: 1) }
        .overlay(alignment: .trailing) { Rectangle().fill(.separator).frame(width: 1) }
    }

    @ViewBuilder
    private func cell(_ index: Int?, oldSide: Bool) -> some View {
        if let i = index {
            let line = hunk.lines[i]
            let selectable = kind != .readOnly && (line.hasPrefix("+") || line.hasPrefix("-"))
            DiffLine(line: line, annot: hunk.annots[i], oldSide: oldSide,
                     isSelected: selectable && selected.contains(i), textSelectable: kind == .readOnly)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard selectable else { return }
                    if selected.contains(i) { selected.remove(i) } else { selected.insert(i) }
                }
        } else {
            Color.primary.opacity(0.04).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// One side of a split row: a single line-number gutter and the text without its +/-/space prefix.
struct DiffLine: View {
    let line: String
    var annot = LineAnnot()
    var oldSide = true
    var isSelected = false
    var textSelectable = true
    @AppStorage(Prefs.wrapLines) private var wrap = true

    var body: some View {
        let text = HStack(alignment: .top, spacing: 0) {
            Text((oldSide ? annot.old : annot.new).map(String.init) ?? "")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 40, alignment: .trailing)
                .padding(.trailing, 6)
                .padding(.top, 2)
            Text(styled)
                .font(.system(.body, design: .monospaced))
                .lineLimit(wrap ? nil : 1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(isSelected ? Color.accentColor.opacity(0.35) : bg)
        .overlay(alignment: .leading) {
            if isSelected { Rectangle().fill(Color.accentColor).frame(width: 3) }
        }
        if textSelectable { text.textSelection(.enabled) } else { text }
    }

    /// Lines longer than this are cut for display (minified files can have 300k-char lines).
    static let maxShown = 1000

    /// Text without the diff prefix; changed words (ranges include the prefix, so shift by 1) emphasized.
    private var styled: AttributedString {
        let full = line.dropFirst()
        let body = full.count > Self.maxShown
            ? String(full.prefix(Self.maxShown)) + " … (\(full.count - Self.maxShown) more characters)"
            : String(full)
        var a = AttributedString(body.isEmpty ? " " : body)
        let count = min(body.count, Self.maxShown)
        for r in annot.emph where r.lowerBound >= 1 && r.upperBound - 1 <= count {
            let lo = a.index(a.startIndex, offsetByCharacters: r.lowerBound - 1)
            let hi = a.index(a.startIndex, offsetByCharacters: r.upperBound - 1)
            a[lo..<hi].backgroundColor = (isAdd ? Color.green : .red).opacity(0.45)
        }
        return a
    }

    private var isAdd: Bool { line.hasPrefix("+") && !line.hasPrefix("+++") }
    private var isDel: Bool { line.hasPrefix("-") && !line.hasPrefix("---") }
    private var bg: Color { isAdd ? .green.opacity(0.15) : isDel ? .red.opacity(0.15) : .clear }
}
