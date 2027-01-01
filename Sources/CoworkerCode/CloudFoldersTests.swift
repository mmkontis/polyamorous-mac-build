import Foundation

/// Checks for the folders a chat works in beside its project, and a project without git (CloudFolders.swift).
///   --units                   which folders go, what stays at home, what the agent hears
///   --handofftest offline     there and back with a folder on this Mac in the machine's place, and the machine's own script
///   --handofftest folders     one click on a quiet chat; a throwaway machine, real files, and back
extension CloudTests {
    /// A home folder of its own, so that nothing of the real one is looked at.
    private static func tree(_ files: [String: Int]) -> String {
        let base = Git.realPath(FileManager.default.temporaryDirectory.path) + "/cc-folders-" + UUID().uuidString.prefix(6)
        for (p, n) in files {
            let u = URL(fileURLWithPath: base + "/" + p)
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(repeating: 97, count: n).write(to: u)
        }
        return base
    }

    static func folderUnits(_ check: (String, Bool, String) -> Void) {
        typealias F = CloudFolders
        let was = F.home, fm = FileManager.default
        let home = tree(["work/site/index.html": 10, "work/site/api/a.js": 10, "work/lab/map.py": 100, "work/lab/tiles/t.bin": 700, "work/lab/old/o.bin": 900, "work/lab/node_modules/x/i.js": 5000,
                         "work/lab/.env": 9, "work/lab/secrets/key.txt": 9, "work/lab/Client_Secret_1.json": 9, "work/vast/a/x.bin": 4000, "work/vast/b/y.bin": 100,
                         "Documents/private/letter.txt": 10, ".hidden/x/y.txt": 10, "work/app/.git/HEAD": 5, "work/app/src/m.swift": 10, "work/app/.build/work/copy/src/n.swift": 10])
        defer { F.home = was; try? fm.removeItem(atPath: home) }
        F.home = home
        let site = home + "/work/site", lab = home + "/work/lab", vast = home + "/work/vast", app = home + "/work/app"

        let text = "cd ~/work/lab && python3 $HOME/work/lab/map.py > \(home)/work/lab/out.txt; ls /etc/hosts x~/no"
        check("cloud folders: a command's paths are read, however the home folder is written", F.named(text) == [lab, lab + "/map.py", lab + "/out.txt"], "\(F.named(text))")
        let look = F.look(lab) ?? [:]
        check("cloud folders: keys, passwords and what can be made again stay on the Mac", Set(look.keys) == ["map.py", "tiles/t.bin", "old/o.bin"], "\(look.keys.sorted())")
        check("cloud folders: secret by name, and nothing else", [".env.local", "server.PEM", "id_rsa.pub", ".dev.vars", "Credentials"].allSatisfy(F.secret) && !["keyboard.swift", "monkey.png", "environment.ts", "secretary.md"].contains(where: F.secret), "")
        check("cloud folders: a bigger one leaves at home what the chat doesn't use", F.fit(lab, used: ["map.py", "tiles"], limit: 1000) == .init(size: 800, without: ["old"]) && F.fit(lab, used: ["tiles", "old"], limit: 1000) == nil
              && F.fit(lab, used: [], limit: 2000) == .init(size: 1700), "\(String(describing: F.fit(lab, used: ["map.py", "tiles"], limit: 1000)))")
        func choose(_ p: [String: Int], _ project: String) -> F.Use { F.choose(p, project: project) { F.fit($0, used: $1, limit: 1000) } }
        let main = choose([lab + "/map.py": 9, lab + "/tiles/t.bin": 2, site + "/index.html": 3], site)
        check("cloud folders: the folder it works in goes with it, and it doesn't go without", main.take == [.init(path: lab, without: ["old"])] && main.must == lab && main.big.isEmpty, "\(main)")
        let few = choose([lab + "/map.py": 2, site + "/index.html": 30], site)
        check("cloud folders: one it only looked into doesn't", few.take.isEmpty && few.must == nil, "\(few)")
        let deep = choose([vast + "/b/y.bin": 5], site), much = choose([vast + "/a/x.bin": 5], site)
        check("cloud folders: of one that is too big the folder inside it goes, or it says so", deep.take == [.init(path: vast + "/b")] && much.take.isEmpty && much.main == vast, "\(deep) \(much)")
        let shut = choose([home + "/Documents/private/letter.txt": 9, home + "/.hidden/x/y.txt": 9, lab + "/secrets/key.txt": 9, lab + "/node_modules/x/i.js": 9, home + "/work": 9, home: 9], site)
        check("cloud folders: never the home folder, hidden ones, your documents or secrets", shut == .init(), "\(shut)")
        let own = choose([app + "/src/m.swift": 9, app + "/.build/work/copy/src/n.swift": 9], app)
        check("cloud folders: the project's own repository goes as git has it", own.take.isEmpty, "\(own)")
        let copy = choose([app + "/src/m.swift": 9, app + "/.build/work/copy/src/n.swift": 5], site)
        check("cloud folders: another repository goes, and a copy in its .build by itself", copy.take == [.init(path: app), .init(path: app + "/.build/work")], "\(copy.take)")

        let words = F.words([.init(path: site), .init(path: lab, without: ["old"])], missing: [vast], project: site)
        check("cloud folders: the agent hears what is there and what isn't", words.contains("no git repository") && words.contains("same paths: \(lab).") && words.contains(lab + "/old") && words.contains("Not here, or older than on the Mac: \(vast).")
              && !words.contains { "\u{2013}\u{2014}".contains($0) }, words)
        check("cloud folders: the agent hears that only its folders go back", words.contains("Only the project and the other folders named here go back to the Mac with you. So write in there")
              && F.words([], missing: [], project: site).contains("Only the project goes back to the Mac with you, without what git ignores. So write in there"), F.words([], missing: [], project: site))
        check("cloud folders: what is packed there leaves half of its free room alone", F.script.contains("shutil.disk_usage(root).free // 2"), "")
        check("cloud folders: on a disk that is nearly full what is small still comes back", F.room(800_000_000) == 200_000_000 && F.room(0) == 0 && F.room(1_500_000_000) == 200_000_000 && F.room(50_000_000_000) == 2_000_000_000, "")

        // Big files.
        let limit = F.big
        F.big = 650
        defer { F.big = limit }
        let both = F.whole(lab)
        check("cloud folders: a big file doesn't go along, and doesn't count", both.map { Set($0.small.keys) } == ["map.py"] && both.map { Set($0.big.keys) } == ["tiles/t.bin", "old/o.bin"] && F.fit(lab, used: [], limit: 200) == .init(size: 100, big: 2), "\(String(describing: F.fit(lab, used: [], limit: 200)))")
        let told = F.words([.init(path: lab)], missing: [], project: site, away: [lab + "/m.onnx": 449_000_000, lab + "/n.onnx": 326_000_000], bring: "bash /b/bring.sh s")
        check("cloud folders: the agent hears which stayed and how to get one", told.contains("\(lab)/m.onnx (449 MB) and \(lab)/n.onnx (326 MB)") && told.contains("bash /b/bring.sh s 'the whole path'") && !told.contains { "\u{2013}\u{2014}".contains($0) }, told)
        func gives(_ p: String) -> String { do { return try F.gives(p, [lab, site]).rel } catch { return "no" } }
        check("cloud folders: a file is given only out of the chat's folders, and never a key", ["/tiles/t.bin", "/.env", "/secrets/key.txt", "/../app/.git/HEAD", "/tiles", "/none.bin"].map { gives(lab + $0) } == ["tiles/t.bin", "no", "no", "no", "no", "no"]
              && gives(app + "/src/m.swift") == "no" && gives("tiles/t.bin") == "no", "")
        try? fm.createSymbolicLink(atPath: lab + "/out.txt", withDestinationPath: app + "/src/m.swift")
        check("cloud folders: nor one behind a link that leads out of them", gives(lab + "/out.txt") == "no", gives(lab + "/out.txt"))

        let came = F.Came(files: 1, beside: ["a", "b"], left: ["big.bin"]).words ?? ""
        check("cloud folders: the chat hears what came back", came == "1 file changed, 2 files changed here too, so the cloud's lie beside, named (cloud), 1 file stayed there, too big to come back: big.bin" && F.Came().words == nil, came)
    }

