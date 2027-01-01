import AppKit
import SwiftUI

/// How far runs elsewhere are, and where commands go (RunProgress.swift, GPURuns.swift).
@MainActor
enum GPURunTests {
    static let gpu = MachineGPU(index: 0, name: "NVIDIA GH200 144G HBM3e", use: 98, memory: 61_000, memoryTotal: 97_000, heat: 64, watts: 512, wattsMost: 900)
    static let sending = CloudComputer.Run(id: "101200-ab12", what: "Running the tests", began: Date().addingTimeInterval(-9), machines: 3, lines: ["3 x 8 processors, 24 GiB"],
                                           progress: RunProgress.of(["stage": "sending", "done": 24_600_000, "total": 40_200_000, "rate": 2_400_000, "machines": 3]))
    /// A training, one that only waits, and an upload.
    static let shown: [CloudComputer.Run] = {
        let steps = (1...20).map { "epoch 3/8 step \(4300 + $0 * 10)/12000 loss \(String(format: "%.3f", 0.52 - Double($0) * 0.004)) lr 2.0e-4" }
        return [.init(id: "job-47171", what: "voice-v3", began: Date().addingTimeInterval(-4320), lines: steps, kind: .gpu, name: "Lab", cards: [gpu, gpu], progress: RunProgress.of(lines: steps)),
                .init(id: "b", what: "Generate the samples", began: Date().addingTimeInterval(-48), lines: [], kind: .gpu, name: "Box", cards: [gpu]),
                .init(id: "c", what: "Upload the checkpoint", began: Date().addingTimeInterval(-31), lines: ["model.safetensors:  45%|████▌     | 1.53G/3.40G [02:05<02:33, 12.2MB/s]"], kind: .upload, name: "Cloudflare R2",
                      progress: RunProgress.of(lines: ["model.safetensors:  45%|████▌     | 1.53G/3.40G [02:05<02:33, 12.2MB/s]"]))]
    }()

    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        // The cloud computers' own file.
        func far(_ j: JSON) -> String { RunProgress.of(j).map { $0.words + ($0.part.map { " [\(Int($0 * 100))]" } ?? "") } ?? "none" }
        let said = [["stage": "starting", "machines": 2], ["stage": "sending", "done": 0, "total": 0], ["stage": "sending", "done": 900_000, "total": 950_000], ["stage": "sending", "done": 2_500_000_000.0, "total": 5_000_000_000.0, "rate": 12_000_000], ["stage": "setup"],
                    ["stage": "running"], ["stage": "running", "percent": 41.5], ["stage": "running", "usual": 130], ["stage": "running", "tests": ["done": 23, "files": 4] as JSON], ["stage": "running", "tests": ["done": 0, "files": 2] as JSON],
                    ["stage": "running", "tests": ["done": 30, "total": 30, "guess": false] as JSON], ["stage": "running", "tests": ["done": 400, "total": 354, "guess": true] as JSON], ["stage": "fetching", "done": 12_000_000], ["stage": "over"]].map { far($0 as JSON) }
        check("progress: of a cloud computer, in words", said == ["Starting the computers", "Uploading", "Uploading 900 of 950 KB [94]", "Uploading 2.5 of 5.0 GB · 12.0 MB/s [50]", "Installing what it needs", "none", "41% [41]", "Takes about 2m 10s as a rule", "23 tests", "2 test files",
              "30 of 30 tests [100]", "400 tests [98]", "Bringing the results back · 12.0 MB", "none"], "\(said)")
        check("progress: big numbers can be read", RunProgress.count(3151) == "3,151" && RunProgress.count(1_234_567) == "1,234,567" && RunProgress.count(7) == "7", RunProgress.count(1_234_567))

