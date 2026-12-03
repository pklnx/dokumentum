import Testing

/// The test generator's seed is mixed with one SplitMix step (`RepairTestSupport`, `SeededGenerator.init(seed:)`),
/// so two seeds start far apart on the generator's cycle instead of one stream shifted by the seed's draws (the
/// review of pklnx/dokumentum-legacy#367, N1; pklnx/dokumentum-legacy#378): before the mix, seed 337 began exactly where seed 0 stands after 337 draws, and seeds
/// 1 and 2 gave the dedupe oracles nearly the pinned figures of seed 337.
struct SeededGeneratorTests {
    /// Neighbouring seeds do not overlap: seed 1's first draw is not seed 0's second (where seed 1 began before the
    /// mix), and seed 337's first draw is not the next draw of seed 0 after 337 draws (where seed 337 began). One
    /// fixed gamma keeps every state on the generator's one cycle, so the seeds are not independent streams; the mix
    /// only places their starts far apart on it. Counter-proof: with the old init
    /// (`state = seed &* golden &+ constant`) both fail, because the seed only shifted the start.
    @Test func neighbouringSeedsStartFarApartOnTheCycle() {
        var zero = SeededGenerator(seed: 0)
        _ = zero.next()
        var one = SeededGenerator(seed: 1)
        #expect(one.next() != zero.next(), "seed 1 began where seed 0 stood after one draw")
        var shifted = SeededGenerator(seed: 0)
        for _ in 0..<337 { _ = shifted.next() }
        var pinned = SeededGenerator(seed: 337)
        #expect(
            pinned.next() != shifted.next(), "seed 337 began where seed 0 stood after 337 draws")
    }
}
