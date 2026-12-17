import Foundation

/// 行単位の差分ブロック。l/r は開始行、lc/rc は行数。
struct Chunk: Equatable {
    var l: Int
    var lc: Int
    var r: Int
    var rc: Int
    var equal: Bool
}

enum Differ {
    static func diff(_ a: [String], _ b: [String]) -> [Chunk] {
        var ids: [String: Int] = [:]
        func intern(_ s: String) -> Int {
            if let v = ids[s] { return v }
            let v = ids.count
            ids[s] = v
            return v
        }
        let A = a.map(intern), B = b.map(intern)
        let n = A.count, m = B.count

        var pre = 0
        while pre < n && pre < m && A[pre] == B[pre] { pre += 1 }
        var suf = 0
        while suf < n - pre && suf < m - pre && A[n - 1 - suf] == B[m - 1 - suf] { suf += 1 }

        var pairs: [(Int, Int)] = (0..<pre).map { ($0, $0) }
        let midA = Array(A[pre..<(n - suf)]), midB = Array(B[pre..<(m - suf)])
        pairs += myers(midA, midB).map { ($0.0 + pre, $0.1 + pre) }
        pairs += (0..<suf).map { (n - suf + $0, m - suf + $0) }
        return build(pairs, n, m)
    }

    private static func build(_ pairs: [(Int, Int)], _ n: Int, _ m: Int) -> [Chunk] {
        var out: [Chunk] = []
        func emit(_ c: Chunk) {
            if let last = out.last, last.equal, c.equal, last.l + last.lc == c.l, last.r + last.rc == c.r {
                out[out.count - 1].lc += c.lc
                out[out.count - 1].rc += c.rc
            } else {
                out.append(c)
            }
        }
        var ai = 0, bi = 0
        for (x, y) in pairs {
            if x > ai || y > bi { emit(Chunk(l: ai, lc: x - ai, r: bi, rc: y - bi, equal: false)) }
            emit(Chunk(l: x, lc: 1, r: y, rc: 1, equal: true))
            ai = x + 1; bi = y + 1
        }
        if ai < n || bi < m { emit(Chunk(l: ai, lc: n - ai, r: bi, rc: m - bi, equal: false)) }
        return out
    }

    /// Myers O(ND)。一致した (aIndex, bIndex) の組を昇順で返す。大きすぎる差分は諦めて [] を返す。
    private static func myers(_ a: [Int], _ b: [Int]) -> [(Int, Int)] {
        let n = a.count, m = b.count
        if n == 0 || m == 0 { return [] }
        let maxD = n + m
        let off = maxD + 1
        var v = [Int](repeating: 0, count: 2 * maxD + 3)
        var trace: [[Int]] = []

        outer: for d in 0...maxD {
            if d > 8000 || d * (n + m) > 200_000_000 { return [] }
            for k in stride(from: -d, through: d, by: 2) {
                var x: Int
                if k == -d || (k != d && v[off + k - 1] < v[off + k + 1]) {
                    x = v[off + k + 1]
                } else {
                    x = v[off + k - 1] + 1
                }
                var y = x - k
                while x < n && y < m && a[x] == b[y] { x += 1; y += 1 }
                v[off + k] = x
                if x >= n && y >= m {
                    trace.append(Array(v[(off - d)...(off + d)]))
                    break outer
                }
            }
            trace.append(Array(v[(off - d)...(off + d)]))
        }

        var x = n, y = m
        var pairs: [(Int, Int)] = []
        for d in stride(from: trace.count - 1, through: 0, by: -1) {
            let k = x - y
            if d == 0 {
                while x > 0 && y > 0 { x -= 1; y -= 1; pairs.append((x, y)) }
                break
            }
            let vp = trace[d - 1]
            func get(_ kk: Int) -> Int { vp[kk + d - 1] }
            let prevK = (k == -d || (k != d && get(k - 1) < get(k + 1))) ? k + 1 : k - 1
            let prevX = get(prevK)
            let prevY = prevX - prevK
            let xStart = prevK == k + 1 ? prevX : prevX + 1
            let yStart = xStart - k
            while x > xStart && y > yStart { x -= 1; y -= 1; pairs.append((x, y)) }
            x = prevX; y = prevY
        }
        pairs.reverse()
        return pairs
    }
}
