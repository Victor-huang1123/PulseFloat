import simd

/// 繞線格點：x、y 是軌道編號，layer 0...3 是金屬層，-1 是元件接腳（矽面）。
struct ChipNode: Equatable {
    var x: Int
    var y: Int
    var layer: Int

    init(_ x: Int, _ y: Int, _ layer: Int) { self.x = x; self.y = y; self.layer = layer }
}

/// 一條訊號線的完整路徑：相鄰兩點只差一個軸（x、y 或換層），換層的地方就是 via。
struct ChipRoute {
    var net: Int
    /// 可重繞的線的第幾個候選；一般的線為 -1。
    var alternative = -1
    var path: [ChipNode]
}

/// 四層的繞線格。偶數層只走水平、奇數層只走垂直；同一層的一格只能屬於一條線。
struct ChipGrid {
    static let width = 161, height = 67, layers = 4
    static let blocked: Int32 = -1
    /// 巨集佔住下兩層；接腳的 via 可以從巨集表面接上來。
    static let macro: Int32 = -2

    private(set) var owner = [Int32](repeating: 0, count: width * height * layers)

    static func contains(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < width && y < height }
    static func index(_ x: Int, _ y: Int, _ layer: Int) -> Int { (layer * height + y) * width + x }

    mutating func block(x: ClosedRange<Int>, y: ClosedRange<Int>, layers: ClosedRange<Int>, as value: Int32 = blocked) {
        for layer in layers {
            for row in y {
                for column in x where Self.contains(column, row) { owner[Self.index(column, row, layer)] = value }
            }
        }
    }

    /// 走過路徑上的每一格；body 回傳 false 時提早結束。pin 表示這一格是接腳正上方的 via 堆疊。
    static func walk(_ path: [ChipNode], _ body: (_ node: ChipNode, _ pin: Bool) -> Bool) -> Bool {
        var i = 1
        while i < path.count {
            let from = path[i - 1], to = path[i]
            let step = ChipNode((to.x - from.x).signum(), (to.y - from.y).signum(), (to.layer - from.layer).signum())
            let pin = from.layer < 0 || to.layer < 0
            var node = from
            while true {
                if node.layer >= 0, !body(node, pin) { return false }
                if node == to { break }
                node = ChipNode(node.x + step.x, node.y + step.y, node.layer + step.layer)
            }
            i += 1
        }
        return true
    }

    func isFree(_ path: [ChipNode], net: Int) -> Bool {
        Self.walk(path) { node, pin in
            guard Self.contains(node.x, node.y) else { return false }
            let value = owner[Self.index(node.x, node.y, node.layer)]
            return value == 0 || value == Int32(net) || (pin && value == Self.macro)
        }
    }

    mutating func claim(_ path: [ChipNode], net: Int) {
        _ = Self.walk(path) { node, _ in
            owner[Self.index(node.x, node.y, node.layer)] = Int32(net)
            return true
        }
    }

    // MARK: 樣式繞線

    /// 依序嘗試 L 形與 Z 形（h 是水平層，h + 1 是垂直層），回傳第一條合法的路徑。
    func pattern(from a: ChipNode, to b: ChipNode, horizontal h: Int, net: Int) -> [ChipNode]? {
        let v = h + 1
        func clean(_ nodes: [ChipNode]) -> [ChipNode] {
            var made: [ChipNode] = []
            for node in nodes where made.last != node { made.append(node) }
            return made
        }
        func bent(x: Int) -> [ChipNode] {
            clean([a, ChipNode(a.x, a.y, h), ChipNode(x, a.y, h), ChipNode(x, a.y, v), ChipNode(x, b.y, v), ChipNode(x, b.y, h), ChipNode(b.x, b.y, h), b])
        }
        func bent(y: Int) -> [ChipNode] {
            clean([a, ChipNode(a.x, a.y, v), ChipNode(a.x, y, v), ChipNode(a.x, y, h), ChipNode(b.x, y, h), ChipNode(b.x, y, v), ChipNode(b.x, b.y, v), b])
        }
        if a.x == b.x || a.y == b.y {
            let layer = a.y == b.y ? h : v
            let straight = [a, ChipNode(a.x, a.y, layer), ChipNode(b.x, b.y, layer), b]
            return isFree(straight, net: net) ? straight : nil
        }
        let corner = [a, ChipNode(a.x, a.y, h), ChipNode(b.x, a.y, h), ChipNode(b.x, a.y, v), ChipNode(b.x, b.y, v), b]
        if isFree(corner, net: net) { return corner }
        let other = [a, ChipNode(a.x, a.y, v), ChipNode(a.x, b.y, v), ChipNode(a.x, b.y, h), ChipNode(b.x, b.y, h), b]
        if isFree(other, net: net) { return other }
        var offset = 1
        while offset < 6 {
            for x in [(a.x + b.x) / 2 + offset, (a.x + b.x) / 2 - offset] where x > min(a.x, b.x) && x < max(a.x, b.x) {
                let path = bent(x: x)
                if isFree(path, net: net) { return path }
            }
            for y in [(a.y + b.y) / 2 + offset, (a.y + b.y) / 2 - offset] where y > min(a.y, b.y) && y < max(a.y, b.y) {
                let path = bent(y: y)
                if isFree(path, net: net) { return path }
            }
            offset += 1
        }
        return nil
    }

