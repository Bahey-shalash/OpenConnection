import Foundation

/// A clock that ran ahead and was corrected. The history takes the latest event for now, so without this all new traffic would count as old
/// until the clock has caught up: kept by the day, and missing in every window that ends now.
extension TrafficHistory {
    /// Goes back to `now` when the latest event lies further ahead than events may (`maxFutureSkew`). Returns whether it did. Nothing recorded
    /// changes, because the clock may just as well be wrong now.
    @discardableResult
    public mutating func follow(clock now: Int64) -> Bool {
        guard watermark > now + configuration.maxFutureSkew else { return false }
        watermark = now
        for user in partitions.keys { partitions[user]!.setBack(to: now) }
        return true
    }
}

extension UserTrafficHistory {
    fileprivate mutating func setBack(to now: Int64) {
        watermark = now
        nextSweep = min(nextSweep, now + Self.sweepInterval)
        nameSweepPause = [:]
        for i in tiers.indices where !configuration.tiers[i].keepsForever {
            tiers[i].evictedThrough = min(tiers[i].evictedThrough, agedIndex(of: configuration.tiers[i], at: now))
        }
    }

    /// The bucket that holds what was added to `keys` at `t`. That is its place, unless the clock was set back: what was rolled up under the
    /// later time stays in a coarser tier.
    func bucket(holding keys: [UInt32], at t: Int64) -> (tier: Int, index: Int64)? {
        guard let place = place(t) else { return nil }
        for i in place.tier..<tiers.count {
            let index = floorDiv(t, configuration.tiers[i].bucketSeconds)
            guard let bucket = tiers[i].buckets[index] else { continue }
            if keys.contains(where: { bucket[$0] != nil || bucket[Self.otherKey(of: $0)] != nil }) { return (i, index) }
        }
        return place
    }
}
