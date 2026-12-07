import Foundation

struct GitError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// The real git binary. `/usr/bin/git` is only a shim that looks up the developer tools on
/// every call (~60 ms extra per command), so resolve the real path once.
let gitExecutable: URL = {
    let fm = FileManager.default
    for path in ["/opt/homebrew/bin/git", "/usr/local/bin/git"] where fm.isExecutableFile(atPath: path) {
        return URL(fileURLWithPath: path)
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    p.arguments = ["--find", "git"]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    if (try? p.run()) != nil {
        let path = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        p.waitUntilExit()
        if p.terminationStatus == 0, fm.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
    }
    return URL(fileURLWithPath: "/usr/bin/git")
}()

/// Runs `git -C <repo> <args>` and returns stdout.
func runGit(_ repo: URL, _ args: [String], input: String? = nil) throws -> String {
    let p = Process()
    p.executableURL = gitExecutable
    p.arguments = ["-C", repo.path] + args
    let out = Pipe(), err = Pipe(), inp = Pipe()
    p.standardOutput = out
    p.standardError = err
    p.standardInput = inp
    // Signal on exit instead of `waitUntilExit()`, which polls the run loop (~50 ms steps).
    let exited = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in exited.signal() }
    try p.run()
    if let input { inp.fileHandleForWriting.write(Data(input.utf8)) }
    try inp.fileHandleForWriting.close()
    // Drain stderr concurrently so a chatty command can't fill its pipe and stall.
    var errData = Data()
    let errDone = DispatchSemaphore(value: 0)
    DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); errDone.signal() }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    errDone.wait()
    exited.wait()
    guard p.terminationStatus == 0 else {
        throw GitError(message: String(decoding: errData, as: UTF8.self))
    }
    return String(decoding: data, as: UTF8.self)
}

func splitLines(_ s: String) -> [String] {
    var lines = s.components(separatedBy: "\n")
    if lines.last == "" { lines.removeLast() }
    return lines
}

struct Commit: Identifiable, Hashable {
    let id: String      // full hash
    let short: String
    let subject: String
    let author: String
    let date: String
    var parents: [String] = []
    var refs: [String] = []     // e.g. "HEAD -> main", "origin/main", "tag: v1"
}

struct Hunk: Identifiable {
    let id = UUID()
    let fileHeader: [String]
    let header: String
    let lines: [String]
    let annots: [LineAnnot]
    let rows: [SplitRow]
    /// Row identities unique across all hunks (lazy lists need globally unique ids).
    var rowIDs: [String] { rows.indices.map { "\(id)#\($0)" } }

    init(fileHeader: [String], header: String, lines: [String]) {
        self.fileHeader = fileHeader; self.header = header; self.lines = lines
        self.annots = annotate(lines, header: header)
        self.rows = splitRows(lines)
    }

    /// A standalone patch (file header + this hunk) usable with `git apply`.
    var patch: String { (fileHeader + [header] + lines).joined(separator: "\n") + "\n" }

    /// Patch containing only the selected +/- lines (indices into `lines`); apply with `--recount`.
    /// Forward (stage): unselected "-" become context, unselected "+" are dropped.
    /// Reverse (discard/unstage, applied with -R): unselected "+" become context, unselected "-" are dropped.
    func partialPatch(_ selected: Set<Int>, reverse: Bool) -> String {
        var out: [String] = []
        var keptPrev = false
        for (i, l) in lines.enumerated() {
            let ctx = " " + l.dropFirst()
            switch l.first {
            case "+": keptPrev = selected.contains(i) || reverse
                if keptPrev { out.append(selected.contains(i) ? l : ctx) }
            case "-": keptPrev = selected.contains(i) || !reverse
                if keptPrev { out.append(selected.contains(i) ? l : ctx) }
            case "\\": if keptPrev { out.append(l) }   // "\ No newline at end of file"
            default: keptPrev = true; out.append(l)
            }
        }
        return (fileHeader + [header] + out).joined(separator: "\n") + "\n"
    }
}

struct FileDiff: Identifiable {
    var id: String { path }
    let path: String
    let hunks: [Hunk]
}

/// Parses unified diff output from `git diff` into files and hunks.
func parseDiff(_ text: String) -> [FileDiff] {
    var files: [FileDiff] = []
    var path = ""
    var header: [String] = []
    var hunks: [Hunk] = []
    var hunkHeader: String?
    var hunkLines: [String] = []

    func flushHunk() {
        guard let h = hunkHeader else { return }
        hunks.append(Hunk(fileHeader: header, header: h, lines: hunkLines))
        hunkHeader = nil
        hunkLines = []
    }
    func flushFile() {
        flushHunk()
        if !path.isEmpty && !hunks.isEmpty { files.append(FileDiff(path: path, hunks: hunks)) }
        header = []; hunks = []; path = ""
    }

    for line in splitLines(text) {
        if line.hasPrefix("diff --git ") {
            flushFile()
            header = [line]
            // "diff --git a/foo b/foo" -> "foo"
            if let r = line.range(of: " b/", options: .backwards) { path = String(line[r.upperBound...]) }
        } else if line.hasPrefix("@@") {
            flushHunk()
            hunkHeader = line
        } else if hunkHeader != nil {
            hunkLines.append(line)
        } else {
            header.append(line)
        }
    }
    flushFile()
    return files
}

// MARK: - Line numbers + word-level highlights

struct LineAnnot {
    var old: Int?
    var new: Int?
    /// Character-offset ranges within the line to emphasize (changed words).
    var emph: [Range<Int>] = []
}

