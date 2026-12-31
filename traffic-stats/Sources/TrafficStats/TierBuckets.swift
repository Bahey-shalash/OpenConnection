import Foundation

/// The time buckets of one tier, keyed by bucket index (time / bucket size), each holding counters per key (SRP-MON-01). It
/// carries the per-bucket key bound and the roll-up arithmetic, so "totals never double count" can be tested on its own.
struct TierBuckets: Sendable, Equatable {
    /// How many keys a bucket may name before the rest goes to the kind's "(other)" key.
    enum KeyCap: Sendable, Equatable {
        /// At most this many keys in the bucket, all kinds together (the first four tiers).
        case perBucket(Int)
        /// At most this many named keys of each kind (the tiers past 3 days). The single-key kinds are never capped.
        case perKind(Int)
    }

    var buckets: [Int64: CounterMap<UInt32>] = [:]
    /// Buckets up to this index have aged out of the tier.
    var evictedThrough: Int64 = .min

    /// Adds `c` to `key` in bucket `index`. Returns the key it was credited to: `key`, or the kind's "(other)" key when the bucket
    /// is full and does not hold `key` yet.
    @discardableResult
    mutating func add(_ c: Counters, to key: UInt32, at index: Int64, cap: KeyCap) -> UInt32 {
        var key = key
        if let bucket = buckets[index], bucket[key] == nil, let kind = UserTrafficHistory.kindOf(key), Self.isFull(bucket, for: kind, cap: cap) {
            key = UserTrafficHistory.otherKey(of: key)
        }
        buckets[index, default: CounterMap()][key, default: Counters()].add(c)
        return key
    }

    /// Whether a bucket has no room for another named key of `kind`.
    static func isFull(_ bucket: CounterMap<UInt32>, for kind: CounterKind, cap: KeyCap) -> Bool {
        switch cap {
        case .perBucket(let limit): return bucket.count >= limit
        case .perKind(let limit):
            guard !kind.isSingleKey else { return false }
            return namedKeys(of: kind, in: bucket) >= limit
        }
    }

    static func namedKeys(of kind: CounterKind, in bucket: CounterMap<UInt32>) -> Int {
        bucket.keys.reduce(0) { $0 + (UserTrafficHistory.kindOf($1) == kind && UserTrafficHistory.isNamed($1) ? 1 : 0) }
    }

    /// Takes `c` out of bucket `index`. `spilled` is the part that was credited to the kind's "(other)" key when it was added,
    /// whatever `key` holds now. The rest is taken from `key`, and what `key` does not hold from "(other)".
    mutating func subtract(_ c: Counters, from key: UInt32, at index: Int64, spilled: Counters = Counters()) {
        guard var bucket = buckets[index] else { return }
        func take(_ amount: Counters, from k: UInt32) {
            guard !amount.isZero, var cur = bucket[k] else { return }
            cur.subtract(amount)
            if cur.isZero { bucket.removeValue(forKey: k) } else { bucket[k] = cur }
        }
        if UserTrafficHistory.kindOf(key) != nil {
            let other = UserTrafficHistory.otherKey(of: key)
            var rest = c
            rest.subtract(spilled)
            take(spilled, from: other)
            // What the key does not hold was rolled into "(other)" while the key had no place, and it may have got one since.
            var beyond = rest
            beyond.subtract(bucket[key] ?? Counters())
            take(rest, from: key)
            take(beyond, from: other)
        } else {
            take(c, from: key)
        }
        if bucket.isEmpty { buckets.removeValue(forKey: index) } else { buckets[index] = bucket }
    }

    /// Removes and returns, oldest first, every bucket up to `threshold` that has not aged out yet.
    mutating func takeAged(through threshold: Int64) -> [(index: Int64, entries: CounterMap<UInt32>)] {
        guard threshold > evictedThrough else { return [] }
        let from = evictedThrough
        var victims: [Int64] = []
        if from == .min || threshold - from > Int64(buckets.count) {
            victims = buckets.keys.filter { $0 <= threshold }.sorted()
        } else {
            var b = from + 1
            while b <= threshold {
                if buckets[b] != nil { victims.append(b) }
                b += 1
            }
        }
        evictedThrough = threshold
        return victims.compactMap { b in buckets.removeValue(forKey: b).map { (b, $0) } }
    }

