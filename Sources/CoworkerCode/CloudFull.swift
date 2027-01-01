import Foundation

/// A full disk on the cloud machine (31 Dec 2026). Two chats had filled it: the log of a third one broke off in the middle, its words "done" and
/// "0" were written empty, and this Mac, which couldn't read an empty word, said for good that it can't reach the machine. The agent had
/// ended its answer meanwhile, for nobody.
///
/// - The run's words are written whole or not at all, and again until there is room (`put` in the runner, with `room` to let go of first).
/// - Its log waits in the talker's memory and goes on where it stopped, so nothing of the answer is missing.
/// - An empty word from a run of an earlier build counts as "running", and with its process gone that is a run that was cut off (pollScript).
/// - The conversation's own file can have a line that Claude Code wrote only half and went on in: with that line lost the chat forgets all before it.
///   `mender` takes such a line apart again.
/// - Before it comes to that the agent hears that the disk is nearly full, and clears up what it made (the talker, `short`).
extension CloudHandoff {
    /// Mends the lines of a conversation that a full disk broke. Nothing is written when there is none.
    nonisolated static let mender = #"""
    # Coworker Code: mend.py CONVERSATION...
    import json, os, re, sys

    def read(b):
        try: m = json.loads(b)
        except ValueError: return None
        return m if isinstance(m, dict) else None

    def halves(b):
        """What can be saved of a broken line: a message written half, and one that begins in the middle of it."""
        out, tail = [], None
        for at in re.finditer(rb'\{"(?:parentUuid|type)":', b):
            if at.start() and read(b[at.start():]): tail = at.start(); break
        head = b if tail is None else b[:tail]
        # What follows the message itself is only for the screen.
        i = head.find(b',"toolUseResult":')
        if i > 0 and (read(head[:i] + b"}") or {}).get("uuid"): out.append(head[:i] + b"}")
        if tail is not None: out.append(b[tail:])
        return out

    for path in sys.argv[1:]:
        try:
            with open(path, "rb") as f: lines = f.read().split(b"\n")
        except OSError: continue
        out, broken, known, last = [], False, set(), None
        for l in lines:
            if not l.strip(): continue
            for part in [l] if read(l) else halves(l):
                m = read(part)
                u, up = m.get("uuid"), m.get("parentUuid")
                if broken and up and up not in known and last and not m.get("isSidechain"):
                    # The one before it is lost: it follows the last one that isn't.
                    part = part.replace(b'"parentUuid":"%s"' % up.encode(), b'"parentUuid":"%s"' % last.encode(), 1)
                if u:
                    known.add(u)
                    if not m.get("isSidechain"): last = u
                out.append(part)
            if not read(l): broken = True
        if not broken: continue
        try:
            with open(path + ".mended", "wb") as f: f.write(b"\n".join(out) + b"\n")
            os.replace(path + ".mended", path)
        except OSError:
            try: os.unlink(path + ".mended")
            except OSError: pass
    """#
}