        // What trainings and uploads print.
        func lines(_ l: String...) -> String { RunProgress.of(lines: l).map { $0.words + ($0.part.map { " [\(Int($0 * 100))]" } ?? "") } ?? "none" }
        let tqdm = lines("loading", " 45%|████▌     | 4500/10000 [12:00<14:40, 6.25it/s, loss=0.41]"), own = lines("step 1100/10000 loss 0.52", "Epoch 3/8 | step 1,200/10,000 | train loss: 0.4100 | 2.1 it/s"), keras = lines("{'loss': 1.25, 'learning_rate': 2e-05, 'epoch': 0.4}")
        check("progress: a training's steps, its loss and what is left", tqdm == "Step 4,500 of 10,000 · loss 0.41 · 14:40 left [45]" && own == "Step 1,200 of 10,000 · epoch 3 of 8 · loss 0.4100 [12]" && keras == "Loss 1.25", "\(tqdm) / \(own) / \(keras)")
        let rsync = lines("model.pt", "    734,003,200  45%   11.20MB/s    0:01:12"), rclone = lines("Transferred:   \t    1.200 GiB / 3.400 GiB, 35%, 12.3 MiB/s, ETA 3m2s"), aws = lines("Completed 256.0 MiB/3.4 GiB (11.0 MiB/s) with 1 file(s) remaining"), hf = lines("model.safetensors:  45%|████▌     | 1.53G/3.40G [02:05<02:33, 12.2MB/s]")
        check("progress: an upload's bytes", rsync == "45% · 11.20 MB/s [45]" && rclone == "1.3 of 3.7 GB · 12.3 MiB/s · 3m2s left [35]" && aws == "0.3 of 3.7 GB · 11.0 MiB/s [7]" && hf == "1.5 of 3.4 GB · 12.2 MB/s · 02:33 left [45]", "\(rsync) / \(rclone) / \(aws) / \(hf)")
        check("progress: nothing is made up", lines("loading the model", "listening on 8080", "see 12/31 for more") == "none" && lines() == "none", lines("see 12/31 for more"))

        // Where commands go.
        var lab = Machine(), box = Machine()
        (lab.name, lab.host, lab.user, box.name, box.host) = ("Lab", "login.example.org", "me", "Box", "box")
        let names = GPURuns.aliases("Host *\n  User x\nHost lab other\n  HostName login.example.org\nHost = box\n  HostName=203.0.113.7\n")
        check("gpu: the short names of addresses", names == ["lab": "login.example.org", "other": "login.example.org", "box": "203.0.113.7"], "\(names)")
        func way(_ c: String) -> String { GPURuns.way(c, [lab, box], names).map { ($0.upload ? "up " : "") + $0.name } ?? "none" }
        let gpu = ["ssh -i ~/.ssh/key me@login.example.org 'sbatch train.sbatch'", "cd x && ssh lab \"squeue -u me\" | tail", "ssh root@203.0.113.7 -p 40022 'python train.py'", "modal run train.py --steps 100", "ssh other 'bash -s' <<'E'\nscp a b:c\nE", "rsync -a lab:/out/ ./out/"].map(way)
        check("gpu: a command that goes to a machine of yours, or rents a card", gpu == ["Lab", "Lab", "Box", "Modal", "Lab", "Lab"], "\(gpu)")
        let up = ["rsync -az --progress ./model/ me@login.example.org:/data/", "scp -P 22 a.bin root@198.51.100.4:/tmp/", "tok run KEY -- npx wrangler r2 object put files/a --file a.bin", "aws s3 cp a.bin s3://files/a.bin", "./r2.sh s3 cp --quiet out/a.bin s3://files/a.bin", "rclone copy -P ./out r2:files", "hf upload me/model ./out", "gsutil -m cp -r out gs://files/"].map(way)
        check("gpu: an upload, and where to", up == ["up Lab", "up 198.51.100.4", "up Cloudflare R2", "up S3", "up Cloudflare R2", "up r2", "up Hugging Face", "up Google Cloud"], "\(up)")
        let none = ["npm test", "ssh me@198.51.100.9 uptime", "aws s3 cp s3://files/a.bin .", "rsync -a ./a/ ./b/", "echo modal", "cat > x.py <<'E'\nssh lab\nmodal run x\nE", "gsutil cp gs://files/a .", "git push"].map(way)
        check("gpu: nothing else is one", none.allSatisfy { $0 == "none" }, "\(none)")

