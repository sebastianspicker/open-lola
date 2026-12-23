// Holds the one percentile function; each report names the rank rule its numbers are computed with.

/// How a fraction of the sample count becomes a value. Reports keep their rule, so their numbers stay comparable.
package enum PercentileRank: Sendable {
    /// The sample at `(count - 1) * fraction`, rounded down.
    case floorIndex
    /// The sample at `(count - 1) * fraction`, rounded to the nearest index.
    case roundedIndex
    /// The sample at `(count - 1) * fraction`, rounded up.
    case ceilingIndex
    /// Linear interpolation between the two samples around `(count - 1) * fraction`.
    case interpolatedIndex
    /// The nearest-rank method: the sample with rank `fraction * count`, rounded up.
    case nearestRank
}

/// The percentile of ascending `sorted` values; 0 for an empty set.
package func percentile(_ sorted: [Double], _ fraction: Double, rank: PercentileRank) -> Double {
    guard !sorted.isEmpty else {
        return 0
    }
    let bounded = min(max(fraction, 0), 1)
    let position = Double(sorted.count - 1) * bounded
    let index: Int
    switch rank {
    case .floorIndex:
        index = Int(position)
    case .roundedIndex:
        index = Int(position.rounded())
    case .ceilingIndex:
        index = Int(position.rounded(.up))
    case .nearestRank:
        index = Int((bounded * Double(sorted.count)).rounded(.up)) - 1
    case .interpolatedIndex:
        let lower = sorted[Int(position.rounded(.down))]
        let upper = sorted[Int(position.rounded(.up))]
        return lower == upper ? lower : lower + (upper - lower) * (position - position.rounded(.down))
    }
    return sorted[min(max(index, 0), sorted.count - 1)]
}
