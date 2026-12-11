import SwiftUI
import StorageCore

struct Segment {
    /// nil for the "Other" slice that gathers everything too small to draw.
    let node: Node?
    let count: Int
    let size: Int64
    let ring: Int
    let start: Double   // radians, clockwise from 12 o'clock
    let end: Double
    let color: Int
    /// Files and "Other" slices have nothing further out, so they reach to the rim.
    var toRim: Bool { node.map { !$0.isDirectory } ?? true }
    var lastRing: Int { toRim ? SunburstLayout.rings - 1 : ring }

    var title: String { node?.name ?? "Other" }
    var detail: String { count == 0 ? "Other: small files" : "Other: \(count) smaller folders and files" }
}

/// Colour of the innermost group of small items; deeper groups keep their branch's colour.
let otherColor = 7

/// No red, orange or green here: those mean safety ratings in the list.
let chartHues: [Double] = [0.60, 0.77, 0.50, 0.90, 0.68, 0.55, 0.84, 0.64]

func chartColor(_ index: Int, ring: Int = 0, hovered: Bool = false) -> Color {
    Color(hue: chartHues[index % chartHues.count], saturation: 0.62 - Double(ring) * 0.13 + (hovered ? 0.2 : 0),
          brightness: hovered ? 1 : 0.82 + Double(ring) * 0.05)
}

struct SunburstLayout {
    static let rings = 3
    /// Slices thinner than this (about 5 degrees) are gathered together.
    static let minimum = 0.09
    var segments: [Segment] = []

    init(root: Node) { add(root, ring: 0, start: 0, end: 2 * .pi, color: nil) }

    private mutating func add(_ node: Node, ring: Int, start: Double, end: Double, color: Int?) {
        guard ring < Self.rings, node.size > 0 else { return }
        var angle = start
        var drawn: Int64 = 0
        var count = 0
        for (i, child) in node.children.sorted(by: { $0.size > $1.size }).enumerated() {
            let sweep = (end - start) * Double(child.size) / Double(node.size)
            guard sweep >= Self.minimum else { count += 1; continue }
            drawn += child.size
            let c = color ?? i
            segments.append(Segment(node: child, count: 1, size: child.size, ring: ring, start: angle, end: angle + sweep, color: c))
            add(child, ring: ring + 1, start: angle, end: angle + sweep, color: c)
            angle += sweep
        }
        // Everything not drawn on its own is grouped as "Other", so every ring adds up to the total.
        if end - angle > 0.002 {
            segments.append(Segment(node: nil, count: count, size: max(0, node.size - drawn), ring: ring,
                                    start: angle, end: end, color: color ?? otherColor))
        }
    }
}

struct Sunburst: View {
    @EnvironmentObject var model: Model
    let root: Node

