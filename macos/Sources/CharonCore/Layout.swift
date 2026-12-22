/// Où poser les six opérateurs pour dessiner un algorithme, comme sur le capot du DX7.
extension Algorithm {
    public struct Place: Equatable {
        public let column: Double, row: Int             // rangée 0 : les porteuses, en bas
    }

    /// `places[op]`, 1-6 (indice 0 inutilisé). Un modulateur est toujours au-dessus de sa cible.
    public var places: [Place] {
        var column = [Double?](repeating: nil, count: 7), row = [Int](repeating: 0, count: 7), next = 0.0
        func depth(_ op: Int, _ level: Int) {
            row[op] = max(row[op], level)
            modulators[op].forEach { depth($0, level + 1) }
        }
        func place(_ op: Int) {
            let fresh = modulators[op].filter { column[$0] == nil }
            fresh.forEach(place)
            if fresh.isEmpty {
                column[op] = next
                next += 1
            } else {
                column[op] = fresh.map { column[$0]! }.reduce(0, +) / Double(fresh.count)
            }
        }
        carriers.forEach { depth($0, 0); place($0) }
        // un modulateur partagé se centre au-dessus de ses cibles
        for op in 1...6 {
            let targets = (1...6).filter { modulators[$0].contains(op) }
            if targets.count > 1 { column[op] = targets.map { column[$0]! }.reduce(0, +) / Double(targets.count) }
        }
        return (0...6).map { Place(column: column[$0] ?? 0, row: row[$0]) }
    }
}
