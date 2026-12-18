import XCTest
@testable import FreehandCore

final class SetupTests: XCTestCase {
    func defaults() -> UserDefaults { let d = UserDefaults(suiteName: "freehand-setup-tests-\(UUID())")!; return d }

    func testTerraIsTheDefault() {
        XCTAssertEqual(Preferences.load(defaults(), env: [:]).brain, .terra(model: "gpt-6.1-terra", effort: "low"))
    }
    func testChoiceIsKept() {
        let d = defaults()
        Preferences(brain: .server(URL(string: "http://10.0.0.5:8960/v1")!)).save(d)
        XCTAssertEqual(Preferences.load(d, env: [:]).brain, .server(URL(string: "http://10.0.0.5:8960/v1")!))
        Preferences(brain: .terra(model: "x", effort: "low")).save(d)
        XCTAssertEqual(Preferences.load(d, env: [:]).brain, .terra(model: "gpt-6.1-terra", effort: "low"))
    }
    func testLaunchVariablesWin() {
        let d = defaults(); Preferences(brain: .terra(model: "m", effort: "low")).save(d)
        XCTAssertEqual(Preferences.load(d, env: ["FREEHAND_LOCAL_URL": "http://127.0.0.1:8960/v1"]).brain, .server(URL(string: "http://127.0.0.1:8960/v1")!))
        XCTAssertEqual(Preferences.load(d, env: ["FREEHAND_MODEL": "other", "FREEHAND_EFFORT": "high"]).brain, .terra(model: "other", effort: "high"))
    }
    func testServerAddresses() {
        XCTAssertEqual(Preferences.serverURL("127.0.0.1:8960")?.absoluteString, "http://127.0.0.1:8960/v1")
        XCTAssertEqual(Preferences.serverURL(" http://gpu.local:8960/v1/ ")?.absoluteString, "http://gpu.local:8960/v1")
        XCTAssertEqual(Preferences.serverURL("https://example.com/api/v1")?.absoluteString, "https://example.com/api/v1")
        for bad in ["", "   ", "ftp://x", "http://"] { XCTAssertNil(Preferences.serverURL(bad), bad) }
    }
    func testMissingIsInSetupOrder() {
        var h = Health(); XCTAssertEqual(h.missing, Need.allCases)
        h.microphone = true; h.accessibility = true; h.screenRecording = true; h.brainReady = true; h.speechModel = true; h.gateRuntime = true
        XCTAssertEqual(h.missing, [.gateModel]); XCTAssertFalse(h.complete)
        h.gateModel = true; XCTAssertTrue(h.complete)
    }
    func testVersions() {
        XCTAssertTrue(Release.isNewer("0.2.0", than: "0.1.9"))
        XCTAssertTrue(Release.isNewer("v1.0", than: "0.9.9"))
        XCTAssertTrue(Release.isNewer("0.1.10", than: "0.1.9"))
        XCTAssertFalse(Release.isNewer("0.1.0", than: "0.1.0-4c65144"))
        XCTAssertFalse(Release.isNewer("0.1.0", than: "0.1"))
        XCTAssertFalse(Release.isNewer("0.1.9", than: "0.2.0"))
    }
    func testReleaseReply() {
        let ok = #"{"tag_name":"v0.3.1","html_url":"https://github.com/o/r/releases/tag/v0.3.1","draft":false,"prerelease":false}"#
        XCTAssertEqual(Release.parse(Data(ok.utf8)), Release(version: "0.3.1", page: URL(string: "https://github.com/o/r/releases/tag/v0.3.1")!))
        XCTAssertNil(Release.parse(Data(#"{"tag_name":"v0.4.0","html_url":"https://x","prerelease":true}"#.utf8)))
        XCTAssertNil(Release.parse(Data("[]".utf8)))
    }
    func testQuietMinutes() {
        let d = defaults(); XCTAssertEqual(AppSettings.quietMinutes(d), 10)
        AppSettings.setQuietMinutes(20, d); XCTAssertEqual(AppSettings.quietMinutes(d), 20)
        XCTAssertTrue(AppSettings.checksUpdates(d)); AppSettings.setChecksUpdates(false, d); XCTAssertFalse(AppSettings.checksUpdates(d))
    }
    func testPullProgress() {
        XCTAssertEqual(PullProgress.parse(#"{"status":"pulling dde5aa3fc5ff","digest":"sha256:x","total":2000,"completed":500}"#), PullProgress(status: "pulling dde5aa3fc5ff", fraction: 0.25))
        XCTAssertEqual(PullProgress.parse(#"{"status":"success"}"#), PullProgress(status: "success", fraction: nil))
        XCTAssertEqual(PullProgress.parse(#"{"error":"pull model manifest: file does not exist"}"#)?.status, "error: pull model manifest: file does not exist")
        XCTAssertNil(PullProgress.parse("not json"))
    }
}
