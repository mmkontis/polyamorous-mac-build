import Foundation

/// A chat that works in the cloud gets a file from this Mac when it needs it (31 Dec 2026). Big files don't go along, for most of the time
/// they are models anybody can download, and only the agent finds out which of them it can't do without.
///
/// It runs `bring.sh` with the path. That leaves a question beside the run, which this Mac sees with its next look at the run, three
/// seconds later at most, and answers with the file. With the Mac asleep the script says so after nine minutes, and can be run again.
extension CloudHandoff {
    func bring(_ id: UUID) async {
        guard !bringing.contains(id), let r = records[id], let remote = remoteFor(r), let s = AppModel.shared.sessions.session(id) else { return }
        bringing.insert(id)
        defer { bringing.remove(id) }
        let want = Self.runsDir + "/" + r.sid + "/want", q = Launcher.q
        let ask = "cd \(q(want)) 2>/dev/null && for f in *.ask; do [ -e \"$f\" ] && printf '%s %s\\n' \"${f%.ask}\" \"$(head -c 4000 \"$f\" | tr -d '\\n')\"; done"
        guard let list = try? await remote.exec(ask, timeout: 30).stdout else { return }
        let roots = [r.git?.root].compactMap { $0 } + (r.folders ?? [])
        for line in list.split(separator: "\n") {
            let two = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard two.count == 2, two[0].allSatisfy(\.isHexDigit) else { continue }
            var said: String
            do {
                let size = try await CloudFolders.bring(two[1], roots: roots, remote) { sent, of in
                    // Its run is over, or it comes back.
                    guard let now = self.records[id], now.recalled != true, now.stopped != true else { throw TakenBack() }
                    if of > 20_000_000 { s.banner = "Sending \(CloudFolders.short(two[1])) to the cloud: \(Self.mb(sent, of))" }
                }
                said = "Here: \(two[1]) (\(size / 1_000_000) MB)"
            } catch { said = "Not here: \(two[1]): \(error.localizedDescription.clipped(200))" }
            guard records[id] != nil else { return }
            let to = want + "/" + two[0]
            guard (try? await remote.put(to + ".new", Data(said.utf8))) != nil else { return }
            _ = try? await remote.exec("mv -f \(q(to + ".new")) \(q(to + ".said")) && rm -f \(q(to + ".ask"))", timeout: 30)
        }
    }

    /// Asks this Mac for files and waits until they are there, or until it hears why not. Nine minutes at most: a command of Claude's may take ten.
    nonisolated static let bringer = #"""
    #!/bin/bash
    # Coworker Code: asks the Mac for files that stayed there, and waits until they are here.
    W="$HOME/.coworker-cloud/$1/want"; shift; mkdir -p "$W"; ids=(); code=0
    for p in "$@"; do
      case "$p" in /*) ;; *) p="$PWD/$p";; esac
      i=$(printf %s "$p" | sha256sum | cut -c1-16); ids+=("$i")
      # One that came since it was asked for the last time.
      if grep -q '^Here' "$W/$i.said" 2>/dev/null && [ -e "$p" ]; then continue; fi
      rm -f "$W/$i.said"
      if [ ! -e "$W/$i.ask" ]; then printf %s "$p" > "$W/$i.tmp"; mv -f "$W/$i.tmp" "$W/$i.ask"; fi
    done
    end=$(($(date +%s) + ${CC_WAIT:-540}))
    for i in "${ids[@]}"; do
      while [ ! -s "$W/$i.said" ] && [ "$(date +%s)" -lt "$end" ]; do sleep 1; done
      if [ -s "$W/$i.said" ]; then cat "$W/$i.said"; echo; grep -q '^Here' "$W/$i.said" || code=1
      else echo "Not here yet: $(cat "$W/$i.ask" 2>/dev/null). It is on its way, or the Mac sleeps. Run this again to go on waiting."; code=1; fi
    done
    exit $code
    """#
}
