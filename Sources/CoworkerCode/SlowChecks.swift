import Foundation

/// Where a suite's minutes go: at the end of a test run it says which groups of checks took longest ("SLOW  41.2 s  pages"), and which single
/// ones. A group is what stands before the first colon. The time of a check is the time since the one before it. publish.sh reads only PASS and FAIL.
enum SlowChecks {
    private static let lock = NSLock()
    private static var last = ProcessInfo.processInfo.systemUptime, groups: [String: Double] = [:], single: [(took: Double, name: String)] = []

    static func note(_ line: String) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock(); defer { lock.unlock() }
        if groups.isEmpty { atexit { SlowChecks.say() } }
        let took = now - last, name = String(line.dropFirst(6))
        last = now
        groups[String(name.prefix { $0 != ":" }.prefix(40)), default: 0] += took
        if took > 1 { single.append((took, String(name.prefix(110)))) }
    }

    private static func say() {
        lock.lock(); defer { lock.unlock() }
        let all = groups.values.reduce(0, +)
        var out = String(format: "SLOW  %.0f s in all\n", all)
        for (g, t) in groups.sorted(by: { $0.value > $1.value }).prefix(15) { out += String(format: "SLOW  %.1f s  ", t) + g + "\n" }
        for x in single.sorted(by: { $0.took > $1.took }).prefix(12) { out += String(format: "SLOW ONE  %.1f s  ", x.took) + x.name.replacingOccurrences(of: "\n", with: " ") + "\n" }
        FileHandle.standardOutput.write(Data(out.utf8))
    }
}
