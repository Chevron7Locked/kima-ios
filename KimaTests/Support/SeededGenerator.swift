/// A deterministic `RandomNumberGenerator` (SplitMix64): the same seed always draws the same numbers, so a
/// shuffle in a test has one exact order.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    /// The generator a controller factory builds with: seeded when a test gave a seed, the system's otherwise.
    static func forOrder(seed: UInt64?) -> any RandomNumberGenerator {
        if let seed { return SeededGenerator(seed: seed) }
        return SystemRandomNumberGenerator()
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A `RandomNumberGenerator` that answers a fixed list of numbers in turn (starting over at the end), so a test can
/// say what each draw was and work the expected order out by hand.
struct ScriptedGenerator: RandomNumberGenerator {
    private let numbers: [UInt64]
    private var drawn = 0

    init(_ numbers: UInt64...) { self.numbers = numbers }

    mutating func next() -> UInt64 {
        defer { drawn += 1 }
        return numbers[drawn % numbers.count]
    }
}