    /// There and back, with a folder here in the machine's place.
    static func folderRounds(_ check: (String, Bool, String) -> Void) async {
        typealias F = CloudFolders
        let was = F.home, fm = FileManager.default
        let home = tree(["lab/map.py": 100, "lab/tiles/Αθήνα 1.bin": 90_000, "lab/gone.txt": 5, "lab/both.txt": 5, "lab/.env": 9, "lab/node_modules/i.js": 9])
        F.home = home
        let lab = home + "/lab", there = home + "/machine/lab", f = F.Folder(path: lab)
        let remote = CloudRemote(base: "", key: "", machine: "stand", owner: "", stand: .init(env: stands(home + "/machine"), paths: [CloudHandoff.home: home + "/machine/home", lab: there]))
        defer { F.forget(lab, "stand"); F.home = was; try? fm.removeItem(atPath: home) }
        func run(_ cmd: String, _ dir: String) async -> String { await sh(cmd, in: dir).out }
        _ = await run("ln -s map.py link; chmod 755 map.py", lab)
        do {
            try await F.push(f, remote)
            var look = await run("find . -type f -o -type l | sort; test -x map.py && echo runs; readlink link", there)
            check("folders: a folder goes there with its names, links and rights, without keys and node_modules", look == "./both.txt\n./gone.txt\n./link\n./map.py\n./tiles/Αθήνα 1.bin\nruns\nmap.py\n", look)
            let stamp = F.held(lab, "stand").stamp
            try await F.push(f, remote)
            check("folders: with nothing new nothing is sent", F.held(lab, "stand").stamp == stamp && !stamp.isEmpty, "")

            // Work there, and here meanwhile.
            _ = await run("echo made > new.txt; echo changed > map.py; rm gone.txt; echo cloud > both.txt; mkdir deep && echo d > deep/d.txt; ln -sf new.txt link", there)
            _ = await run("echo mac > both.txt; echo here > mine.txt", lab)
            var came = try await F.pull(lab, remote)
            look = await run("cat new.txt map.py deep/d.txt both.txt 'both (cloud).txt' mine.txt; readlink link; test -x map.py && echo runs; ls gone.txt 2>/dev/null; cat .env | wc -c", lab)
            check("folders: what was done there is here, what was changed on both sides is here twice", look.hasPrefix("made\nchanged\nd\nmac\ncloud\nhere\nnew.txt\nruns\n") && look.trimmed.hasSuffix("9") && came == F.Came(files: 5, beside: ["both.txt"]), "\(look) \(came)")
            came = try await F.pull(lab, remote)
            check("folders: it comes once", came == F.Came(), "\(came)")

            // A file here where a folder is there, and the other way round.
            _ = await run("rm -rf deep && echo flat > deep; mkdir swap && echo s > swap/s.txt", lab)
            try await F.push(f, remote)
            _ = await run("rm -r swap && echo now > swap", lab)
            try await F.push(f, remote)
            look = await run("cat deep swap", there)
            check("folders: a folder that became a file does so there", look == "flat\nnow\n", look)

            // Another chat works there while this one sends what changed here.
            _ = await run("echo theirs > new.txt", there)
            _ = await run("echo ours > map.py; rm mine.txt; echo more > later.txt", lab)
            try await F.push(f, remote)
            look = await run("cat new.txt map.py later.txt both.txt; ls mine.txt 2>/dev/null", there)
            check("folders: what changed here follows, and another chat's work there stays", look == "theirs\nours\nmore\nmac\n", look)
            came = try await F.pull(lab, remote)
            look = await run("cat new.txt map.py", lab)
            check("folders: which comes back as well", look == "theirs\nours\n" && came.files == 1 && came.beside.isEmpty, "\(look) \(came)")

            // Many parts come three at once and are written in their order.
            var wrote: [UInt8] = [], waits = false
            try await F.gather(7) { i in try await Task.sleep(nanoseconds: i % 3 == 0 ? 60_000_000 : 5_000_000); return Data([UInt8(i)]) } write: { wrote += $0 }
            do { try await F.gather(5) { i in if i == 2 { throw EngineError("gone") }; return Data() } write: { _ in } } catch { waits = true }
            check("folders: parts that come in any order are written in theirs, and one that is missing is an error", wrote == [0, 1, 2, 3, 4, 5, 6] && waits, "\(wrote)")

            // This Mac forgot what the machine has (its notes went): nobody's work there is lost.
            _ = await run("echo open > new.txt", there)
            F.forget(lab, "stand")
            _ = await run("rm later.txt", lab)
            try await F.push(f, remote)
            look = await run("cat new.txt; ls later.txt 2>/dev/null", there)
            check("folders: sent as a whole again, work there stays and what is gone here goes", look == "open\n", look)
            _ = try await F.pull(lab, remote)

            // A big file stays here. Fetched again there it doesn't come back; asked for it comes, and what is made from it does.
            let limit = F.big
            F.big = 200_000
            defer { F.big = limit }
            _ = await run("mkdir models; head -c 3000000 /dev/urandom > models/a.onnx; head -c 250000 /dev/urandom > 'models/β 2.bin'", lab)
            try await F.push(f, remote)
            look = await run("ls models 2>/dev/null; cat ../home/.coworker-cloud/folders/*/away.json", there)
            check("folders: big files stay here, and the machine knows of them", !look.hasPrefix("a.onnx") && look.contains("models/a.onnx") && F.stayed(lab, "stand") == [lab + "/models/a.onnx": 3_000_000, lab + "/models/β 2.bin": 250_000], look)
            _ = await run("mkdir -p models && cp \(Launcher.q(lab + "/models/a.onnx")) models/a.onnx && touch models/a.onnx", there)
            came = try await F.pull(lab, remote)
            check("folders: the same one downloaded there isn't sent back", came == F.Came(), "\(came)")
            var steps: [Int] = []
            let size = try await F.bring(lab + "/models/β 2.bin", roots: [lab], remote) { sent, _ in steps.append(sent) }
            look = await run("cmp 'models/β 2.bin' \(Launcher.q(lab + "/models/β 2.bin")) && echo same", there)
            check("folders: one that is asked for goes there", look == "same\n" && size == 250_000 && steps == [0, 250_000] && F.stayed(lab, "stand").count == 1, "\(look) \(steps)")
            try await F.push(f, remote)
            came = try await F.pull(lab, remote)
            look = await run("LC_ALL=C ls models", there)
            check("folders: it stays there and doesn't come back", look == "a.onnx\nβ 2.bin\n" && came == F.Came(), "\(look) \(came)")
            _ = await run("printf x >> 'models/β 2.bin'; head -c 300000 /dev/zero > models/made.bin", there)
            came = try await F.pull(lab, remote)
            look = await run("wc -c < 'models/β 2.bin'; wc -c < models/made.bin", lab).replacingOccurrences(of: " ", with: "")
            check("folders: what was made there comes, big or not", look == "250001\n300000\n" && came.files == 2 && came.beside.isEmpty, "\(look) \(came)")
            _ = await run("rm -r models", lab)
            try await F.push(f, remote)
            // The question and its answer, by the script itself.
            let W = home + "/machine/home/.coworker-cloud/run-1/want"
            try? fm.createDirectory(atPath: home + "/machine/home/bin", withIntermediateDirectories: true)
            try? CloudHandoff.bringer.write(toFile: home + "/machine/home/bin/bring.sh", atomically: true, encoding: .utf8)
            async let asked = run("HOME=\(Launcher.q(home + "/machine/home")) PATH=\(Launcher.q(home + "/machine/bin")):$PATH CC_WAIT=20 bash \(Launcher.q(home + "/machine/home/bin/bring.sh")) run-1 '/x/y z.bin'; echo code $?", there)
            var ask: String?
            for _ in 0..<100 where ask == nil { try? await Task.sleep(nanoseconds: 100_000_000); ask = (try? fm.contentsOfDirectory(atPath: W))?.first { $0.hasSuffix(".ask") } }
            let question = ask.flatMap { try? String(contentsOfFile: W + "/" + $0, encoding: .utf8) }
            if let ask { try? "Here: /x/y z.bin (1 MB)".write(toFile: W + "/" + ask.replacingOccurrences(of: ".ask", with: ".said"), atomically: true, encoding: .utf8) }
            let heard = await asked
            check("folders: the machine's script asks for a file and waits for the answer", question == "/x/y z.bin" && heard == "Here: /x/y z.bin (1 MB)\ncode 0\n", "\(question ?? "-") \(heard)")

            // The machine was started afresh, then its folder went.
            _ = await run("rm -rf machine/lab machine/home/.coworker-cloud/folders", home)
            try await F.push(f, remote)
            look = await run("cat new.txt | wc -l; ls | wc -l", there).replacingOccurrences(of: " ", with: "")
            check("folders: a machine that lost its disk gets all of it", look.hasPrefix("1\n") && (Int(look.split(separator: "\n").last ?? "") ?? 0) >= 5, look)
            _ = await run("rm -rf machine/lab/*", home)
            came = try await F.pull(lab, remote)
            let left = await run("ls | wc -l", lab).trimmed
            check("folders: a folder that vanished there deletes nothing here", came.files == 0 && came.kept >= 5 && (Int(left) ?? 0) >= 5, "\(left) \(came)")
        } catch { check("folders: there and back", false, error.localizedDescription) }
    }

