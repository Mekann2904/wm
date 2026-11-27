@testable import OverflowKit
import Foundation

struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ bound: Int) -> Int {
        guard bound > 0 else { return 0 }
        return Int(next() % UInt64(bound))
    }

    mutating func chance(_ numerator: Int, of denominator: Int) -> Bool {
        guard denominator > 0 else { return false }
        return int(denominator) < numerator
    }

    mutating func pick<Element>(_ pool: [Element]) -> Element {
        pool[int(pool.count)]
    }

    mutating func shuffled<Element>(_ pool: [Element]) -> [Element] {
        var result = pool
        guard result.count > 1 else { return result }
        for index in stride(from: result.count - 1, through: 1, by: -1) {
            result.swapAt(index, int(index + 1))
        }
        return result
    }
}

struct OpStream<Op> {
    let seed: UInt64
    let ops: [Op]
}