    /// Credits the entries of an aged finer bucket to bucket `index`. When they may not all fit, they enter in order of score
    /// (total bytes, then connections, highest first) and then key, so a journal replay fills the bucket exactly as the live store
    /// did; what does not fit goes to its kind's "(other)" key. Nothing is lost either way.
    mutating func rollIn(_ entries: CounterMap<UInt32>, at index: Int64, cap: KeyCap) {
        let limit: Int
        switch cap {
        case .perBucket(let n), .perKind(let n): limit = n
        }
        // With room for every entry the order cannot matter.
        guard (buckets[index]?.count ?? 0) + entries.count > limit else {
            buckets[index, default: CounterMap()].add(entries)
            return
        }
        let ordered = entries.sorted { a, b in
            let x = (a.value.totalBytes, a.value.connections)
            let y = (b.value.totalBytes, b.value.connections)
            return x != y ? x > y : a.key < b.key
        }
        var bucket: [UInt32: Counters] = [:]
        for (k, c) in buckets[index] ?? CounterMap() { bucket[k] = c }
        var named: [CounterKind: Int] = [:]
        for k in bucket.keys where UserTrafficHistory.isNamed(k) { if let kind = UserTrafficHistory.kindOf(k) { named[kind, default: 0] += 1 } }
        for (k, c) in ordered {
            var target = k
            if bucket[k] == nil, let kind = UserTrafficHistory.kindOf(k) {
                switch cap {
                case .perBucket: if bucket.count >= limit { target = UserTrafficHistory.otherKey(of: k) }
                case .perKind:
                    if !kind.isSingleKey, UserTrafficHistory.isNamed(k) {
                        if named[kind, default: 0] >= limit { target = UserTrafficHistory.otherKey(of: k) } else { named[kind, default: 0] += 1 }
                    }
                }
            }
            bucket[target, default: Counters()].add(c)
        }
        buckets[index] = CounterMap(bucket)
    }

    /// Credits every key of `swept` to its kind's "(other)" key, in every bucket (the name sweep).
    mutating func fold(_ swept: Set<UInt32>) {
        guard !swept.isEmpty else { return }
        for (index, bucket) in buckets where bucket.keys.contains(where: swept.contains) {
            var folded: [UInt32: Counters] = [:]
            for (k, c) in bucket {
                let target = swept.contains(k) ? UserTrafficHistory.otherKey(of: k) : k
                folded[target, default: Counters()].add(c)
            }
            buckets[index] = CounterMap(folded)
        }
    }

    /// The most keys a bucket can hold under `cap`: the named keys it admits, plus each kind's "(other)" or single key, which a full
    /// bucket still takes.
    static func maxEntries(under cap: KeyCap) -> Int {
        switch cap {
        case .perBucket(let limit): return limit + CounterKind.allCases.count
        case .perKind(let limit): return (limit + 1) * CounterKind.allCases.count
        }
    }

    /// Adds every key held in any bucket to `keys`.
    func collectKeys(into keys: inout Set<UInt32>) {
        for bucket in buckets.values { keys.formUnion(bucket.keys) }
    }

    // MARK: Snapshot section

    func encode(into w: inout ByteWriter) {
        w.iv(evictedThrough)
        w.uv(UInt64(buckets.count))
        for (b, d) in buckets.sorted(by: { $0.key < $1.key }) {
            w.iv(b)
            w.uv(UInt64(d.count))
            for (k, c) in d {
                w.uv(UInt64(k))
                w.counters(c)
            }
        }
    }

    /// Reads one tier. `maxEntries` bounds a bucket; `validKey` says whether a key names a slot of its table.
    static func decode(from r: inout ByteReader, maxEntries: Int, validKey: (UInt32) -> Bool) throws -> TierBuckets {
        var tier = TierBuckets()
        tier.evictedThrough = try r.iv()
        let nb = try r.count(minBytes: 2)
        guard nb <= 200_000 else { throw TrafficStatsError.corrupt("bucket count") }
        for _ in 0..<nb {
            let b = try r.iv()
            let ne = try r.count(minBytes: 6)
            guard b >= 0, ne <= maxEntries else { throw TrafficStatsError.corrupt("bucket") }
            var d = CounterMap<UInt32>()
            d.reserveCapacity(ne)
            for _ in 0..<ne {
                let k = try r.uv()
                guard k <= UInt64(UInt32.max), validKey(UInt32(k)) else { throw TrafficStatsError.corrupt("bucket key") }
                d[UInt32(k)] = try r.counters()
            }
            tier.buckets[b] = d
        }
        return tier
    }
}