        // As agents write them: the address in a name, and after a text that is handed over.
        let named = ["S=\"ssh -i ~/.ssh/key -o BatchMode=yes me@login.example.org\"; $S 'squeue -u me'", "S=(ssh -i k me@login.example.org)\n\"${S[@]}\" 'tail -n 5 out.log'", "K=\"-o BatchMode=yes\"; H=me@login.example.org\nssh ${=K} $H \"uptime\"",
                     "cat > job.sh <<'E'\n#SBATCH --gres=gpu:1\npython train.py\nE\nscp job.sh me@login.example.org:/work/ && ssh me@login.example.org 'sbatch /work/job.sh'", "export H=login.example.org; ssh -T \"me@$H\" 'bash -s' <<EOF\nsbatch x\nEOF",
                     "H=me@login.example.org P=/data; rsync -a ./out/ $H:$P/", "H=login.example.org; rsync -a \"$H:/out/\" ./out/", "for i in 1 2; do ssh me@login.example.org uptime; done"].map(way)
        check("gpu: also when the address has a name, or comes after a text", named == ["Lab", "Lab", "Lab", "up Lab", "Lab", "up Lab", "Lab", "Lab"], "\(named)")
        let still = ["S=\"npm test\"; $S", "H=login.example.org; echo $H", "cat > x <<'E'\nS=\"ssh lab\"\nE\n$S", "A=$A; B=$B; $A $B", "ssh $NOBODY uptime", "cat <<< \"ssh lab\"", "grep -rn \"ssh lab\" notes", "git commit -m \"ssh lab works\""].map(way)
        check("gpu: a name alone makes none", still.allSatisfy { $0 == "none" }, "\(still)")

        let both = ["ssh lab 'mkdir -p /data'; rsync -a ./out/ me@login.example.org:/data/", "rsync -a ./out/ lab:/data/ && ssh lab 'sbatch x'", "rsync -a ./out/ lab:/data/", "ssh lab uptime; npm test"]
            .map { GPURuns.way($0, [lab, box], names) }.map { "\($0?.upload == true ? "up" : "there"), \($0?.later ?? "no more")" }
        check("gpu: a command that uploads and works there knows both", both == ["there, Lab", "up, Lab", "up, no more", "there, no more"], "\(both)")
        uploads(check)

        // The chat: its mark, and the numbers of its jobs.
        GPURuns.pretended = [lab]
        defer { GPURuns.pretended = nil }
        let s = AgentSession(provider: .claude, title: "unit: gpu", accountId: "", cwd: "/tmp")
        func ran(_ c: String, _ out: String? = nil) -> TItem {
            var t = ChecklistTests.call("Bash", JSONText.encode(["command": c, "description": "Train the voice"] as JSON), out: out ?? "")
            if out == nil { t.status = "running" }
            return t
        }
        s.items = [TItem(kind: .user, text: "go"), ran("ssh me@login.example.org 'python train.py'")]
        s.state = .running
        let trains = Activity.describe(s, elapsed: 3)
        s.items[1] = ran("rsync -a ./data/ me@login.example.org:/data/")
        let sends = Activity.describe(s, elapsed: 3)
        check("gpu: its working line has the card and the cloud, an upload the page that rises", trains.page == .cloudGPU && trains.words == "Train the voice" && sends.page == .toCloud && sends.verb == "Uploading", "\(trains.page) \(sends.page)")
        s.state = .idle
        check("gpu: a chat without a job looks at no machine", GPURuns.spoken(s).isEmpty && !GPURuns.may(s), "")
        s.items += [ran("./cluster.sh train", "Submitted batch job 47171"), ran("ssh me@login.example.org 'squeue -u me'", "47171 RUNNING voice\n47188 RUNNING other"), ran("ssh me@login.example.org 'sacct -j 47160'", "47160 COMPLETED"), ran("git log", "Submitted nothing 12345")]
        check("gpu: its jobs are those it handed in or asked about, not all that a list shows", GPURuns.spoken(s) == [lab.id: ["47171", "47160"]] && GPURuns.may(s), "\(GPURuns.spoken(s).values.map { $0.sorted() })")

