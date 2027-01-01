import Foundation

/// Checks of the simulators in the chat (PhoneLive.swift, PhoneStand.swift), with --units: which phones a tag means, how a stream is cut, what goes
/// to a phone and how large it stands. No simulator is started or asked.
@MainActor
enum PhoneLiveTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        tags(check)
        stream(check)
        hands(check)
        frames(check)
    }

    private static func tags(_ check: (String, Bool, String) -> Void) {
        let udid = "106A37CA-6289-4F66-8510-0FFB418CDE19"
        func one(_ tag: String) -> ArtifactRef? {
            let l = Artifacts.pieces(tag).compactMap { p -> ArtifactRef? in if case .file(_, let r) = p { return r }; return nil }
            return l.count == 1 ? l[0] : nil
        }
        let both = one("<artifact kind=\"simulator\" ids=\"\(udid)|emulator-5554\" title=\"Checkout\"/>")
        check("simulator: a tag names its phones in order", both?.widget == .simulator && both?.phones == [udid, "emulator-5554"] && both?.name == "Checkout", "\(both?.phones ?? [])")
        check("simulator: an iPhone goes by its UDID or model, all else is Android", !PhoneTag.android(udid) && !PhoneTag.android("iPhone 17 Pro") && !PhoneTag.android("booted")
              && PhoneTag.android("emulator-5554") && PhoneTag.android("Pixel_9"), "")
        check("simulator: without a name the iPhone that runs, both are both, four at most", one(#"<artifact kind="simulator"/>"#)?.phones == ["iphone"]
              && PhoneTag.ids(["device": "both"]) == ["iphone", "android"] && PhoneTag.ids(["ids": "a|b, c|a|d|e"]) == ["a", "b", "c", "d"], "")
        check("simulator: one without a title is called what it is", one(#"<artifact kind="emulator" id="emulator-5554"/>"#)?.name == "Android emulator", "")
        check("simulator: it can stand beside the chat and smaller", both.map { FileKind.of($0) == .widget && FileFits.sized($0) } == true, "")

        let json = #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-2":[{"udid":"A","name":"Shop","state":"Shutdown","isAvailable":true,"deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-16e"},{"udid":"B","name":"iPhone 17","state":"Booted","isAvailable":true,"deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17"},{"udid":"C","name":"Old","state":"Shutdown","isAvailable":false}]}}"#
        let all = PhoneTools.iphones(json)
        check("simulator: those that run come first, those that can't aren't there", all.map(\.key) == ["B", "A"] && all.map(\.model) == ["iPhone-17", "iPhone-16e"] && all[0].on && !all[1].on, "\(all)")
        check("simulator: an emulator that isn't ready yet isn't there", PhoneTools.androids("List of devices attached\nemulator-5554\tdevice\nemulator-5556\toffline\n\n") == ["emulator-5554"], "")
    }

    private static func stream(_ check: (String, Bool, String) -> Void) {
        let bytes: [UInt8] = [0, 0, 0, 1, 0x67, 1, 2, 0, 0, 0, 1, 0x68, 3, 0, 0, 1, 0x65, 9, 0, 0, 3, 1, 8, 0, 0, 0, 1, 0x41, 7, 7]
        let want: [[UInt8]] = [[0x67, 1, 2], [0x68, 3], [0x65, 9, 0, 0, 3, 1, 8]], last: [UInt8] = [0x41, 7, 7]
        var wrong: [Int] = []
        for size in 1...bytes.count {
            var v = VideoUnits(), got: [[UInt8]] = []
            for i in stride(from: 0, to: bytes.count, by: size) { Array(bytes[i..<min(i + size, bytes.count)]).withUnsafeBytes { got += v.add($0) } }
            if got != want || v.rest() != last { wrong.append(size) }
        }
        check("simulator: a stream is cut into the same pictures however it arrives", wrong.isEmpty, "\(wrong)")
        var v = VideoUnits()
        check("simulator: nothing held is nothing", v.rest() == nil && [UInt8]([5, 5, 5]).withUnsafeBytes { v.add($0) }.isEmpty && v.rest() == nil, "")
        check("simulator: Android records 1,600 high at most", PhoneStream.asked(.init(width: 1080, height: 2400)) == "720x1600" && PhoneStream.asked(.init(width: 2400, height: 1080)) == "1600x720"
              && PhoneStream.asked(.init(width: 320, height: 640)) == "320x640", PhoneStream.asked(.init(width: 1080, height: 2400)))
    }

    /// Speaks as an emulator does on its line, and gives back what was said to it.
    private static func emulator(_ use: (Int) -> Bool) -> (Bool, [String]) {
        let l = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(l) }
        var a = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let open = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(l, $0, size) == 0 && listen(l, 1) == 0 && getsockname(l, $0, &size) == 0 } }
        guard open else { return (false, ["no line"]) }
        final class Heard: @unchecked Sendable { var lines: [String] = [] }
        let heard = Heard(), end = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            defer { end.signal() }
            let c = accept(l, nil, nil)
            guard c >= 0 else { return }
            defer { close(c) }
            func say(_ s: String) { _ = s.withCString { send(c, $0, strlen($0), 0) } }
            say("Android Console: Authentication required\r\nAndroid Console: type 'auth <auth_token>' to authenticate\r\n")
            say("OK\r\n")
            var b = [UInt8](repeating: 0, count: 500)
            while case let n = recv(c, &b, b.count, 0), n > 0 {
                let line = String(decoding: b[..<n], as: UTF8.self).trimmed
                heard.lines.append(line)
                say(line.hasPrefix("event") || line.hasPrefix("auth") ? "OK\r\n" : "KO: unknown command\r\n")
            }
        }
        let good = use(Int(a.sin_port.bigEndian))
        guard end.wait(timeout: .now() + 3) == .success else { return (false, ["it never ended"]) }
        return (good, heard.lines)
    }

    private static func hands(_ check: (String, Bool, String) -> Void) {
        var l = PhoneLine()
        let first = l.add("down"), held = [l.add("a", move: true), l.add("b", move: true), l.add("c", move: true), l.add("up")].allSatisfy { $0 == nil }
        let then = [l.done(), l.done(), l.done()]
        check("simulator: a slow phone gets the finger's last place, and its down and up", first == "down" && held && then == ["c", "up", nil] && !l.busy, "\(then)")
        check("simulator: words are typed as Android takes them", PhoneKeys.typed("it's 5 pm") == "input text 'it'\\''s%s5%spm'" && PhoneKeys.typed("καλημέρα") == nil && PhoneKeys.typed("") == nil,
              PhoneKeys.typed("it's 5 pm") ?? "")
        let heard = emulator { port in
            guard let c = PhoneConsole("emulator-\(port)", token: "word\n") else { return false }
            return c.touch(540, 1200, down: true) && c.touch(540, 300, down: false) && !c.say("no such thing")
        }
        check("simulator: an emulator's own line is opened with its word and takes each touch", heard.0 && heard.1 == ["auth word", "event mouse 540 1200 0 1", "event mouse 540 300 0 0", "no such thing"], "\(heard)")
        let words = PhoneTools.emulatorWords(PhoneFacts(key: "emulator-5556", name: "Pixel_9", on: false, model: ""))
        check("simulator: an emulator started here draws with the graphics chip", zip(words, words.dropFirst()).contains { $0 == ("-gpu", "host") } && zip(words, words.dropFirst()).contains { $0 == ("-port", "5556") }, "\(words)")
        check("simulator: chats are told to start one that way too", AgentPrompts.artifacts.contains("emulator -no-window -gpu host"), "")
        check("simulator: a phone on a cable has no such line", PhoneConsole("R5CR1234") == nil && PhoneConsole("emulator-x") == nil, "")
        check("simulator: its size is read from what it says", PhoneStream.size("1080x2400").map { $0 == (1080, 2400) } == true && PhoneStream.size("1080") == nil, "")
    }

    private static func frames(_ check: (String, Bool, String) -> Void) {
        let ip = PhoneLook().shape, an = PhoneLook.android.shape
        func row(_ l: [CGFloat], _ w: CGFloat) -> CGFloat { let h = PhoneFit.tall(l, in: w); return l.reduce(0) { $0 + PhoneFit.wide(h, $1) } + PhoneFit.gap * CGFloat(l.count - 1) }
        check("simulator: one stands as high as it may", PhoneFit.tall([ip], in: 824) == PhoneFit.most, "")
        check("simulator: two stand side by side, also in a narrow chat", [824, 560, 370].allSatisfy { row([ip, an], $0) <= $0 }, "\(row([ip, an], 370))")
        check("simulator: one held sideways is no wider than the text", [824, 370].allSatisfy { row([1 / an], $0) <= $0 }, "\(row([1 / an], 370))")
        check("simulator: the island, the notch and the plain glass are where they are", PhoneLook.of("iPhone-17").top == .island && PhoneLook.of("iPhone-Air").top == .island
              && PhoneLook.of("iPhone-14-Pro").top == .island && PhoneLook.of("iPhone-14").top == .notch && PhoneLook.of("iPhone-17e").top == .notch && PhoneLook.of("iPhone-XR").top == .notch
              && PhoneLook.of("iPhone-SE-3rd-generation").top == .none && PhoneLook.of("iPad-Pro-11-inch-M5").top == .none, "")
    }
}
