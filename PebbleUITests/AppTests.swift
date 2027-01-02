import CoreLocation
import XCTest

/// The whole app against `tools/fake_pebble.py`, which has to be running.
@MainActor
final class AppTests: XCTestCase {
    private let app = XCUIApplication()
    private var isReady = false
    private let server = URL(string: "http://localhost:8765")!

    override func setUp() async throws {
        continueAfterFailure = false
        app.resetAuthorizationStatus(for: .calendar)
        app.resetAuthorizationStatus(for: .reminders)
        app.resetAuthorizationStatus(for: .microphone)
        // Simulators keep logins, also when the app is deleted.
        _ = try await post("fake/reset", [:])
        isReady = true
    }

    /// Not `async`: after a failure in an `async` test that would wait forever for the main thread.
    override nonisolated func tearDown() {
        nonisolated(unsafe) let test = self
        MainActor.assumeIsolated { if test.isReady { test.staysOpen() } }
    }

    /// Xcode often only says that something was not found, and XCTest drops what a failed test finds
    /// out later. So the first message says it. `report_tests.py` goes by these words.
    override nonisolated func record(_ issue: XCTIssue) {
        var issue = issue
        nonisolated(unsafe) let test = self
        // XCTest's words when it ended the app itself and heard of it too late. The app is gone then too.
        let wasEnded = issue.compactDescription.hasPrefix("Failed to terminate ")
        if !wasEnded, MainActor.assumeIsolated({ test.isReady && test.app.state == .notRunning }) {
            issue.compactDescription = "THE APP CRASHED. \(issue.compactDescription)"
        }
        super.record(issue)
    }