    // MARK: 迷宮搜尋

    /// 廣度優先搜尋的結果：路徑，以及範圍內每一格第幾步被波前碰到（`unreached` 表示沒有）。
    struct Search {
        static let unreached: UInt16 = .max
        var path: [ChipNode]
        var x: Int, y: Int, width: Int, height: Int
        var distance: [UInt16]
        var reach: Int
    }

    /// 在 h／h + 1 兩層上找最短路徑（走一格與換一層都算一步，所以轉彎最少）。找到終點就停止擴張。
    func search(from a: ChipNode, to b: ChipNode, horizontal h: Int, margin: Int, net: Int) -> Search? {
        let x0 = max(0, min(a.x, b.x) - margin), x1 = min(Self.width - 1, max(a.x, b.x) + margin)
        let y0 = max(0, min(a.y, b.y) - margin), y1 = min(Self.height - 1, max(a.y, b.y) + margin)
        let w = x1 - x0 + 1, n = y1 - y0 + 1
        var steps = [UInt16](repeating: Search.unreached, count: w * n * 2)
        func slot(_ x: Int, _ y: Int, _ side: Int) -> Int { (side * n + y - y0) * w + x - x0 }
        func open(_ x: Int, _ y: Int, _ side: Int) -> Bool {
            guard x >= x0, x <= x1, y >= y0, y <= y1 else { return false }
            return owner[Self.index(x, y, h + side)] == 0
        }
        guard open(a.x, a.y, 0), open(b.x, b.y, 0), isFree([a, ChipNode(a.x, a.y, h)], net: net), isFree([b, ChipNode(b.x, b.y, h)], net: net) else { return nil }
        var queue = [slot(a.x, a.y, 0)], cursor = 0
        steps[queue[0]] = 0
        let goal = slot(b.x, b.y, 0)
        while cursor < queue.count, steps[goal] == Search.unreached {
            let at = queue[cursor], side = at / (w * n), y = (at / w) % n + y0, x = at % w + x0
            cursor += 1
            let next = side == 0 ? [(x - 1, y, 0), (x + 1, y, 0), (x, y, 1)] : [(x, y - 1, 1), (x, y + 1, 1), (x, y, 0)]
            for (nx, ny, ns) in next where open(nx, ny, ns) && steps[slot(nx, ny, ns)] == Search.unreached {
                steps[slot(nx, ny, ns)] = steps[at] + 1
                queue.append(slot(nx, ny, ns))
            }
        }
        guard steps[goal] != Search.unreached else { return nil }

        // 由終點沿著遞減的步數走回起點；優先直走。
        var x = b.x, y = b.y, side = 0, heading = 0
        var nodes = [b, ChipNode(b.x, b.y, h)]
        while steps[slot(x, y, side)] > 0 {
            let want = steps[slot(x, y, side)] - 1
            var options = side == 0 ? [(-1, 0), (1, 0)] : [(0, -1), (0, 1)]
            if heading > 0 { options.reverse() }
            var moved = false
            for (dx, dy) in options where !moved && x + dx >= x0 && x + dx <= x1 && y + dy >= y0 && y + dy <= y1 && steps[slot(x + dx, y + dy, side)] == want {
                x += dx; y += dy; heading = dx + dy; moved = true
            }
            if !moved { side = 1 - side; heading = 0 }
            nodes.append(ChipNode(x, y, h + side))
        }
        nodes.append(a)
        nodes.reverse()
        var path: [ChipNode] = []
        for node in nodes {
            // 同方向的連續格子合併成一段。
            if path.count > 1 {
                let p = path[path.count - 2], q = path[path.count - 1]
                if (q.x - p.x).signum() == (node.x - q.x).signum(), (q.y - p.y).signum() == (node.y - q.y).signum(), (q.layer - p.layer).signum() == (node.layer - q.layer).signum() {
                    path[path.count - 1] = node
                    continue
                }
            }
            path.append(node)
        }
        var distance = [UInt16](repeating: Search.unreached, count: w * n)
        var i = 0
        while i < w * n {
            distance[i] = min(steps[i], steps[i + w * n])
            i += 1
        }
        return Search(path: path, x: x0, y: y0, width: w, height: n, distance: distance, reach: Int(steps[goal]))
    }
}