        s.items.append(ran("S=\"ssh me@login.example.org\"; $S 'tail -n 3 /work/voice-47210.out; cat /work/a/2026/x'", "step 1"))
        check("gpu: a job is found by the number in the name of its log", GPURuns.spoken(s)[lab.id]?.contains("47210") == true, "\(GPURuns.spoken(s).values.map { $0.sorted() })")

        // What a command prints that the agent waits for.
        let fm = FileManager.default, real = GPURuns.temporary, place = fm.temporaryDirectory.appendingPathComponent("gpu-\(UUID().uuidString)"), chat = "chat-1", began = Date()
        let tasks = place.appendingPathComponent("-a-project/\(chat)/tasks")
        GPURuns.temporary = place.path
        defer { GPURuns.temporary = real; try? fm.removeItem(at: place) }
        let noFolder = GPURuns.output(chat, began)
        try? fm.createDirectory(at: tasks, withIntermediateDirectories: true)
        try? Data("step 10/100 loss 0.9\nstep 20/100 loss 0.8\n".utf8).write(to: tasks.appendingPathComponent("b1.output"))
        try? Data("step 90/100".utf8).write(to: tasks.appendingPathComponent("b1.txt"))
        let one = GPURuns.output(chat, began), seed = GPURuns.Seed(id: "x", what: "Train the voice", name: "Lab", upload: false, file: nil, folder: chat, began: began, cards: [])
        let seen = GPURuns.read(seed)?.progress?.words, late = GPURuns.output(chat, began.addingTimeInterval(-60)), other = GPURuns.output("chat-2", began), out = GPURuns.output("../chat-1", began)
        try? Data("step 1/5".utf8).write(to: tasks.appendingPathComponent("b2.output"))
        check("gpu: what a command prints while the agent waits for it", one?.hasSuffix("/tasks/b1.output") == true && seen == "Step 20 of 100 · loss 0.8", "\(one ?? "none") / \(seen ?? "none")")
        check("gpu: of two that began together none is taken for the other", noFolder == nil && late == nil && other == nil && out == nil && GPURuns.output(chat, began) == nil, "")

        // What the cluster says of them.
        var r = MachineReading()
        for l in ["s|-|slurm", "h|47171|gn01|aarch64|72|", "g|47171|0, NVIDIA GH200 144G HBM3e, 97, 61000, 97000, 60, 500, 900", ".|47171", "o|47171|\u{1B}[32mstep 900/1000 | loss 0.3\u{1B}[0m", "o|47171|", "o|47171|step 950/1000 | loss 0.2", "O|47171",
                  "j|-|47171|RUNNING|1:12:00|2-00:00:00|1|gres:gpu:1|gn01|2027-01-01T00:00:00|voice-v3", "j|-|47188|RUNNING|0:10|1:00:00|1|gres:gpu:1|gn02|2027-01-01T00:00:00|other", "j|-|47190|PENDING|0:00|1:00:00|1|gres:gpu:1|(Resources)|N/A|next",
                  "j|-|47191|PENDING|0:00|1:00:00|1|gres:gpu:1|(JobHeldUser)|N/A|held", "j|-|47192|PENDING|0:00|1:00:00|1|gres:gpu:1|(Dependency)|N/A|after"] { _ = r.take(l) }
        let early = r.listed
        _ = r.take("J|-|2027-01-01T01:12:00")
        let now = Date(), jobs = GPURuns.jobs(r, ["47171", "47190"], "Lab", now: now)
        check("gpu: a job of the chat on a cluster, how far it is and how busy its card", !early && r.listed && jobs.count == 2 && jobs[0].title(false) == "voice-v3 on Lab · GH200" && jobs[0].title(true) == "On Lab · GH200" && jobs[0].news == "Step 950 of 1,000 · loss 0.2 · 97% busy" && jobs[0].lines.count == 2
              && abs(jobs[0].began.timeIntervalSince(now) + 4320) < 1, jobs.map { $0.title(false) + ": " + ($0.news ?? "none") }.joined(separator: " / "))
        check("gpu: one in line says that it waits", jobs.last?.news == "Waiting for a free GPU" && jobs.last?.mark == .cloudGPU, jobs.last?.news ?? "none")
        let others = GPURuns.jobs(r, ["47191", "47192"], "Lab", now: now).map { $0.what + ": " + ($0.news ?? "none") }
        check("gpu: one on hold isn't shown, and one that waits for another says so", others == ["after: Waiting for the job before it"], "\(others)")
        _ = r.take("J|-|2027-01-01T01:13:00")
        check("gpu: what one printed goes with it", r.printed.isEmpty && GPURuns.jobs(r, ["47171"], "Lab").isEmpty, "")

