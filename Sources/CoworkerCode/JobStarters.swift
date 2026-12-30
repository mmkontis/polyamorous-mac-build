import SwiftUI

/// Three jobs to start from, offered on the Jobs page while there are none (the first-run setup asked for them until
/// build 48). + adds one as it is; its right-click opens it in the New Job form first.
struct JobStarter: Identifiable, Hashable {
    var title: String
    var prompt: String
    var schedule: Job.Schedule
    var hour: Int
    var minute = 0
    var id: String { title }
    var when: String { String(format: "%@ %02d:%02d", schedule == .weekdays ? "Weekdays" : "Daily", hour, minute) }

    static let all: [JobStarter] = [
        JobStarter(title: "Inbox summary",
                   prompt: "Summarize my email from the last 24 hours: what needs a reply from me, and what can wait. Keep it short. If nothing needs me, start with \"All clear\".",
                   schedule: .daily, hour: 9),
        JobStarter(title: "Repo check",
                   prompt: "Check the git repositories in ~/Projects: uncommitted work, branches not pushed, failing tests or builds, open pull requests waiting on me. Report only what needs me. If nothing does, start with \"All clear\".",
                   schedule: .weekdays, hour: 10),
        JobStarter(title: "Morning plan",
                   prompt: "Plan my day: today's calendar, open tasks, and anything left unfinished in yesterday's sessions. Five lines at most.",
                   schedule: .weekdays, hour: 8, minute: 30),
    ]

    /// The ones not there yet.
    static func left(_ jobs: [Job]) -> [JobStarter] { all.filter { s in !jobs.contains { $0.title == s.title } } }

    /// The real job it makes, in the Assistant's folder, on a provider that is connected.
    func job(cwd: String, provider: Provider) -> Job {
        var j = Job(title: title, prompt: prompt, cwd: cwd)
        j.provider = provider
        j.schedule = schedule
        j.hour = hour
        j.minute = minute
        return j
    }

    // MARK: checks (--units)

    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let made = all.map { $0.job(cwd: "/tmp/a", provider: .codex) }
        check("job starters: they become real jobs", made.map(\.summary) == ["Every day at 09:00", "Weekdays at 10:00", "Weekdays at 08:30"]
              && made.allSatisfy { $0.provider == .codex && $0.cwd == "/tmp/a" && $0.enabled }, made.map(\.summary).joined(separator: ", "))
        check("job starters: one that is there already isn't offered again", left([made[1]]).map(\.title) == ["Inbox summary", "Morning plan"] && left([]) == all && left(made).isEmpty, "")
        check("job starters: no long dashes", !all.flatMap { [$0.title, $0.prompt, $0.when] }.contains { $0.contains("\u{2014}") || $0.contains("\u{2013}") }, "")
    }
}

/// The starters as plain rows: what it does, when, and +.
struct JobStarters: View {
    /// Opens the New Job form with this job in it.
    var edit: (Job) -> Void
    @EnvironmentObject var jobs: JobStore
    static var under = ""        // the row drawn as under the pointer (pictures)

    var body: some View {
        VStack(spacing: 0) {
            ForEach(JobStarter.left(jobs.jobs)) { s in
                Row(starter: s) { jobs.upsert(job(s)) }
                    .contextMenu {
                        Button("Add") { jobs.upsert(job(s)) }
                        Button("Change It First…") { edit(job(s)) }
                    }
            }
        }
        .frame(maxWidth: 420)
        .padding(.horizontal, -10)      // the words line up with the page's title, the fill under the pointer hangs out
    }

    func job(_ s: JobStarter) -> Job {
        let m = AppModel.shared
        return s.job(cwd: m.workspaces.assistant?.path ?? Paths.home + "/.coworker-code/assistant",
                     provider: Provider.allCases.first { p in m.accounts.accounts(for: p).contains { $0.host == nil && m.accounts.isSignedIn($0.id) } } ?? .claude)
    }

    struct Row: View {
        let starter: JobStarter
        let add: () -> Void
        @State private var hovering = false
        private var lit: Bool { hovering || JobStarters.under == starter.title }

        var body: some View {
            Button(action: add) {
                HStack(spacing: 10) {
                    JobMark(size: 20)
                    Text(starter.title).font(.system(size: 13)).foregroundStyle(Theme.text1)
                    Spacer(minLength: 12)
                    Text(starter.when).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text3)
                    Image(systemName: "plus").font(.system(size: 13)).foregroundStyle(lit ? Theme.text1 : Theme.text2).frame(width: 16)
                }
                .padding(.horizontal, 10).frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(lit ? Theme.hover : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(starter.prompt)
            .accessibilityLabel("Add \(starter.title), \(starter.when)")
        }
    }
}
