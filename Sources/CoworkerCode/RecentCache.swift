import Foundation

/// A cache that keeps what was used lately. The text caches emptied themselves whole when they were full: a chat with
/// more text in view than one held parsed and measured all of it again on every pass (23 Dec 2026).
/// Two halves: when the new half is full it becomes the old one, and what the old one still held is dropped; anything
/// found in the old half moves to the new.
struct RecentCache<Key: Hashable, Value> {
    private var new: [Key: Value] = [:]
    private var old: [Key: Value] = [:]
    let half: Int

    init(_ capacity: Int) { half = max(1, capacity / 2) }

    subscript(key: Key) -> Value? {
        mutating get {
            if let v = new[key] { return v }
            guard let v = old.removeValue(forKey: key) else { return nil }
            put(key, v)
            return v
        }
        set {
            old[key] = nil
            if let newValue { put(key, newValue) } else { new[key] = nil }
        }
    }

    private mutating func put(_ key: Key, _ v: Value) {
        if new.count >= half, new[key] == nil { old = new; new = [:]; new.reserveCapacity(half) }
        new[key] = v
    }

    var count: Int { new.count + old.count }
    mutating func removeAll() { new = [:]; old = [:] }
}
