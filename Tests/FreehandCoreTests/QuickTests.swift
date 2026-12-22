import XCTest
@testable import FreehandCore

final class QuickTests: XCTestCase {
    static let names = ["appconcept", "caffe", "evenrealitiesg2", "freefall", "fundseed", "kanatadownload", "newsseed", "ops", "pidevelop", "roundtableseed", "session-0", "session-1"]
    func scene(shown: String = "freefall", terminal: Bool = false, browser: Bool = false) -> Scene {
        var s = Scene(); s.terminal = terminal; s.browser = browser; s.centre = CGPoint(x: 100, y: 100)
        s.sessions = Self.names.map { TerminalSession(name: $0, folder: $0 == "freefall" ? "freehand" : $0 == "ops" ? "~" : "", shown: $0 == shown) }
        return s
    }
    /// "session" or "session: text", then the keys pressed.
    func steps(_ p: Quick.Plan?) -> String {
        guard let p else { return "model" }
        return p.actions.map { a in a.kind == .session ? a.element! + (a.text.map { ": " + $0 } ?? "") : a.keys ?? a.text ?? a.kind.rawValue }.joined(separator: " | ")
    }
    func testGoesToASession() {
        for (said, want) in [
            ("Go to the freefall session.", "freefall"), ("Go to free fall", "freefall"), ("Open my ghost session kanata download", "kanatadownload"),
            ("Go to my Ghostty session, Canada download.", "kanatadownload"), ("Switch to the fund sad session", "fundseed"), ("okay, go to the pi develop terminal", "pidevelop"),
            ("show me the even realities session", "evenrealitiesg2"), ("switch to session one", "session-1"), ("Open the cafe session", "caffe"), ("Go to the round table session please", "roundtableseed"),
            ("Go to my freehand session", "freefall"), ("Open the new SOD session", "newsseed"), ("Go to the fund side session", "fundseed"), ("go to the Kannada download session", "kanatadownload"), ("go to ops", "ops"), ("Take me to the news seed project", "newsseed"), ("go to my terminal", "freefall"),
        ] { XCTAssertEqual(steps(Quick.plan(said, scene())), want, said) }
    }
    func testTypesIntoASession() {
        for (said, want) in [
            ("Go to the freefall session and type fix the login test and make it faster.", "freefall: fix the login test and make it faster."),
            ("Go to my ghost session news seed, and then type, why is the build red?", "newsseed: why is the build red?"),
            ("Open the ops session and tell it to restart the server", "ops: restart the server"),
            ("In the pi develop session, type run the tests again", "pidevelop: run the tests again"),
            ("Tell freefall to check the logs", "freefall: check the logs"), ("Ask the fund seed session why the import fails", "fundseed: why the import fails"),
            ("Go to ops and type hello there and send it", "ops: hello there | return"), ("go to ops and write please keep the old tests, press enter", "ops: please keep the old tests | return"),
        ] { XCTAssertEqual(steps(Quick.plan(said, scene())), want, said) }
        XCTAssertEqual(steps(Quick.plan("Type, please rewrite the importer", scene(terminal: true))), "freefall: please rewrite the importer")
        XCTAssertEqual(steps(Quick.plan("Type to do list", scene(terminal: true))), "freefall: to do list")
        XCTAssertEqual(steps(Quick.plan("Prompt it to add a dark mode", scene(terminal: true))), "freefall: add a dark mode")
    }
    func testADescribedPromptGoesToTheModel() {
        for said in ["Go to the freefall session and write a prompt asking which channels we monitor", "Open freefall and type the following prompt, fix the login test"] { XCTAssertEqual(steps(Quick.plan(said, scene())), "model", said) }
    }
    func testWordsAboutTheTextAreNotTyped() {
        let s = scene(terminal: true)
        for said in ["Prompt it with the following and send it. Write tests.", "Tell it to fix the login test, but do not run the tests", "Tell it to fix the login test, but don't send it yet", "Type slash resume"] { XCTAssertEqual(steps(Quick.plan(said, s)), "model", said) }
        XCTAssertNil(Quick.plan("but don't send it yet", s, continuing: true, typedInto: "freefall"))
    }
    func testAnythingUnclearGoesToTheModel() {
        for said in [
            "Go to the seed session", "Go to the marketing session", "Open the calendar", "Type hello", "Write to Dana that I am late", "Tell Dana that I am late", "Ask Priya when she is free",
            "go to the session where the tests fail", "go to the second session", "go to freefall and summarise what it is doing", "open the freefall session and scroll up", "Say something nice",
            "in the morning open the mail", "show me how to make the Mac dark", "close the ops session", "Delete the freefall session", "what is the fund seed session doing?", "open the news", "get to work", "Send it.", "go to settings",
            "click it", "search for shoes", "open the page about dot com companies", "select the red pin", "pick the green dot on the map",
        ] { XCTAssertEqual(steps(Quick.plan(said, scene())), "model", said) }
        var none = Scene(); none.terminal = false
        XCTAssertNil(Quick.plan("go to the freefall session", none), "no sessions, nothing to go to")
    }
    func testATabThatSoundsLikeASessionGoesToTheModel() {
        func at(_ front: Bool) -> Scene { var s = scene(terminal: front); s.sessions.append(TerminalSession(name: "dashboardseed", folder: "", shown: false)); return s }
        for front in [true, false] { for said in ["Switch to the Dash board tab.", "Go to the Dashboard tab", "open Dashboard"] { XCTAssertEqual(steps(Quick.plan(said, at(front))), "model", said) } }
        XCTAssertEqual(steps(Quick.plan("Go to the dash board session", at(true))), "dashboardseed")
    }
    func testWaitsForTheWholeName() {
        let s = scene()
        for said in ["Go to my ghost", "Open the new", "Go to even", "go to session", "Go to the fund"] { XCTAssertEqual(Quick.judge(said, s, partial: true), .wait, said) }
        for said in ["Go to freefall", "Go to the free fall", "Open the ops session"] { XCTAssertEqual(Quick.judge(said, s, partial: true), .act, said) }
        for said in ["Open Safari", "Scroll down", "I think he"] { XCTAssertNil(Quick.judge(said, s, partial: true), said) }
        XCTAssertEqual(Quick.judge("Go to even realities.", s, partial: false), nil); XCTAssertEqual(Quick.judge("Go to the even realities session.", s, partial: false), .act)
    }
    func testDictationGoesOnWithoutTheModel() {
        let s = scene(terminal: true)
        XCTAssertEqual(steps(Quick.plan("and keep the old tests as they are.", s, continuing: true, typedInto: "freefall")), "freefall:  and keep the old tests as they are.")
        XCTAssertEqual(steps(Quick.plan("Send it.", s, typedInto: "freefall")), "return")
        for said in ["Delete the last sentence.", "No, make that shorter.", "Change four to five.", "Actually, go to ops."] { XCTAssertNil(Quick.plan(said, s, continuing: true, typedInto: "freefall"), said) }
        XCTAssertNil(Quick.plan("and one more thing", s, continuing: true, typedInto: "ops"), "another session is on screen now")
        XCTAssertNil(Quick.plan("and one more thing", scene(), continuing: true, typedInto: "freefall"), "another app is in front")
        XCTAssertNil(Quick.plan("Send it.", s), "nothing was typed, so send what?")
    }
    func testBrowser() {
        let b = scene(browser: true)
        for (said, want) in [("Go back.", "cmd+["), ("Open a new tab please", "cmd+t"), ("Reload the page", "cmd+r"), ("scroll down", "scroll"), ("Go to github.com.", "https://github.com"),
                             ("open hacker dot news dot com", "https://hacker.news.com"), ("Google best pizza & pasta in Dubai", "https://www.google.com/search?q=best%20pizza%20%26%20pasta%20in%20Dubai")] { XCTAssertEqual(steps(Quick.plan(said, b)), want, said) }
        XCTAssertNil(Quick.plan("go back", scene()), "only a browser has a back button we know")
    }
    func testOpensApps() {
        var s = scene(); s.apps = ["notes", "google chrome", "freefall", "messages", "terminal"]
        XCTAssertEqual(steps(Quick.plan("Open Google Chrome.", s)), "google chrome"); XCTAssertEqual(steps(Quick.plan("okay, switch to the notes app please", s)), "notes")
        XCTAssertEqual(steps(Quick.plan("Open the freefall session", s)), "freefall"); XCTAssertEqual(steps(Quick.plan("open the terminal", s)), "freefall", "the terminal that holds the sessions")
        for said in ["open notes and make a new one", "open the dentist note", "open note", "start a new note"] { XCTAssertNil(Quick.plan(said, s), said) }
        s.browser = true; XCTAssertNil(Quick.plan("go to messages", s)); XCTAssertEqual(steps(Quick.plan("open messages", s)), "messages")
    }
    func testClicksOnlyTheOneControlWithThatName() {
        XCTAssertEqual(Quick.clickTarget("Click on the Sign in button."), "sign in"); XCTAssertNil(Quick.clickTarget("click it")); XCTAssertNil(Quick.clickTarget("open the door"))
        let list = "e1 Button \"Sign in\" at 10,20\ne2 Link \"Sign in with Apple\" at 10,60"
        XCTAssertEqual(Quick.control("sign in", in: list)?.x, 10)
        XCTAssertNil(Quick.control("sign", in: list)); XCTAssertNil(Quick.control("sign in", in: list + "\ne3 Link \"Sign In\" at 500,20")); XCTAssertNil(Quick.control("sign in", in: list + "\n(list cut short; pass a query)"))
    }
    func testQuickStepsKeepTheSafetyRules() async {
        final class Desk: Desktop, @unchecked Sendable {
            var done: [Action] = [], s = Scene(), error: String?
            func context(for a: Action) async -> SafetyContext { SafetyContext(bundleID: "com.mitchellh.ghostty", appName: "Ghostty") }
            func perform(_ a: Action, stop: StopFlag) async throws -> String { if let error { throw CodexError(message: error) }; done.append(a); return "ok" }
            func settle(brief: Bool) async {}
            func screenshot(region: CGRect?) async throws -> Data { Data([1]) }
            func readUI(query: String?) async -> String { "" }
            func situation() async -> String { "" }
            func scene() async -> Scene? { s }
        }
        let d = Desk(), ui = FakeUI(), b = FakeBackend(), a = Agent(desktop: d, ui: ui) { b }
        d.s = scene(terminal: true)
        await a.submit("Go to freefall and type hello"); XCTAssertEqual(d.done.map(\.text), ["hello"]); XCTAssertTrue(ui.asked.isEmpty)
        await a.submit("and goodbye\n(hint)", dictation: true); XCTAssertEqual(d.done.last?.text, " and goodbye")
        await a.submit("Send it."); XCTAssertEqual(ui.asked.count, 1, "sending still needs an OK"); XCTAssertEqual(d.done.count, 2, "declined, so Return was not pressed")
        XCTAssertTrue(b.turns.isEmpty, "the model was not needed")
        d.error = "freefall is waiting for your answer to a question, so nothing was typed"
        await a.submit("Type yes"); XCTAssertTrue(b.turns.isEmpty, "the model must not find another way to type there")
        d.error = nil
        await a.submit("What did I just say?"); XCTAssertEqual(b.turns.count, 1)
        XCTAssertTrue(b.turns[0].text.contains("typed \"hello\" in the terminal session freefall"), b.turns[0].text)
    }
}
