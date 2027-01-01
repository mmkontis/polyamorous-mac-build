import Foundation

/// Checks for a full disk on the cloud machine (CloudFull.swift).
///   --units                  what the Mac makes of a run whose words were lost
///   --handofftest offline    the machine's own scripts on a small disk that runs full, and a broken conversation
extension CloudTests {
    static func fullUnits(_ check: (String, Bool, String) -> Void) {
        typealias H = CloudHandoff
        let r = H.Record(session: UUID(), sid: "s", machine: "m", epoch: 1, cwd: "/tmp", transcript: "/tmp/none.jsonl", git: nil, started: Date())
        var closed = r
        closed.closed = true
        check("cloud full: a run that a full disk ended says so, and one that had answered is done", H.unfinished(r, exit: 28, fate: .ended, names: []) == "the cloud machine's disk was full" && H.unfinished(closed, exit: 28, fate: .ended, names: []) == nil, "")
        var held = CloudFolders.Held()
        (held.stamp, held.left) = ("1", ["big.bin"])
        let back = (try? JSONEncoder().encode(held)).flatMap { try? JSONDecoder().decode(CloudFolders.Held.self, from: $0) }
        check("cloud full: what stayed there is remembered, and a note of an earlier build is read", back?.left == ["big.bin"] && (try? JSONDecoder().decode(CloudFolders.Held.self, from: Data(#"{"stamp":"1","files":{},"path":"","without":[]}"#.utf8))) != nil, "")
    }

    static func fullRounds(_ check: (String, Bool, String) -> Void) async {
        let fm = FileManager.default, base = Git.realPath(fm.temporaryDirectory.path) + "/cc-full-" + UUID().uuidString.prefix(6), q = Launcher.q, disk = base + "/disk"
        try? fm.createDirectory(atPath: base + "/bin", withIntermediateDirectories: true)
        // What the Mac asks, of a run whose words are empty: its process is gone.
        let dead = base + "/dead"
        _ = await sh("mkdir -p \(q(dead)); : > \(q(dead))/status; : > \(q(dead))/exit; echo 99999999 > \(q(dead))/pid; printf 'one\\n' > \(q(dead))/run.log", in: base)
        let said = await sh(CloudHandoff.pollScript(dir: dead, offset: 0), in: base).out
        check("full: an empty word is no answer the Mac can't read", CloudHandoff.parsePoll(said).map { $0.status == "died" && $0.exit == nil && $0.lines == ["one"] } == true, said)

        // A conversation with a line written half, and one that is lost altogether.
        let talk = base + "/t.jsonl", id = "{\"parentUuid\":"
        func line(_ up: String?, _ u: String, _ text: String, _ more: String = "") -> String { "\(id)\(up.map { "\"\($0)\"" } ?? "null"),\"type\":\"user\",\"message\":{\"content\":\"\(text)\"},\"uuid\":\"\(u)\"\(more)}" }
        let half = line("a", "b", "half", ",\"toolUseResult\":\"Error: Disk ful"), whole = [line(nil, "a", "first"), String(half.dropLast()) + line("b", "c", "after"), "{\"parentUuid\":\"c\",\"type\":\"us" + line("gone", "e", "last"), line("e", "f", "end")]
        try? (whole.joined(separator: "\n") + "\n").write(toFile: talk, atomically: true, encoding: .utf8)
        try? CloudHandoff.mender.write(toFile: base + "/bin/mend.py", atomically: true, encoding: .utf8)
        _ = await sh("python3 -I \(q(base + "/bin/mend.py")) \(q(talk))", in: base)
        let now = ((try? String(contentsOfFile: talk, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { JSONText.decode(String($0)) }
        let chain = now.map { ($0.s("parentUuid") ?? "-") + $0.s("uuid")! }
        check("full: a broken conversation is whole again, each message after the one before it", chain == ["-a", "ab", "bc", "ce", "ef"], "\(chain)")
        let stamp = fm.contents(atPath: talk)
        _ = await sh("python3 -I \(q(base + "/bin/mend.py")) \(q(talk)) /nowhere", in: base)
        check("full: a whole one is left as it is", fm.contents(atPath: talk) == stamp && !fm.fileExists(atPath: talk + ".mended"), "")

        // The scripts on a disk of their own, which runs full in the middle of the work.
        let made = await sh("hdiutil create -quiet -size 24m -fs HFS+ -volname ccfull \(q(base + "/d.dmg")) && hdiutil attach -quiet -nobrowse -mountpoint \(q(disk)) \(q(base + "/d.dmg")) && echo made", in: base).out
        defer { _ = Shell.runSync("/usr/bin/hdiutil", ["detach", "-quiet", "-force", disk], env: [:], cwd: nil, timeout: 20); try? fm.removeItem(atPath: base) }
        guard made.contains("made") else { check("full: a small disk", false, made); return }
        let stand = #"""
        #!/usr/bin/env python3
        import json, os, sys, time
        def say(**m): print(json.dumps(m), flush=True)
        m = json.loads(sys.stdin.readline()); say(type="user", isReplay=True, uuid=m["uuid"], message=m["message"])
        f = open(os.environ["HOME"] + "/filler", "wb", buffering=0)
        try:
            while True: f.write(b"x" * 65536)
        except OSError: pass
        try:
            while True: f.write(b"x")
        except OSError: pass
        for i in range(300): say(type="assistant", uuid="u%d" % i, message={"content": [{"type": "text", "text": "word %d " % i + "y" * 60000}]})
        time.sleep(2.5); f.truncate(0); f.close()
        say(type="result", subtype="success", is_error=False, num_turns=1, result="all of it")
        for l in sys.stdin: pass
        """#
        for (n, t) in [("claude", stand), ("flock", "#!/bin/bash\nexit 0\n"), ("run.sh", CloudHandoff.runner), ("talk.py", CloudHandoff.talker), ("point.py", CloudHandoff.pointer)] {
            try? t.write(toFile: base + "/bin/" + n, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base + "/bin/" + n)
        }
        let d = disk + "/.coworker-cloud/sid"
        _ = await sh("mkdir -p \(q(d)) && echo 'cloud 1' > \(q(d))/lease", in: base)
        var env = Shell.baseEnv()
        for k in env.keys where k.hasPrefix("CLAUDE") || k.hasPrefix("ANTHROPIC") { env[k] = nil }
        (env["HOME"], env["PATH"]) = (disk, base + "/bin:/usr/bin:/bin:/usr/sbin:/opt/homebrew/bin")
        env.merge(["CC_CWD": base, "CC_PROMPT": "FIRST", "CC_KEYS": "one", "CC_LOW": "0", "CC_ROOM": "200000"]) { $1 }
        // 300 lines of 60 KB are 18 MB: they fit once the filler is gone.
        let t0 = Date(), r = await Shell.run("/bin/bash", [base + "/bin/run.sh", "sid", "1"], env: env, cwd: base, timeout: 60)
        func file(_ n: String) -> String { ((try? String(contentsOfFile: d + "/" + n, encoding: .utf8)) ?? "").trimmed }
        let log = file("run.log").split(separator: "\n").compactMap { JSONText.decode(String($0)) }, words = log.filter { $0.s("type") == "assistant" }.count
        check("full: nothing of the answer is missing once there is room, and the run is done", words == 300 && log.last?.s("result") == "all of it" && file("status") == "done" && file("exit") == "0",
              "\(words) lines, status \(file("status")), exit \(file("exit")), \(Int(Date().timeIntervalSince(t0))) s \(r.err.suffixClipped(200))")

        // The agent hears it in time.
        try? #"""
        #!/usr/bin/env python3
        import json, sys, time
        m = json.loads(sys.stdin.readline()); print(json.dumps({"type": "user", "uuid": m["uuid"]}), flush=True)
        m = json.loads(sys.stdin.readline()); print(json.dumps({"type": "user", "uuid": m["uuid"], "said": m["message"]["content"][0]["text"]}), flush=True)
        print(json.dumps({"type": "result", "num_turns": 1}), flush=True)
        for l in sys.stdin: pass
        """#.write(toFile: base + "/bin/claude", atomically: true, encoding: .utf8)
        let heard = await sh("mkdir -p \(q(base + "/low")); CC_LOW=1e15 CC_SAY=GO python3 -I \(q(base + "/bin/talk.py")) \(q(base + "/low")) python3 -I \(q(base + "/bin/claude"))", in: base).out
        check("full: the agent hears that the disk is nearly full, once", heard.components(separatedBy: "disk is nearly full").count == 2 && heard.contains("Leave alone what other chats made"), heard)
    }
}