        // The parts of an array have numbers of their own, and the one they were handed in under.
        var parts = MachineReading()
        for l in ["s|-|slurm", "j|-|47301=47300|RUNNING|0:20:00|1:00:00|1|gres:gpu:1|gn01|2027-01-01T00:00:00|sweep", "j|-|47302=47300|RUNNING|0:20:00|1:00:00|1|gres:gpu:1|gn02|2027-01-01T00:00:00|sweep",
                  "j|-|47300=47300|PENDING|0:00|1:00:00|1|gres:gpu:1|(Resources)|2027-01-01T03:00:00|sweep", "j|-|47400=47400|RUNNING|0:20:00|1:00:00|1|gres:gpu:1|gn03|2027-01-01T00:00:00|a=b|c", "J|-|2027-01-01T01:00:00"] { _ = parts.take(l) }
        let sweep = GPURuns.jobs(parts, ["47300"], "Lab", now: now), single = GPURuns.jobs(parts, ["47400"], "Lab", now: now)
        check("gpu: the parts of an array are one line", sweep.count == 1 && sweep[0].what == "sweep, 2 at once" && sweep[0].id == "job-47300" && parts.jobs.first { !$0.running }?.starts != nil, "\(sweep.map { $0.id + " " + $0.what })")
        check("gpu: a job's own number and its name stay whole", single.count == 1 && single[0].what == "a=b|c" && single[0].id == "job-47400", "\(single.map { $0.id + " " + $0.what })")