    func testFirstRunAndThePage() {
        app.launchArguments = ["-address", ""]
        app.launch()
        // First run: the address, with a message for what is wrong.
        let address = app.textFields["address"]
        XCTAssert(address.waitForExistence(timeout: 10))
        address.tap()
        address.typeText("http://example.com")
        app.buttons["Test connection"].tap()
        XCTAssert(app.staticTexts["The address has to start with https://."].waitForExistence(timeout: 5))
        address.clear()
        address.typeText("http://localhost:1")
        app.buttons["Test connection"].tap()
        XCTAssert(result.waitForExistence(timeout: 15))
        XCTAssert(result.label.contains("does not answer"), result.label)
        address.clear()
        address.typeText(server.absoluteString)
        app.buttons["Test connection"].tap()
        XCTAssert(app.staticTexts["Connected. This is a pebble."].waitForExistence(timeout: 10))
        app.buttons["Open"].tap()

        // Logged out, pebble's menu is covered: the app's own button is there.
        let web = app.webViews.firstMatch
        XCTAssert(web.staticTexts["Logged out"].waitForExistence(timeout: 15))
        XCTAssert(app.buttons.matching(identifier: "App settings").firstMatch.waitForExistence(timeout: 5))
        logIn()

        // What the page may do.
        // The microphone is for pebble's own page, not for a frame of another site.
        XCTAssert(web.staticTexts["Frame microphone: NotAllowedError"].waitForExistence(timeout: 10))
        web.buttons["Microphone"].tap()
        // iOS asks for itself too; some simulators allow it without asking.
        if button(ofIOS: ["Allow", "OK"]).waitForExistence(timeout: 5) { allow("Allow", "OK") }
        let said = web.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Microphone'")).firstMatch
        XCTAssert(said.waitForExistence(timeout: 10))
        attach("microphone")
        XCTAssertEqual(said.label, "Microphone on")
        web.links["New window"].tap()
        XCTAssert(app.staticTexts["In a new window"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()
        web.buttons["Save a file"].tap()
        XCTAssert(app.otherElements["ActivityListView"].waitForExistence(timeout: 10))
        attach("share")
    }

    /// The page stands still until its question is answered, so it has to appear.
    func testThePageAsks() {
        app.launchArguments = ["-address", server.absoluteString]
        app.launch()
        logIn()
        let web = app.webViews.firstMatch
        for (button, said) in [("OK", "Said yes"), ("Cancel", "Said no")] {
            // The second time after a sign-in on another site.
            if button == "Cancel" {
                web.links["Sign in elsewhere"].tap()
                XCTAssert(web.staticTexts["Said yes"].waitForNonExistence(timeout: 10))
                XCTAssert(web.staticTexts["Logged in"].waitForExistence(timeout: 10))
            }
            web.buttons["Ask me"].tap()
            let answer = app.alerts.buttons[button].firstMatch
            XCTAssert(answer.waitForExistence(timeout: 10), "No question from the page")
            answer.tap()
            XCTAssert(web.staticTexts[said].waitForExistence(timeout: 5))
        }
    }

    func testCalendar() async throws {
        app.launchArguments = ["-address", server.absoluteString]
        app.launch()
        logIn()
        let web = app.webViews.firstMatch

        // Calendar: off, then on with one calendar, first for reading only.
        openSettings()
        show("Calendar and reminders")
        let calendar = toggle("Let pebble see your calendar")
        XCTAssert(calendar.waitForExistence(timeout: 5))
        XCTAssertEqual(calendar.value as? String, "0")
        calendar.flip()
        allow("Allow Full Access")
        XCTAssert(app.switches.element(boundBy: 1).waitForExistence(timeout: 10))
        attach("settings")

        var lists = try await ask("calendar_list")
        XCTAssertEqual(data(lists)["calendars"] as? [[String: String]], [], "nothing is picked yet")
        toggle("Calendar").flip()  // the simulator's own
        lists = try await ask("calendar_list")
        let found = try XCTUnwrap(data(lists)["calendars"] as? [[String: Any]])
        XCTAssertEqual(found.count, 1)
        let id = try XCTUnwrap(found[0]["id"] as? String)

        var event: [String: Any] = [
            "calendar_id": id, "title": "Pebble test", "start": "2027-03-01T10:00:00Z", "end": "2027-03-01T11:00:00Z",
        ]
        var answer = try await ask("calendar_create", event)
        XCTAssertEqual(code(answer), "denied")
        app.swipeUp()
        toggle("Let pebble make changes").flip()
        answer = try await ask("calendar_create", event)
        var made = try XCTUnwrap(data(answer)["event"] as? [String: Any], "\(answer)")

        event = ["id": made["id"]!, "expect": ["title": "Other", "start": made["start"]!]]
        answer = try await ask("calendar_delete", event)
        XCTAssertEqual(code(answer), "stale")
        event = [
            "id": made["id"]!, "expect": ["title": "Pebble test", "start": made["start"]!], "start": "2027-03-02",
        ]
        answer = try await ask("calendar_update", event)
        XCTAssertEqual(code(answer), "failed", "a day needs an end that is a day")
        event["end"] = "2027-03-03"
        answer = try await ask("calendar_update", event)
        made = try XCTUnwrap(data(answer)["event"] as? [String: Any], "\(answer)")
        XCTAssertEqual(made["end"] as? String, "2027-03-03")
        XCTAssertEqual(made["all_day"] as? Bool, true)
        let day = try await ask("calendar_events", ["start": "2027-03-03", "end": "2027-03-03", "query": "pebble"])
        XCTAssertEqual((data(day)["events"] as? [Any])?.count, 1)
        event = ["id": made["id"]!, "expect": ["title": "Pebble test", "start": "2027-03-02"]]
        answer = try await ask("calendar_delete", event)
        XCTAssertEqual(answer["ok"] as? Bool, true)
        answer = try await ask("calendar_delete", event)
        XCTAssertEqual(code(answer), "stale")

        // The connection comes back by itself, and after the background.
        _ = try await post("fake/drop", [:])
        answer = try await ask("calendar_list")
        XCTAssertEqual(answer["ok"] as? Bool, true)
        goHome()
        app.activate()
        answer = try await askWhileClosing("calendar_list")
        XCTAssertEqual(answer["ok"] as? Bool, true, "\(answer)")

        // Disconnected in pebble: it stays so until the person connects again.
        _ = try await post("fake/drop", ["code": 4003])
        show("General")
        app.buttons["Connect again"].tap()
        answer = try await ask("calendar_list")
        XCTAssertEqual(answer["ok"] as? Bool, true)

        // Logging out ends it, also when the app started with the login.
        try await quitWithLogin()
        app.launch()
        XCTAssert(web.staticTexts["Logged in"].waitForExistence(timeout: 15))
        answer = try await ask("calendar_list")
        XCTAssertEqual(answer["ok"] as? Bool, true)
        openSettings()
        try logOut()
        answer = try await askWhileClosing("calendar_list")
        XCTAssertEqual(answer["error"] as? String, "no device")
    }

    func testReminders() async throws {
        app.launchArguments = ["-address", server.absoluteString, "-changes", "YES"]
        app.launch()
        logIn()
        openSettings()
        show("Calendar and reminders")
        let reminders = toggle("Let pebble see your reminders")
        XCTAssert(reminders.waitForExistence(timeout: 5))
        reminders.flip()
        allow("Allow")
        let own = toggle("Reminders")  // the simulator's own
        XCTAssert(own.waitForExistence(timeout: 10))
        own.flip()

        let lists = try await ask("reminder_lists")
        let list = try XCTUnwrap((data(lists)["lists"] as? [[String: Any]])?.first, "\(lists)")
        let title = "Pebble test \(UUID().uuidString)"
        for due in ["2027-03-01", "2027-03-01T10:00:00Z"] {
            let new = ["list_id": list["id"]!, "title": title, "due": due]
            var answer = try await ask("reminder_create", new)
            let item = try XCTUnwrap(data(answer)["item"] as? [String: Any], "\(answer)")
            // A day stays a day. A moment comes back in the phone's own zone.
            let sameKind = (item["due"] as? String)?.contains("T") == due.contains("T")
            XCTAssert(sameKind, "\(item)")
            var done: [String: Any] = ["id": item["id"]!, "expect": ["title": "Other"], "done": true]
            answer = try await ask("reminder_complete", done)
            XCTAssertEqual(code(answer), "stale")
            done["expect"] = ["title": title]
            answer = try await ask("reminder_complete", done)
            XCTAssertEqual((data(answer)["item"] as? [String: Any])?["done"] as? Bool, true, "\(answer)")
        }
        let finished = try await ask("reminder_items", ["done": true])
        let titles = (data(finished)["items"] as? [[String: Any]])?.compactMap { $0["title"] as? String }
        XCTAssertEqual(titles?.filter { $0 == title }.count, 2)
    }

    /// A file from the app itself, shared to the app: the share sheet is the same everywhere.
    func testShareSheet() async throws {
        app.launchArguments = ["-address", server.absoluteString]
        app.launch()
        logIn()
        // Still on from an earlier run in the same simulator.
        openSettings()
        show("Share sheet")
        let sharing = toggle("Let the share sheet send to pebble")
        if sharing.value as? String == "1" { sharing.flip() }
        closeSettings()
        try share(expecting: "Open pebble, log in, and switch on “Share sheet” in App settings.")
        // iOS has a "Close" of its own next to it.
        let page = app.navigationBars["New chat in pebble"]
        page.buttons["Close"].tap()
        XCTAssert(page.waitForNonExistence(timeout: 10))

        openSettings()
        show("Share sheet")
        XCTAssertEqual(sharing.value as? String, "0")
        sharing.flip()
        XCTAssertEqual(sharing.value as? String, "1")
        closeSettings()

        try share(expecting: "export.json")
        let address = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "//localhost", "//localhost")
        XCTAssert(app.descendants(matching: .any).matching(address).firstMatch.exists)
        attach("share-sheet")
        app.buttons["Send"].firstMatch.tap()
        XCTAssert(app.staticTexts["Sent. The answer is in pebble."].waitForExistence(timeout: 15))
        let sent = try await post("fake/chats", [:])["chats"] as? [[String: String]]
        XCTAssertEqual(sent?.count, 1)
        let body = try XCTUnwrap(sent?.first?["body"])
        XCTAssert(body.contains("filename=\"export.json\"") && body.contains("\r\n\r\nhello\r\n"), body)
    }

    private func closeSettings() {
        back.tap()
        app.buttons["Done"].firstMatch.tap()
        app.webViews.firstMatch.buttons["Close settings"].tap()
    }

    private func share(expecting text: String) throws {
        app.webViews.firstMatch.buttons["Save a file"].tap()
        let sheet = app.otherElements["ActivityListView"]
        XCTAssert(sheet.waitForExistence(timeout: 10))
        let pebble = sheet.cells["pebble"]
        XCTAssert(pebble.waitForExistence(timeout: 10), sheet.debugDescription)
        pebble.tap()
        XCTAssert(app.staticTexts[text].waitForExistence(timeout: 15), app.debugDescription)
    }

    func testLocation() async throws {
        app.resetAuthorizationStatus(for: .location)
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 48.8584, longitude: 2.2945))
        app.launchArguments = ["-address", server.absoluteString]
        app.launch()
        logIn()
        openSettings()
        show("Location")
        let location = toggle("Let pebble use your location")
        XCTAssert(location.waitForExistence(timeout: 5))
        location.flip()
        allow("Allow While Using App")
        let exact = toggle("Exact position")
        XCTAssert(exact.waitForExistence(timeout: 10))
        var answer = try await ask("location_get")
        // iOS makes it rough as well, by some kilometres.
        let lat = try XCTUnwrap(data(answer)["lat"] as? Double, "\(answer)")
        XCTAssertEqual(lat, 48.86, accuracy: 0.2)
        XCTAssertEqual(lat * 50, (lat * 50).rounded(), accuracy: 1e-6)
        XCTAssertEqual(data(answer)["approximate"] as? Bool, true)
        attach("location")
        exact.flip()
        XCTAssertEqual(exact.value as? String, "1")
        answer = try await ask("location_get")
        XCTAssertEqual(try XCTUnwrap(data(answer)["lat"] as? Double, "\(answer)"), 48.8584, accuracy: 0.0005)
        back.tap()
        app.buttons["Done"].firstMatch.tap()
        _ = try await ask("location_get")
        XCTAssert(app.staticTexts["pebble asked where you are"].waitForExistence(timeout: 5))
        attach("notice")
    }

    /// The login survives a new start of the app, and other sites open outside.
    func testStaysLoggedIn() async throws {
        app.launchArguments = ["-address", server.absoluteString]
        app.launch()
        let web = app.webViews.firstMatch
        logIn()
        try await quitWithLogin()
        app.launch()
        XCTAssert(web.staticTexts["Logged in"].waitForExistence(timeout: 15))

        web.links["Other site"].tap()
        XCTAssert(
            XCUIApplication(bundleIdentifier: "com.apple.mobilesafari").wait(for: .runningForeground, timeout: 15))
    }

    /// Closed right after a logout, the app must not find the old login again, and the
    /// next one has to stay.
    func testLogoutAndANewLoginSurviveARestart() async throws {
        app.launchArguments = ["-address", server.absoluteString]
        app.launch()
        let web = app.webViews.firstMatch
        logIn()
        openSettings()
        try logOut()
        quit()
        app.launch()
        logIn()
        for _ in 1...2 {
            try await quitWithLogin()
            app.launch()
            XCTAssert(web.staticTexts["Logged in"].waitForExistence(timeout: 15))
        }
    }

    /// It is an app, not a browser: nothing zooms, and links have no menu. Text can be copied.
    func testFeelsLikeAnApp() {
        app.launchArguments = ["-address", server.absoluteString]
        app.launch()
        let web = app.webViews.firstMatch
        XCTAssert(web.staticTexts["Logged out"].waitForExistence(timeout: 20))
        var last = ""
        /// iOS sometimes ignores a touch right after another gesture, so there is a second try.
        func twice(_ attempt: () -> Bool) -> Bool { attempt() || attempt() }
        func expectNoZoom(_ after: String) {
            // Each answer has another number, so an old one does not count.
            let said = web.staticTexts.matching(
                NSPredicate(format: "label MATCHES 'Zoom [0-9]+: .*' AND label != %@", last)
            ).firstMatch
            let isNew = twice {
                web.buttons["Zoom"].tap()
                return said.waitForExistence(timeout: 5)
            }
            XCTAssert(isNew, after)
            last = said.label
            XCTAssert(last.hasSuffix(": 1.00"), "\(after): \(last)")
        }
        // iOS enlarges a page when a field with small text gets the focus.
        web.textFields["Note"].tap()
        web.textFields["Note"].typeText("x")
        XCTAssertEqual(web.textFields["Note"].value as? String, "x")
        expectNoZoom("typing")
        web.staticTexts["Words to copy"].doubleTap()
        expectNoZoom("double tap")
        // Not in the middle of the page: there it opened the menu for choosing a file.
        web.images["Picture"].pinch(withScale: 2, velocity: 2)
        expectNoZoom("pinch")
        web.links["Other site"].press(forDuration: 1.5)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Copy'")).count, 0, "link")
        web.images["Picture"].press(forDuration: 1.5)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Copy'")).count, 0, "picture")
        let hasMenu = twice {
            web.staticTexts["Words to copy"].press(forDuration: 1.5)
            return app.menuItems["Copy"].waitForExistence(timeout: 10) || app.buttons["Copy"].exists
        }
        XCTAssert(hasMenu)
    }

    /// The fake pebble under its other port. A typed address is never lost without a word.
    func testANewAddress() {
        let new = "http://localhost:8766/"
        app.launchArguments = ["-address", "", "-location", "YES"]
        app.launch()
        let address = app.textFields["address"]
        XCTAssert(address.waitForExistence(timeout: 10))
        address.tap()
        address.typeText(server.absoluteString)
        app.buttons["Open"].tap()
        logIn()
        let web = app.webViews.firstMatch
        for answer in ["Don’t save", "Save"] {
            openSettings()
            show("General")
            XCTAssertEqual(address.value as? String, server.absoluteString + "/")
            XCTAssertFalse(app.buttons["Save"].exists)
            address.clear()
            address.typeText(new)
            XCTAssert(app.buttons["Save"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["Reload pebble"].isEnabled)
            app.navigationBars["General"].swipeDown(velocity: .fast)
            show("Location")
            XCTAssertEqual(toggle("Let pebble use your location").value as? String, "1")
            show("General")
            XCTAssertEqual(address.value as? String, new, "kept")
            back.tap()
            app.buttons["Done"].tap()
            XCTAssert(app.staticTexts["Save the new address?"].waitForExistence(timeout: 5))
            attach("save")
            app.buttons[answer].firstMatch.tap()
            XCTAssert(app.buttons["Done"].waitForNonExistence(timeout: 30))
        }
        XCTAssert(web.staticTexts["Logged out"].waitForExistence(timeout: 30))
        app.buttons.matching(identifier: "App settings").firstMatch.tap()
        show("General")
        XCTAssertEqual(address.value as? String, new)
        show("Location")
        XCTAssertEqual(toggle("Let pebble use your location").value as? String, "0", "off for another pebble")
    }

    // MARK: Helpers

    private var result: XCUIElement { app.staticTexts["result"] }

    private func quit() {
        staysOpen()
        app.terminate()
    }

    /// Goes home and ends the app once the login is on disk. WebKit writes it 2 s after it came. Ended
    /// together with WebKit's own process before that, the app starts logged out (seen in CI).
    private func quitWithLogin() async throws {
        goHome()
        let answer = try await post("fake/login", [:])
        let login = try XCTUnwrap(answer["login"] as? String)
        // In the simulator WebKit keeps the cookies of all apps in one file, beside the folders of the apps.
        let parts = NSHomeDirectory().components(separatedBy: "/Containers/")
        let file = URL(filePath: parts[0]).appending(path: "Library/Cookies/Cookies.binarycookies")
        let end = ContinuousClock.now + .seconds(10)
        func isSaved() -> Bool { (try? Data(contentsOf: file))?.range(of: Data(login.utf8)) != nil }
        while !isSaved(), .now < end { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssert(isSaved(), "WebKit has not written the login to disk")
        quit()
    }

    private func staysOpen() { XCTAssertNotEqual(app.state, .notRunning, "after the test") }

    private func logIn() {
        let web = app.webViews.firstMatch
        // GitHub's Mac sometimes needs 20 s to start WebKit's processes. No promise of the app.
        XCTAssert(web.staticTexts["Logged out"].waitForExistence(timeout: 60))
        let button = web.buttons["Log in"]
        XCTAssert(standsStill(button, in: web), "no place to tap: \(button.frame)")
        button.tap()
        XCTAssert(web.staticTexts["Logged in"].waitForExistence(timeout: 10))
    }

    /// Two looks find it at the same place in the page. In CI iOS once gave the place as if the new
    /// page was still shrunk to 402/980 of its size, and the tap hit another button. So it must also
    /// be as far from the edge as the page's style says: 28 points, not 11.
    private func standsStill(_ button: XCUIElement, in web: XCUIElement) -> Bool {
        let end = ContinuousClock.now + .seconds(10)
        var last = CGRect.null
        while .now < end {
            let place = button.frame
            if place == last, web.frame.contains(place), place.minX >= 28 { return true }
            last = place
            RunLoop.current.run(until: .now + 0.1)
        }
        return false
    }

    /// The way of a person: pebble's settings page, and in its list the app's own.
    private func openSettings() {
        let web = app.webViews.firstMatch
        // pebble's style adds an arrow, which counts as part of the name.
        let entry = web.buttons.matching(NSPredicate(format: "label BEGINSWITH 'App settings'")).firstMatch
        // Still open from the last time, pebble's page covers its own button.
        if !entry.exists { web.buttons["Settings"].tap() }
        XCTAssert(entry.waitForExistence(timeout: 5))
        attach("pebble's settings")
        entry.tap()
    }

    /// The button of iOS that leads back to the list of the settings.
    private var back: XCUIElement { app.navigationBars.buttons["Settings"] }

    /// By its whole name: VoiceOver reads the line below the title as a hint, not as part of the name.
    private func toggle(_ title: String) -> XCUIElement {
        app.switches.matching(NSPredicate(format: "label == %@", title)).firstMatch
    }

    /// One part of the settings, with the settings open.
    private func show(_ section: String) {
        if back.exists { back.tap() }
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", section)).firstMatch
        XCTAssert(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssert(app.navigationBars[section].waitForExistence(timeout: 5))
    }

    /// With the settings open.
    private func logOut() throws {
        show("General")
        app.buttons["Log out"].firstMatch.tap()
        XCTAssert(app.staticTexts["Log out of pebble on this device?"].waitForExistence(timeout: 5))
        let buttons = app.buttons.matching(identifier: "Log out").allElementsBoundByIndex
        try XCTUnwrap(buttons.first { $0.isHittable }).tap()
        XCTAssert(app.webViews.firstMatch.staticTexts["Logged out"].waitForExistence(timeout: 30))
    }

    /// The names of the button, which depend on the version of iOS.
    private func allow(_ names: String...) {
        let allow = button(ofIOS: names)
        // On a busy Mac iOS took 12 seconds to ask.
        XCTAssert(allow.waitForExistence(timeout: 30))
        let question = springboard.alerts.firstMatch.label
        allow.tap()
        // iOS drops a touch while its question still opens, and the button shows nothing of that.
        let same = springboard.alerts[question]
        if !same.waitForNonExistence(timeout: 5) {
            print("SECOND TAP on \(names), iOS still asks: \(question)")
            allow.tap()
        }
        XCTAssert(same.waitForNonExistence(timeout: 10), "iOS still asks after two taps on \(names)")
    }

    private func button(ofIOS names: [String]) -> XCUIElement {
        // iOS 27 has each button twice, one inside the other.
        springboard.alerts.buttons.matching(NSPredicate(format: "label IN %@", names)).firstMatch
    }

    private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    private func goHome() {
        XCUIDevice.shared.press(.home)
        XCTAssert(springboard.wait(for: .runningForeground, timeout: 10))
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func ask(_ action: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
        try await post("fake/request", ["action": action, "params": params])
    }

    /// The app has just closed its connection, and pebble may not know yet: a request into the old one
    /// gets no answer. Then once more.
    private func askWhileClosing(_ action: String) async throws -> [String: Any] {
        let answer = try await ask(action)
        return answer["error"] as? String == "closed" ? try await ask(action) : answer
    }

    private func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        var request = URLRequest(url: server.appending(path: path))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await URLSession.shared.data(for: request)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    private func data(_ answer: [String: Any]) -> [String: Any] { answer["data"] as? [String: Any] ?? [:] }
    private func code(_ answer: [String: Any]) -> String? { (answer["error"] as? [String: Any])?["code"] as? String }
}

extension XCUIElement {
    fileprivate func clear() {
        tap()
        typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 60))
    }

    /// The switch itself is at the end of its row; the middle of a row does nothing.
    fileprivate func flip() {
        coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    }
}
