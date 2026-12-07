import SwiftUI

/// Lane layout for one history row.
struct GraphRow {
    var col: Int            // lane of this row's node
    var through: [Int]      // lanes passing straight through (top to bottom)
    var incoming: [Int]     // lanes ending at this node (from the top)
    var outgoing: [Int]     // lanes leaving this node (to the bottom), one per parent
    var width: Int          // lanes in use around this row
    var dashed: Set<Int> = []   // through/incoming lanes drawn dashed (uncommitted changes → HEAD)
    var dashedOut = false       // outgoing drawn dashed (only the uncommitted-changes row)

    /// The "Uncommitted changes" row: a node in lane 0 with a dashed line down to HEAD.
    static func working(linkedToHead: Bool) -> GraphRow {
        GraphRow(col: 0, through: [], incoming: [], outgoing: linkedToHead ? [0] : [], width: 1, dashedOut: true)
    }
}

/// Classic lane assignment: each lane "waits" for a commit hash. Lanes are reused, never shifted,
/// so straight lines stay straight. Lane 0 starts out waiting for HEAD, so the checked-out
/// line sits under the uncommitted-changes row and is joined to it by a dashed segment.
func layoutGraph(_ commits: [Commit], head: String?) -> [GraphRow] {
    let head = head.flatMap { h in commits.contains { $0.id == h } ? h : nil }
    var lanes: [String?] = head.map { [$0] } ?? []
    var dashedLane: Int? = head == nil ? nil : 0
    var rows: [GraphRow] = []
    func freeSlot(excluding: Int) -> Int {
        if let i = lanes.indices.first(where: { lanes[$0] == nil && $0 != excluding }) { return i }
        lanes.append(nil); return lanes.count - 1
    }
    for c in commits {
        let incoming = lanes.indices.filter { lanes[$0] == c.id }
        let col = incoming.first ?? freeSlot(excluding: -1)
        let through = lanes.indices.filter { lanes[$0] != nil && lanes[$0] != c.id }
        var dashed = Set<Int>()
        if let d = dashedLane, through.contains(d) || incoming.contains(d) { dashed.insert(d) }
        if c.id == head { dashedLane = nil }
        for i in incoming { lanes[i] = nil }

        var outgoing: [Int] = []
        for (k, p) in c.parents.enumerated() {
            if k == 0, let existing = lanes.firstIndex(where: { $0 == p }), existing > col {
                // A side lane already waits for our first parent: keep ours straight too; both
                // lanes then meet at the parent's node (like `git log --graph`).
                lanes[col] = p
                outgoing.append(col)
            } else if let existing = lanes.firstIndex(where: { $0 == p }) {
                outgoing.append(existing)               // join a lane already waiting for p
            } else {
                let slot = k == 0 ? col : freeSlot(excluding: col)
                lanes[slot] = p
                outgoing.append(slot)
            }
        }
        while let last = lanes.last, last == nil { lanes.removeLast() }
        let width = ([col] + through + incoming + outgoing).max().map { $0 + 1 } ?? 1
        rows.append(GraphRow(col: col, through: through, incoming: incoming, outgoing: outgoing,
                             width: width, dashed: dashed))
    }
    return rows
}

let laneColors: [Color] = [.blue, .purple, .orange, .green, .pink, .teal, .red, .indigo, .brown, .mint]

func laneColor(_ lane: Int) -> Color { laneColors[lane % laneColors.count] }

struct GraphCell: View {
    let row: GraphRow
    static let laneWidth: CGFloat = 14
    static let maxLanes = 8

    var body: some View {
        Canvas { ctx, size in
            let w = Self.laneWidth, mid = size.height / 2
            func x(_ lane: Int) -> CGFloat { CGFloat(lane) * w + w / 2 }
            func stroke(_ path: Path, _ lane: Int, dashed: Bool = false) {
                ctx.stroke(path, with: .color(laneColor(lane).opacity(dashed ? 0.6 : 1)),
                           style: StrokeStyle(lineWidth: dashed ? 1.5 : 2, lineCap: .round,
                                              dash: dashed ? [3, 3] : []))
            }
            for i in row.through {
                stroke(Path { $0.move(to: .init(x: x(i), y: 0)); $0.addLine(to: .init(x: x(i), y: size.height)) }, i,
                       dashed: row.dashed.contains(i))
            }
            for i in row.incoming {
                stroke(Path { $0.move(to: .init(x: x(i), y: 0))
                              $0.addQuadCurve(to: .init(x: x(row.col), y: mid), control: .init(x: x(i), y: mid)) }, i,
                       dashed: row.dashed.contains(i))
            }
            for i in row.outgoing {
                stroke(Path { $0.move(to: .init(x: x(row.col), y: mid))
                              $0.addQuadCurve(to: .init(x: x(i), y: size.height), control: .init(x: x(i), y: mid)) }, i,
                       dashed: row.dashedOut)
            }
            // Rounded-square node.
            let s: CGFloat = 10
            let node = Path(roundedRect: CGRect(x: x(row.col) - s / 2, y: mid - s / 2, width: s, height: s),
                            cornerRadius: 2.5)
            ctx.fill(node, with: .color(laneColor(row.col)))
        }
        .frame(width: CGFloat(row.width) * Self.laneWidth)
    }
}