        // The bar.
        let bar = RunBarView()
        bar.frame = NSRect(x: 0, y: 0, width: 200, height: 3)
        bar.layoutSubtreeIfNeeded()
        bar.show(0); let begun = bar.wide
        bar.show(0.25)
        check("progress: the bar is as long as its part", begun == 3 && abs(bar.wide - 50) < 0.1, "\(begun) \(bar.wide)")
    }

    /// What an upload sent, counted by the Mac (SentBytes.swift).
    private static func uploads(_ check: (String, Bool, String) -> Void) {
        func sends(_ c: String) -> Bool { SentBytes.sends(c.components(separatedBy: " ")) }
        let yes = ["rsync -a ./out/ me@there:/data/", "/usr/bin/scp -P 22 a.bin there:/tmp/", "node /x/node_modules/wrangler/bin/wrangler.js r2 object put files/a --file a.bin", "python3 /opt/bin/aws s3 cp a.bin s3://files/a --endpoint-url https://s3.example.org", "aws s3 sync out s3://files/out",
                   "rclone copy -P ./out r2:files", "python /x/bin/hf upload me/model ./out", "curl -s -T a.bin https://files.example.org/a"].filter { !sends($0) }
        let no = ["zsh -c rsync -a ./out/ there:/data/", "rsync -a there:/data/ ./out/", "rsync -a ./a/ ./b/", "scp there:/a.bin .", "aws s3 cp s3://files/a . --endpoint-url https://s3.example.org", "aws s3 cp --quiet s3://files/a s3://files/b", "rclone copy r2:files ./out", "wrangler deploy", "wrangler r2 object get files/a",
                  "ssh there uptime", "curl -s https://example.org", "hf download me/model", "node server.js", ""].filter(sends)
        check("upload: the program that sends is known by its arguments", yes.isEmpty && no.isEmpty, "missed \(yes), wrong \(no)")

        let fm = FileManager.default, place = fm.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString)"), here = place.path
        try? fm.createDirectory(at: place.appendingPathComponent("out"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: place) }
        for (n, size) in [("a.bin", 3_000_000), ("b.bin", 1_500_000), ("key", 400)] { try? Data(count: size).write(to: place.appendingPathComponent(n)) }
        func load(_ c: String) -> String { let l = SentBytes.load(c.components(separatedBy: " "), in: here); return l.files.joined(separator: ", ") + " = " + (l.bytes.map { "\(Int($0))" } ?? "unknown") }
        let loads = ["scp -i key -P 22 a.bin \(here)/b.bin there:/tmp/", "rsync -a a.bin out/ there:/data/", "scp -r out there:/tmp/", "wrangler r2 object put files/a --file a.bin", "python3 /bin/aws s3 cp a.bin s3://files/a", "aws s3 sync out s3://files/out", "scp -C a.bin there:/tmp/", "scp gone.bin there:/tmp/"].map(load)
        check("upload: what it sends, and how much where all of it goes", loads == ["a.bin  3.0 MB, b.bin  1.5 MB = 4500000", "a.bin  3.0 MB, out/ = unknown", "out/ = unknown", "a.bin  3.0 MB = 3000000", "a.bin  3.0 MB = 3000000", "out/ = unknown", "a.bin  3.0 MB = unknown", " = unknown"], "\(loads)")

        let read = SentBytes.read(",bytes_out,\nssh.5241,930426,\nA Program, 1.0.77,12,\nnothing\n")
        check("upload: what macOS counted, by program", read == [5241: 930_426, 77: 12], "\(read)")

        // One file after the other, each with a program of its own.
        let t = Date()
        var tally = SentBytes.Tally()
        (tally.files, tally.all) = (["a.bin"], 10_000_000)
        let begun = tally.add(["1": 900], tops: ["1"], at: t), one = tally.add(["1": 4_000_900], tops: ["1"], at: t.addingTimeInterval(2)), pause = tally.add([:], tops: [], at: t.addingTimeInterval(3)), two = tally.add(["2": 1_000_000], tops: ["2"], at: t.addingTimeInterval(4))
        check("upload: it adds up, as fast as in the last seconds", begun == nil && one?.progress?.words == "4.0 of 10.0 MB · 2.0 MB/s · 2s left" && one?.on == true && pause?.on == false && pause?.done == 4_000_900 && two?.all == nil && two?.progress?.words == "5.0 MB sent · 1.2 MB/s" && two?.progress?.part == nil,
              "\(one?.progress?.words ?? "none") / \(two?.progress?.words ?? "none")")
        check("upload: what goes over the line is more than the file, and the bar isn't full before the end", RunProgress.sent(10_200_000, 10_000_000, 1_000_000) == RunProgress(words: "10.0 of 10.0 MB · 1.0 MB/s", part: 0.99), RunProgress.sent(10_200_000, 10_000_000, 1_000_000)?.words ?? "none")

        // A real one, to this Mac itself.
        func run(_ path: String, _ args: [String]) -> Process {
            let p = Process()
            (p.executableURL, p.arguments, p.currentDirectoryURL) = (URL(fileURLWithPath: path), args, place)
            (p.standardInput, p.standardOutput, p.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
            try? p.run()
            return p
        }
        let port = Int.random(in: 42_000...48_000), began = Date(), ear = run("/usr/bin/nc", ["-l", "127.0.0.1", "\(port)"])
        Thread.sleep(forTimeInterval: 0.3)
        let shell = run("/bin/sh", ["-c", "curl -s --max-time 9 --limit-rate 900K -H Expect: -T a.bin http://127.0.0.1:\(port)/a; true"])
        var seen: SentBytes.Sent?
        for _ in 0..<12 where (seen?.done ?? 0) < 300_000 {
            Thread.sleep(forTimeInterval: 0.25)
            seen = SentBytes.look("unit", root: shell.processIdentifier, began: began, every: 0)
        }
        ProcStats.signalTree(shell.processIdentifier, SIGTERM)
        ear.terminate()
        check("upload: a real one is seen as it goes", seen.map { $0.done >= 300_000 && $0.done < 3_300_000 && $0.all == 3_000_000 && $0.files == ["a.bin  3.0 MB"] && $0.on } == true, "\(String(describing: seen))")
    }
}