/// Parses "@@ -a,b +c,d @@" into (a, c).
private func hunkStarts(_ header: String) -> (Int, Int)? {
    let parts = header.split(separator: " ")
    guard parts.count >= 3,
          let o = Int(parts[1].dropFirst().split(separator: ",")[0]),
          let n = Int(parts[2].dropFirst().split(separator: ",")[0]) else { return nil }
    return (o, n)
}

/// Annotates diff lines with old/new line numbers and changed-word ranges.
/// `header` is the hunk's "@@" line when `lines` are a single hunk's body;
/// otherwise "@@" lines inside `lines` (e.g. full `git show` output) are tracked.
func annotate(_ lines: [String], header: String? = nil) -> [LineAnnot] {
    var out = Array(repeating: LineAnnot(), count: lines.count)
    var o = 0, n = 0, inHunk = false
    if let header, let s = hunkStarts(header) { (o, n) = s; inHunk = true }
    var dels: [Int] = [], adds: [Int] = []

    func flushRun() {
        for (d, a) in zip(dels, adds) {
            let (ed, ea) = wordDiff(lines[d].dropFirst(), lines[a].dropFirst())
            out[d].emph = ed; out[a].emph = ea
        }
        dels = []; adds = []
    }

    for (i, line) in lines.enumerated() {
        if line.hasPrefix("@@") {
            flushRun()
            if let s = hunkStarts(line) { (o, n) = s; inHunk = true }
            continue
        }
        if line.hasPrefix("diff ") { flushRun(); inHunk = false }
        guard inHunk else { continue }
        switch line.first {
        case "-": if !adds.isEmpty { flushRun() }
            dels.append(i); out[i].old = o; o += 1
        case "+": adds.append(i); out[i].new = n; n += 1
        case " ": flushRun(); out[i].old = o; out[i].new = n; o += 1; n += 1
        case "\\": break
        default: flushRun(); inHunk = false
        }
    }
    flushRun()
    return out
}

/// Splits into word, whitespace-run and single-punctuation tokens.
private func tokenize(_ s: Substring) -> [Substring] {
    var tokens: [Substring] = []
    func kind(_ c: Character) -> Int { c.isLetter || c.isNumber || c == "_" ? 0 : c.isWhitespace ? 1 : 2 }
    var i = s.startIndex
    while i < s.endIndex {
        let k = kind(s[i])
        var j = s.index(after: i)
        if k != 2 { while j < s.endIndex && kind(s[j]) == k { j = s.index(after: j) } }
        tokens.append(s[i..<j]); i = j
    }
    return tokens
}

/// Token LCS; returns changed ranges (offset by 1 for the +/- prefix) for each side.
/// Returns no emphasis when the lines share too little to be worth highlighting.
private func wordDiff(_ a: Substring, _ b: Substring) -> ([Range<Int>], [Range<Int>]) {
    let ta = tokenize(a), tb = tokenize(b)
    guard ta.count * tb.count < 250_000 else { return ([], []) }
    var dp = Array(repeating: Array(repeating: 0, count: tb.count + 1), count: ta.count + 1)
    for i in stride(from: ta.count - 1, through: 0, by: -1) {
        for j in stride(from: tb.count - 1, through: 0, by: -1) {
            dp[i][j] = ta[i] == tb[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
        }
    }
    var ka = Array(repeating: false, count: ta.count), kb = Array(repeating: false, count: tb.count)
    var i = 0, j = 0
    while i < ta.count && j < tb.count {
        if ta[i] == tb[j] { ka[i] = true; kb[j] = true; i += 1; j += 1 }
        else if dp[i + 1][j] >= dp[i][j + 1] { i += 1 } else { j += 1 }
    }
    let common = zip(ta, ka).filter { $0.1 }.reduce(0) { $0 + $1.0.count }
    guard common * 2 >= min(a.count, b.count), common > 0 else { return ([], []) }

    func ranges(_ t: [Substring], _ keep: [Bool]) -> [Range<Int>] {
        var r: [Range<Int>] = [], pos = 1
        for (tok, k) in zip(t, keep) {
            let end = pos + tok.count
            if !k {
                if let last = r.last, last.upperBound == pos { r[r.count - 1] = last.lowerBound..<end }
                else { r.append(pos..<end) }
            }
            pos = end
        }
        return r
    }
    return (ranges(ta, ka), ranges(tb, kb))
}

// MARK: - Side-by-side rows

/// One aligned row: indices into a hunk's `lines` for the old (left) and new (right) side.
/// nil = filler (the other side has a line here, this one doesn't).
struct SplitRow {
    var old: Int?
    var new: Int?
}

/// Pairs a hunk's lines into aligned rows: context on both sides; within each change run,
/// the k-th "-" line sits next to the k-th "+" line (same pairing as the word highlights).
func splitRows(_ lines: [String]) -> [SplitRow] {
    var rows: [SplitRow] = []
    var dels: [Int] = [], adds: [Int] = []
    func flush() {
        for k in 0..<max(dels.count, adds.count) {
            rows.append(SplitRow(old: k < dels.count ? dels[k] : nil, new: k < adds.count ? adds[k] : nil))
        }
        dels = []; adds = []
    }
    for (i, l) in lines.enumerated() {
        switch l.first {
        case "-": if !adds.isEmpty { flush() }; dels.append(i)
        case "+": adds.append(i)
        case "\\": break
        default: flush(); rows.append(SplitRow(old: i, new: i))
        }
    }
    flush()
    return rows
}