    /// `--handofftest folders`: a quiet chat in a project without git, whose work is in a folder beside it. One click takes it there and it
    /// goes on by itself; what only the Mac can do it does here.
    static func folderMachine(_ check: (String, Bool, String) -> Void) async {
        guard let (url, key) = agentsKey() else { check("folders: the key", false, ""); return }
        let machine = "cc-folders-test-" + String(UUID().uuidString.prefix(6)).lowercased(), cloud = CloudHandoff.shared, model = AppModel.shared, fm = FileManager.default
        let remote = CloudRemote(base: url, key: key, machine: machine, owner: "coworker-code-" + NSUserName())
        cloud.remoteOverride = remote
        let was = CloudFolders.home, home = tree(["plain/plan.txt": 10, "lab/data.bin": 40_000_000, "lab/.env": 9, "lab/model.onnx": 60_000_000])
        CloudFolders.home = home
        defer { CloudFolders.home = was; try? fm.removeItem(atPath: home) }
        let project = home + "/plain", lab = home + "/lab"
        await model.accounts.refresh()
        let s = model.sessions.create(provider: .claude, cwd: project, title: "Folders")
        s.config.model = "haiku"
        s.persistent = false
        var t0 = Date()
        await model.sessions.send(s, "Run these shell commands with your Bash tool, one call each, exactly as written: 1) ls -la \(lab) 2) echo begun > \(lab)/work.txt 3) cat \(lab)/work.txt 4) wc -c \(lab)/data.bin . Then reply with one line: still to do: write the output of uname -s, of whichever machine I am on by then, into \(lab)/where.txt and into \(project)/where.txt")
        await SelfTest.waitIdle(s, seconds: 150, approve: true)
        check("folders: a chat that is quiet with something left", !s.state.busy && CloudHandoff.isOpen(s), s.items.last { $0.kind == .assistant }?.text ?? "-")
        t0 = Date()
        cloud.pick(s)
        // Refused for the starts of this hour, it goes by itself later (CloudHandoff.later).
        while cloud.records[s.id] == nil, cloud.goesNext(s), Date().timeIntervalSince(t0) < 3600 { try? await Task.sleep(nanoseconds: 200_000_000) }
        let gone = Int(Date().timeIntervalSince(t0))
        check("folders: one click, and it is at work there", cloud.records[s.id] != nil && Set(cloud.records[s.id]?.folders ?? []) == [project, lab], "\(gone) s; \(s.items.last { $0.kind == .note }?.text ?? "-")")
        while cloud.inCloud(s), Date().timeIntervalSince(t0) < 600 { try? await Task.sleep(nanoseconds: 500_000_000) }
        await SelfTest.waitIdle(s, seconds: 120, approve: true)
        let made = await sh("cat \(lab)/where.txt \(project)/where.txt \(lab)/work.txt", in: project).out
        check("folders: it did what was left there, and the files are back here", made == "Linux\nLinux\nbegun\n", "\(Int(Date().timeIntervalSince(t0))) s; \(made); \(s.items.last { $0.kind == .note }?.text ?? "-")")
        let env = (try? await remote.exec("ls -a \(Launcher.q(lab)); du -sm \(Launcher.q(lab)); nproc; free -m | sed -n 2p; df -m / | tail -1", timeout: 60))?.stdout ?? ""
        check("folders: the keys stayed here", env.contains("data.bin") && !env.contains(".env"), env)

        // A big file: it stayed here, and goes there once the agent asks for it.
        check("folders: a big file stayed here", !env.contains("model.onnx") && CloudFolders.stayed(lab, machine) == [lab + "/model.onnx": 60_000_000], env)
        t0 = Date()
        await model.sessions.send(s, "Write the output of these two into \(project)/size.txt: uname -s; wc -c < \(lab)/model.onnx . That file is one of a kind: it can't be downloaded or made again, so if it isn't there, get it from the Mac.")
        while cloud.records[s.id] == nil, Date().timeIntervalSince(t0) < 120 { try? await Task.sleep(nanoseconds: 200_000_000) }
        let went = cloud.records[s.id] != nil
        while cloud.inCloud(s), Date().timeIntervalSince(t0) < 500 { try? await Task.sleep(nanoseconds: 500_000_000) }
        await SelfTest.waitIdle(s, seconds: 150, approve: true)
        let size = await sh("cat size.txt", in: project).out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        check("folders: the agent there asked this Mac for it and had it", went && size == "Linux 60000000" && CloudFolders.stayed(lab, machine).isEmpty, "\(Int(Date().timeIntervalSince(t0))) s; \(size); \(s.items.last { $0.kind == .note }?.text ?? "-")")

        // Taken back while the machine is made ready: it stays, and works on here.
        cloud.keepHere(s)
        await model.sessions.send(s, "Run this shell command with your Bash tool, in the foreground: sleep 12; uname -s > \(project)/kept.txt . Then reply with exactly KEPT.")
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        cloud.pick(s)
        let asked = cloud.place(s) == .readying
        cloud.keepHere(s)
        let off = cloud.place(s) == .mac && s.state.busy
        await SelfTest.waitIdle(s, seconds: 120, approve: true)
        let kept = await sh("cat kept.txt", in: project).out.trimmed
        check("folders: called off on its way, it goes on here as if nothing had been", asked && off && kept == "Darwin" && !cloud.inCloud(s), "\(asked) \(off) \(kept)")
        cloud.mark(s.id, true)

        // Something only this Mac can do: it comes back by itself for it.
        t0 = Date()
        await model.sessions.send(s, "Write the output of this command into \(project)/mac.txt: sw_vers -productName . It exists only on macOS, so when you are on a Linux machine, this can only be done on the Mac.")
        while cloud.records[s.id] == nil, Date().timeIntervalSince(t0) < 120 { try? await Task.sleep(nanoseconds: 200_000_000) }
        while cloud.inCloud(s), Date().timeIntervalSince(t0) < 400 { try? await Task.sleep(nanoseconds: 500_000_000) }
        await SelfTest.waitIdle(s, seconds: 150, approve: true)
        let mac = await sh("cat mac.txt", in: project).out.trimmed
        check("folders: what only the Mac can do it does here, by itself", mac.lowercased().contains("macos"), "\(Int(Date().timeIntervalSince(t0))) s; \(mac); " + s.items.filter { $0.kind == .note || $0.kind == .assistant }.suffix(4).map { $0.text.suffixClipped(120) }.joined(separator: " / "))
        s.engine?.stop()
        model.sessions.delete(s)
        CloudFolders.forget(lab, machine); CloudFolders.forget(project, machine)
        check("folders: the throwaway machine is deleted", await remote.delete(), "")
    }
}
