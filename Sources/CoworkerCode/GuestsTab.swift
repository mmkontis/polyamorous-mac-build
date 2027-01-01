import SwiftUI

/// Accounts › Guests: one line to invite somebody, and everybody you let in with what is left of what you gave.
struct GuestsTab: View {
    @ObservedObject private var list = GuestList.shared
    @State private var email = ""
    @State private var seat = false
    @State private var dollars = "20"
    @State private var months = "1"

    init(email: String = "", seat: Bool = false) { _email = State(initialValue: email); _seat = State(initialValue: seat) }

    private var amount: Double? {
        guard let n = Double((seat ? months : dollars).replacingOccurrences(of: ",", with: ".").trimmed) else { return nil }
        return seat ? (n == n.rounded() && (1...24).contains(n) ? n : nil) : ((1...1000).contains(n) ? n : nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                invite
                Text(list.note?.text ?? about).font(.caption).foregroundStyle(list.note?.bad == true ? Theme.failed : list.note != nil ? Theme.text1 : Theme.text3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !list.guests.isEmpty {
                ListBox {
                    ForEach(Array(list.guests.enumerated()), id: \.element.id) { i, g in
                        GuestRow(guest: g, link: list.links[g.id])
                        if i < list.guests.count - 1 { Divider().padding(.leading, 14) }
                    }
                }
            }
        }
        // What they spend is seen while you look.
        .task { while !Task.isCancelled { await list.refresh(); try? await Task.sleep(for: .seconds(20)) } }
        .onChange(of: seat) { _, _ in list.note = nil }
        .onChange(of: email) { _, new in if !new.isEmpty { list.note = nil } }
    }

    private var about: String {
        seat ? "You add them on claude.ai once their address is confirmed. Claude bills the seat to your plan, a new one until it renews."
            : "Paid with your API credit, in their browser or the app for Mac. It stops by itself when the amount is used up."
    }

    private var invite: some View {
        HStack(spacing: 8) {
            TextField("", text: $email, prompt: Text("")).textFieldStyle(.plain).font(.system(size: 13)).hint("Their name and mail address, or nothing for a link", email.isEmpty)
                .onSubmit(go).accessibilityLabel("The guest's name and mail address")
            HStack(spacing: 0) { side("API credit", false); side("Claude seat", true) }
                .padding(2).background(Capsule().fill(Theme.text1.opacity(0.06)))
            HStack(spacing: 2) {
                if !seat { Text("$").foregroundStyle(Theme.text3) }
                TextField("", text: seat ? $months : $dollars).textFieldStyle(.plain).multilineTextAlignment(seat ? .trailing : .leading)
                    .frame(width: seat ? 18 : 34).onSubmit(go).accessibilityLabel(seat ? "Months" : "Dollars")
                if seat { Text(months.trimmed == "1" ? "month" : "months").foregroundStyle(Theme.text3) }
            }
            .font(.system(size: 12).monospacedDigit()).padding(.horizontal, 9).frame(height: 24)
            .background(Capsule().fill(Theme.text1.opacity(0.06)))
            .help(seat ? "For how long: 1 to 24 months" : "What they may use, at the API's prices: $1 to $1000")
            Button(list.busy ? "Wait…" : email.trimmed.isEmpty ? "Copy Link" : "Invite", action: go).buttonStyle(InkButtonStyle(height: 28))
                .disabled(list.busy || amount == nil)
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke))
    }

    private func side(_ name: String, _ on: Bool) -> some View {
        Button { seat = on } label: {
            Text(name).font(.caption.weight(.medium)).foregroundStyle(seat == on ? Theme.text1 : Theme.text3).fixedSize()
                .padding(.horizontal, 9).frame(height: 20)
                .background(Capsule().fill(Theme.text1.opacity(seat == on ? 0.12 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).accessibilityAddTraits(seat == on ? .isSelected : [])
    }

    private func go() {
        guard let amount, !list.busy else { return }
        let typed = email.trimmed, to = Guest.read(typed)
        Task { if await list.invite(name: to.name, email: to.email, seat: seat, amount: amount), email.trimmed == typed { email = "" } }
    }
}

struct GuestRow: View {
    let guest: Guest
    let link: String?
    private var list: GuestList { .shared }
    @Environment(\.narrowPage) private var narrow
    @State private var renaming = false
    @State private var name = ""

    var body: some View {
        let g = guest, past = g.state == .ended || g.state == .late
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text(g.title).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle).help(g.email ?? "")
                Text(g.words()).font(.caption).foregroundStyle(g.out || g.over ? Theme.failed : Theme.text3).lineLimit(1).help(g.words())
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            if !g.seat, g.state == .open { Text(Guests.money(g.budget)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text2) }
            else if !g.seat, !past { CreditBar(left: g.budget > 0 ? g.left / g.budget * 100 : 0, words: "\(Guests.money(g.left)) of \(Guests.money(g.budget)) left", bar: narrow ? 0 : 56) }
            if g.out { Button("Add $20") { list.more(g, 20) }.controlSize(.small).disabled(g.budget >= 1000) }
            else if g.seat, g.state == .came { Button(g.over ? "Take Back" : "Give Seat") { give() }.controlSize(.small).help(g.over ? "Opens your plan's members on claude.ai" : "Copies their address and opens your plan's members on claude.ai") }
            else if g.state == .open, let link { Button("Copy Link") { list.copy(link); list.say("Link copied.") }.controlSize(.small) }
            Menu {
                if !g.seat, !past { ForEach([5.0, 20, 50], id: \.self) { n in Button("Add \(Guests.money(n))") { list.more(g, n) }.disabled(g.budget >= 1000) }; Divider() }
                if let e = g.email { Button("Copy Address") { list.copy(e) } }
                Button(g.name == nil ? "Name…" : "Rename…") { name = g.name ?? ""; renaming = true }
                Button(past ? "Remove from List" : g.state == .open ? "Take Back Invite" : "End Now", role: .destructive) { list.end(g) }
            } label: { Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).frame(width: 18, height: 18) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for \(g.email == nil && g.name == nil ? "this link" : g.title)")
                .alert("Name", isPresented: $renaming) {
                    TextField("Name", text: $name)
                    Button("Save") { list.rename(g, name) }
                    Button("Cancel", role: .cancel) {}
                }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .opacity(past ? 0.55 : 1)
    }

    private func give() {
        if !guest.over, let e = guest.email { list.copy(e) }
        Browsers.open(Guests.members)
    }
}

/// What is left of an amount: a bar and the dollars.
struct CreditBar: View {
    let left: Double
    let words: String
    var bar: CGFloat = 56

    var body: some View {
        let tone = LimitTone(left)
        HStack(spacing: 8) {
            if bar > 0 {
                ZStack(alignment: .leading) {
                    Capsule().fill(tone == .out ? tone.color.opacity(0.35) : Theme.text1.opacity(0.1))
                    if tone != .out { Capsule().fill(tone.color).frame(width: max(4, bar * min(1, left / 100))) }
                }
                .frame(width: bar, height: 5)
            }
            Text(words).font(.system(size: 12).monospacedDigit()).foregroundStyle(tone == .out ? tone.color : Theme.text1).fixedSize()
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(words)
    }
}