    var body: some View {
        GeometryReader { g in
            let layout = SunburstLayout(root: root)
            let center = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
            let radius = min(g.size.width, g.size.height) / 2 - 4
            let hole = radius * 0.30
            // The inner ring is the widest, since it carries the main labels.
            let edges = [hole, hole + (radius - hole) * 0.50, hole + (radius - hole) * 0.78, radius]

            Canvas { context, _ in
                for s in layout.segments {
                    var path = Path()
                    path.addArc(center: center, radius: edges[s.lastRing + 1], startAngle: .radians(s.start - .pi / 2),
                                endAngle: .radians(s.end - .pi / 2), clockwise: false)
                    path.addArc(center: center, radius: edges[s.ring], startAngle: .radians(s.end - .pi / 2),
                                endAngle: .radians(s.start - .pi / 2), clockwise: true)
                    path.closeSubpath()
                    let hovered = s.node.map { model.hovered === $0 } ?? false
                    let overGroup = s.node == nil && model.hoveredOther?.detail == s.detail && model.hoveredOther?.size == s.size
                    context.fill(path, with: .color(chartColor(s.color, ring: s.ring, hovered: hovered || overGroup)))
                    context.stroke(path, with: .color(Color(nsColor: .windowBackgroundColor)), lineWidth: 2)
                }
                // Names on the slices that have room for them, in every ring.
                for s in layout.segments {
                    let middle = (s.start + s.end) / 2
                    let outer = edges[s.lastRing + 1], inner = edges[s.ring]
                    let r = (inner + outer) / 2
                    let arc = (s.end - s.start) * r, depth = outer - inner
                    let point = CGPoint(x: center.x + sin(middle) * r, y: center.y - cos(middle) * r)
                    let characters = min(18, max(4, Int(max(arc, depth) / 7)))
                    let name = s.title.count > characters ? String(s.title.prefix(characters - 1)) + "…" : s.title
                    let label = context.resolve(Text("\(name)\n\(formatBytes(s.size))")
                        .font(.system(size: 11, weight: .semibold)).foregroundColor(.black))
                    // Draw it only if all four corners of the text lie inside the slice.
                    let size = label.measure(in: CGSize(width: 200, height: 60))
                    let fits = [(-1.0, -1.0), (-1, 1), (1, -1), (1, 1)].allSatisfy { sx, sy in
                        let dx = point.x + sx * size.width / 2 - center.x, dy = point.y + sy * size.height / 2 - center.y
                        let distance = hypot(dx, dy)
                        var angle = atan2(dx, -dy)
                        if angle < 0 { angle += 2 * .pi }
                        let whole = s.end - s.start > 2 * .pi - 0.01
                        return distance >= inner && distance <= outer && (whole || (angle >= s.start && angle <= s.end))
                    }
                    if fits { context.draw(label, at: point) }
                }
            }
            .overlay {
                let shown = model.hovered ?? root
                VStack(spacing: 2) {
                    Text(model.hoveredOther?.detail ?? (shown === model.result?.root ? "Scanned" : shown.name)).font(.callout)
                        .lineLimit(2).multilineTextAlignment(.center).truncationMode(.middle)
                    Text(formatBytes(model.hoveredOther?.size ?? shown.size)).font(.title3).bold()
                    if root.parent != nil, model.hovered == nil, model.hoveredOther == nil {
                        Text("click to go up").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(width: hole * 1.7)
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                var segment: Segment?
                if case .active(let p) = phase { segment = hit(p, layout, center, edges) }
                model.hovered = segment?.node
                model.hoveredOther = segment?.node == nil ? segment : nil
            }
            .gesture(SpatialTapGesture().onEnded { tap in
                if hypot(tap.location.x - center.x, tap.location.y - center.y) < hole {
                    if let parent = root.parent { model.current = parent }
                } else if let node = hit(tap.location, layout, center, edges)?.node, node.isDirectory {
                    model.current = node
                }
                model.hovered = nil
                model.hoveredOther = nil
            })
        }
    }

    private func hit(_ p: CGPoint, _ layout: SunburstLayout, _ center: CGPoint, _ edges: [CGFloat]) -> Segment? {
        let dx = Double(p.x - center.x), dy = Double(p.y - center.y)
        let distance = CGFloat(hypot(dx, dy))
        guard let ring = (0..<SunburstLayout.rings).first(where: { distance >= edges[$0] && distance < edges[$0 + 1] })
        else { return nil }
        var angle = atan2(dx, -dy)
        if angle < 0 { angle += 2 * .pi }
        return layout.segments.first { $0.ring <= ring && ring <= $0.lastRing && angle >= $0.start && angle < $0.end }
    }
}

struct ExplorerView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        if let node = model.current {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Button {
                        if let parent = node.parent { model.current = parent }
                    } label: { Image(systemName: "chevron.up") }
                    .disabled(node.parent == nil)
                    Text(Rulebook.logical(node.path)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    Text(formatBytes(node.size)).bold()
                }.padding(10)
                HSplitView {
                    Sunburst(root: node).padding(10).frame(minWidth: 320)
                    List {
                        let layout = SunburstLayout(root: node)
                        ForEach(node.children.sorted { $0.size > $1.size }) { child in
                            HStack {
                                NodeRow(node: child, tint: layout.segments.first { $0.node === child }
                                    .map { chartColor($0.color) } ?? chartColor(otherColor))
                                Button { model.current = child } label: { Image(systemName: "chevron.right") }
                                    .buttonStyle(.borderless)
                                    .opacity(child.isDirectory ? 1 : 0)
                                    .disabled(!child.isDirectory)
                            }
                        }
                        if node.looseSize > 0 {
                            Text("Smaller files and folders: \(formatBytes(node.looseSize))").foregroundStyle(.secondary)
                        }
                    }
                    .frame(minWidth: 340)
                }
            }
        }
    }
}
