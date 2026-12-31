import XCTest

/// Taps the buttons of real notifications of the real app. The JavaScript side is www/tests.js,
/// the server side server.js. Started by run-ios.js, which passes the settings as environment.
final class ButtonTapTests: XCTestCase {
    let env = ProcessInfo.processInfo.environment
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    lazy var app = XCUIApplication(bundleIdentifier: env["LN_BUNDLE_ID"]!)
    lazy var server = env["LN_SERVER"]!

    override func setUp() {
        continueAfterFailure = false
        app.terminate()
        _ = call("reset")
        _ = call("up")
    }

    // MARK: - Tests

    func test1ApiInsideTheRunningClient() throws {
        launch("api")
        allowNotifications()
        let report = try XCTUnwrap(wait(for: "api", 120)).data
        print("LN_API \(json(report))")
        for result in report["results"] as! [[String: Any]] where result["ok"] as? Bool != true {
            XCTFail("\(result["name"]!): \(result["error"]!)")
        }
    }

    func test2ButtonWhileTheAppIsInTheBackground() throws {
        try arm(more: ["update": ["text": "Changed by update()"]])
        XCUIDevice.shared.press(.home)
        try tap("I am OK")
        try expectAnswer("ACT_OK")
        XCTAssertNotEqual(app.state, .runningForeground)
        // iOS suspends the page of an app in the background, so it can get the events late
        app.activate()
        expectEvents("ACT_OK", "http")
    }

    func test3ButtonAfterTheAppWasTerminated() throws {
        try arm()
        XCUIDevice.shared.press(.home)
        app.terminate()
        try tap("I am OK")
        let answer = try expectAnswer("ACT_OK")
        XCTAssertNotEqual(app.state, .runningForeground)
        try verify(answer, state: "sent")
    }

    func test4OpeningButtonAfterTheAppWasTerminated() throws {
        try arm()
        XCUIDevice.shared.press(.home)
        app.terminate()
        _ = call("script", ["delay": 10_000])
        try tap("No, panic!")
        try expectAnswer("ACT_PANIC")
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5), "a slow server delays the start of the app")
        expectEvents("ACT_PANIC", "http")
    }

    func test5TextInputAfterTheAppWasTerminated() throws {
        try arm()
        XCUIDevice.shared.press(.home)
        app.terminate()
        try tap("Reply")
        springboard.typeText("On my way")
        springboard.buttons["Submit"].firstMatch.tap()
        XCTAssertEqual(try expectAnswer("ACT_TEXT").data["text"] as? String, "On my way")
    }

    func test6ServerIsBackLater() throws {
        try arm()
        XCUIDevice.shared.press(.home)
        app.terminate()
        _ = call("down")
        try tap("I am OK")
        sleep(20)
        XCTAssertNil(wait(for: "answer", 0))
        _ = call("up")
        let start = Date()
        let answer = wait(for: "answer", 90)
        print("LN_LATE \(answer == nil ? "nothing without the app" : "after \(Int(Date().timeIntervalSince(start))) s")")
        launch("verify")
        XCTAssertNotNil(wait(for: "verify", 120))
        XCTAssertEqual(answers(), 1, "sent again although the system had delivered it")
    }

    func test7ButtonAfterTheUserSwipedTheAppAway() throws {
        try arm(delay: 25)
        swipeAway()
        try tap("I am OK")
        try expectAnswer("ACT_OK")
    }

    // MARK: - Tests with a notification that the server sends

    func testPush1AfterTheAppWasTerminated() throws {
        armPush()
        app.terminate()
        _ = call("push")
        try tap("I am OK")
        let answer = try expectAnswer("ACT_OK")
        XCTAssertNotEqual(app.state, .runningForeground)
        try verify(answer, state: "sent")
    }

    func testPush2OpeningButtonAfterTheAppWasTerminated() throws {
        armPush()
        app.terminate()
        _ = call("script", ["delay": 10_000])
        _ = call("push")
        try tap("No, panic!")
        try expectAnswer("ACT_PANIC")
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5), "a slow server delays the start of the app")
        expectEvents("ACT_PANIC", "http")
    }

    func testPush3AfterTheUserSwipedTheAppAway() throws {
        armPush()
        swipeAway()
        _ = call("push", ["direct": true])
        try tap("I am OK")
        try expectAnswer("ACT_OK")
        XCTAssertNotEqual(app.state, .runningForeground)
    }

    func testPush4WhileTheAppIsOpen() throws {
        armPush()
        _ = call("push")
        try tap("I am OK")
        try expectAnswer("ACT_OK")
        expectEvents("ACT_OK", "http")
        XCTAssertNil(wait(for: "message", 0), "the push plugin got the message, too")
    }

    func testPush5Cancel() throws {
        armPush()
        app.terminate()
        _ = call("push")
        XCTAssertTrue(banner.waitForExistence(timeout: 60), "no notification")
        launch("cancel")
        let report = try XCTUnwrap(wait(for: "cancelled", 120)).data
        let notification = try XCTUnwrap(report["notification"] as? [String: Any], "get() did not find the notification")
        XCTAssertEqual(notification["text"] as? String, "Question of the server")
        XCTAssertNil(notification["http"], "http option returned to JavaScript")
        XCTAssertEqual(report["isPresent"] as? Bool, false)
    }

    func testPush6OrdinaryPushIsUntouched() throws {
        armPush()
        app.terminate()
        _ = call("push", ["ordinary": true])
        try tap("I am OK")
        sleep(5)
        XCTAssertEqual(answers(), 0)
        launch("listen")
        XCTAssertNotNil(wait(for: "message", 60) { $0["action"] as? String == "ACT_OK" && $0["hello"] as? String == "world" })
    }

    func testPush7ButtonThatOnlyOpensTheApp() throws {
        armPush()
        app.terminate()
        _ = call("push", ["actions": ["ACT_OK"]])
        try tap("No, panic!")
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "the button did not open the app")
        expectEvents("ACT_PANIC")
        sleep(3)
        XCTAssertEqual(answers(), 0, "the button sent a request")
    }

    // MARK: - Tests with the option popup: tapping the notification itself opens the app with a dialog

    func testPopup1AfterTheAppWasTerminated() throws {
        armPush()
        app.terminate()
        _ = call("push", ["popup": true])
        _ = call("script", ["delay": 5_000])   // so that the page is there for the http event
        openDialog()
        XCTAssertTrue(dialog.staticTexts["Are you OK?"].exists)
        XCTAssertTrue(dialog.staticTexts["Question of the server"].exists)
        XCTAssertEqual(dialog.buttons.allElementsBoundByIndex.map(\.label), ["I am OK", "No, panic!", "Reply", "Close"])
        screenshot("dialog")
        dialog.buttons["I am OK"].tap()
        try expectAnswer("ACT_OK")
        XCTAssertFalse(dialog.exists, "the dialog is still open")
        expectEvents("ACT_OK", "http")
        XCTAssertNil(wait(for: "event", 0) { $0["event"] as? String == "click" }, "opening the dialog was reported as a click")
        XCTAssertFalse(isInNotificationCenter(), "the notification is still there")
        XCTAssertEqual(answers(), 1)
    }

    /// Without an answer nothing is lost: the notification is back, and answering it there closes the dialog.
    func testPopup2AnswerInTheNotificationCenter() throws {
        armPush()
        app.terminate()
        _ = call("push", ["popup": true])
        openDialog()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(isInNotificationCenter(), "the notification did not come back")
        try tap("I am OK")
        try expectAnswer("ACT_OK")
        XCUIDevice.shared.press(.home)
        app.activate()
        sleep(2)
        XCTAssertFalse(dialog.exists, "the dialog is still open")
        XCTAssertEqual(answers(), 1)
    }

    /// The same with a notification that JavaScript has scheduled, and the dialog closed without an answer.
    func testPopup3CloseAndOpenAgain() throws {
        try arm(options: ["popup": true])
        XCUIDevice.shared.press(.home)
        app.terminate()
        openDialog()
        dialog.buttons["Close"].tap()
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 5), "the dialog is still open")
        app.terminate()
        XCTAssertTrue(isInNotificationCenter(), "the notification did not come back")
        openDialog()
        // The user or iOS ends the app while the dialog is open. iOS asks the app first if it may list the notification again
        sleep(1)
        app.terminate()
        XCTAssertTrue(isInNotificationCenter(), "the notification did not come back the second time")
        XCTAssertEqual(answers(), 0, "closing the dialog was taken for an answer")
        openDialog()
        dialog.buttons["No, panic!"].tap()
        try expectAnswer("ACT_PANIC")
        XCTAssertFalse(isInNotificationCenter(), "the notification is still there")
        XCTAssertEqual(answers(), 1)
    }

    func testPopup4TextInput() throws {
        armPush()
        app.terminate()
        _ = call("push", ["popup": true])
        openDialog()
        let field = dialog.textFields.firstMatch
        XCTAssertEqual(field.placeholderValue, "Type here")
        sleep(1)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "the keyboard opened by itself")
        XCTAssertFalse(dialog.buttons["Reply"].isEnabled, "an empty answer can be sent")
        field.tap()
        field.typeText("On my way")
        dialog.buttons["Reply"].tap()
        XCTAssertEqual(try expectAnswer("ACT_TEXT").data["text"] as? String, "On my way")
    }

    /// The dialog always shows the latest question.
    func testPopup5AnotherQuestion() throws {
        armPush()
        app.terminate()
        _ = call("push", ["popup": true, "text": "First question"])
        openDialog()
        XCTAssertTrue(dialog.staticTexts["First question"].exists)
        _ = call("push", ["popup": true, "text": "Second question"])
        XCTAssertTrue(dialog.staticTexts["Second question"].waitForExistence(timeout: 10), "a question while the app is open")
        XCUIDevice.shared.press(.home)
        sleep(2)
        _ = call("push", ["popup": true, "text": "Third question"])
        sleep(3)
        app.activate()
        XCTAssertTrue(dialog.staticTexts["Third question"].waitForExistence(timeout: 10), "a question while the app was in the background")
        XCTAssertEqual(app.alerts.count, 1)
        dialog.buttons["I am OK"].tap()
        try expectAnswer("ACT_OK")
        sleep(2)
        XCTAssertFalse(dialog.exists, "the dialog is still open")
        XCTAssertEqual(answers(), 1)
    }

    /// The page has removed the buttons since: then there is nothing to choose, and it is an ordinary tap.
    func testPopup6WithoutButtons() throws {
        try arm(delay: 5, options: ["popup": true], more: ["regroup": []])
        app.terminate()
        XCTAssertTrue(banner.waitForExistence(timeout: 60), "no notification")
        tapNotification()
        expectEvents("click")
        XCTAssertFalse(dialog.exists, "a dialog without buttons")
        XCTAssertEqual(answers(), 0, "the tap sent an answer")
    }

    func testPopup7Cancel() throws {
        try arm(delay: 3, options: ["popup": true], more: ["cancelAfter": 20_000])
        openDialog()
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 40), "cancel() did not close the dialog")
        XCTAssertFalse(isInNotificationCenter(), "the notification is still there")
        XCTAssertEqual(answers(), 0)
    }

    /// The page has already scheduled the next question under the same id: this one must not take its place.
    func testPopup8NextQuestionWithTheSameId() throws {
        launch("arm", ["options": ["popup": true, "iOSForeground": true], "series": [60]])
        XCTAssertNotNil(wait(for: "scheduled", 120), "the page did not schedule the next question")
        XCUIDevice.shared.press(.home)
        app.terminate()
        XCTAssertTrue(isInNotificationCenter(), "no notification")
        openDialog()
        XCTAssertTrue(dialog.staticTexts["Question 1"].exists)
        sleep(2)
        dialog.buttons["I am OK"].tap()
        XCTAssertNotNil(wait(for: "answer", 30, where: isQuestion(1)), "no answer to the first question")
        try tap("I am OK")
        XCTAssertNotNil(wait(for: "answer", 30, where: isQuestion(2)), "no answer to the second question")
        XCTAssertEqual(answers(), 2)
    }

    /// A notification without buttons replaces the question: the dialog closes, but nobody has tapped anything.
    func testPopup9AnotherNotificationWithoutButtons() throws {
        armPush()
        XCUIDevice.shared.press(.home)
        _ = call("push", ["popup": true])
        openDialog()
        _ = call("push", ["popup": true, "group": "LN_UNKNOWN"])
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 10), "the dialog is still open")
        XCTAssertNil(wait(for: "event", 4) { ["click", "clear"].contains($0["event"] as? String) }, "an event although nobody has tapped it")
        XCTAssertEqual(answers(), 0)
    }

    /// Only with --only testRealPush: somebody sends one of the requests that the driver prints, the test does the rest.
    func testRealPush() throws {
        armPush("real")
        app.terminate()
        _ = call("push", ["real": true])
        try tap("I am OK", within: 600)
        try expectAnswer("ACT_OK")
        XCTAssertNotEqual(app.state, .runningForeground)
    }

    // MARK: - Steps

    /// Start the app and let the page register the buttons. Nothing is scheduled, the server asks.
    func armPush(_ suite: String = "push") {
        launch(suite)
        allowNotifications(until: "armed")
        XCTAssertNotNil(wait(for: "armed", 120) { $0["canReceivePush"] as? Bool == true }, "the page did not register the buttons")
    }

    /// Close the app in the app switcher: open it, then throw the card off the screen.
    func swipeAway() {
        let bottom = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.999))
        bottom.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)),
                     withVelocity: .slow, thenHoldForDuration: 1)
        let card = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        card.press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)),
                   withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10), "still running, state \(app.state.rawValue)")
        XCUIDevice.shared.press(.home)
    }

    /// Start the app and let the page schedule a notification with buttons.
    func arm(delay: Int = 12, options: [String: Any] = [:], more: [String: Any] = [:]) throws {
        let trigger: [String: Any] = ["in": delay, "unit": "second"]
        launch("arm", more.merging(["options": options.merging(["trigger": trigger]) { $1 }]) { $1 })
        XCTAssertNotNil(wait(for: "armed", 120), "the page did not schedule the notification")
    }

    func launch(_ suite: String, _ more: [String: Any] = [:]) {
        let config: [String: Any] = ["server": server, "answer": env["LN_ANSWER"]!, "token": env["LN_TOKEN"]!,
                                     "host": env["LN_HOST"]!, "ready": env["LN_READY"]!, "suite": suite]
        app.launchEnvironment["LN_TESTS"] = json(config.merging(more) { $1 })
        app.launch()
    }

    /// iOS asks only once per installation.
    func allowNotifications(until type: String = "api") {
        let allow = springboard.buttons["Allow"]
        for _ in 0..<60 where wait(for: type, 0) == nil {
            if allow.waitForExistence(timeout: 1) { return allow.tap() }
        }
    }

    var banner: XCUIElement {
        springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Are you OK?'")).firstMatch
    }

    /// The same as an entry of the Notification Center.
    var entry: XCUIElement {
        springboard.buttons.matching(NSPredicate(format: "identifier == 'ListCell' AND label CONTAINS 'Are you OK?'")).firstMatch
    }

    var dialog: XCUIElement { app.alerts.firstMatch }

    /// Tap the test notification itself, as a banner or in the open Notification Center.
    func tapNotification() {
        XCTAssertTrue(banner.waitForExistence(timeout: 60), "no notification")
        banner.tap()
        // In the Notification Center iOS 27 answers the tap with this button
        let open = springboard.buttons["Open"].firstMatch
        if open.waitForExistence(timeout: 2) { open.tap() }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "the tap did not open the app")
    }

    func openDialog() {
        tapNotification()
        XCTAssertTrue(dialog.waitForExistence(timeout: 20), "no dialog")
    }

    /// Leaves the Notification Center open.
    func isInNotificationCenter() -> Bool {
        XCUIDevice.shared.press(.home)
        sleep(1)
        XCTAssertTrue(banner.waitForNonExistence(timeout: 15), "the banner is in the way")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.001))
            .press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.8)))
        XCTAssertTrue(springboard.otherElements["lockscreen-date-view"].waitForExistence(timeout: 5), "the Notification Center did not open")
        return entry.waitForExistence(timeout: 5)
    }

    func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Expand the test notification, as a banner or in the open Notification Center, and tap one of its buttons.
    func tap(_ button: String, within seconds: TimeInterval = 60) throws {
        if entry.exists {
            entry.swipeLeft(velocity: .slow)
            springboard.buttons["View"].firstMatch.tap()
        } else {
            XCTAssertTrue(banner.waitForExistence(timeout: seconds), "no notification")
            banner.press(forDuration: 1.2)
        }
        let element = springboard.buttons[button].firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 10), "no button \(button): \(springboard.debugDescription)")
        element.tap()
    }

    @discardableResult
    func expectAnswer(_ action: String) throws -> Entry {
        let answer = try XCTUnwrap(wait(for: "answer", 30), "the server got nothing")
        XCTAssertEqual(answer.data["action"] as? String, action)
        XCTAssertEqual(answer.headers["authorization"] as? String, "Bearer \(env["LN_TOKEN"]!)")
        return answer
    }

    func expectEvents(_ names: String...) {
        for name in names {
            XCTAssertNotNil(wait(for: "event", 60) { $0["event"] as? String == name }, "JavaScript did not get the event \(name)")
        }
    }

    /// If an answer belongs to this question of the option series.
    func isQuestion(_ number: Int) -> ([String: Any]) -> Bool {
        { ($0["body"] as? [String: Any])?["number"] as? Int == number }
    }

    func answers() -> Int { call("log").filter { $0["type"] as? String == "answer" }.count }

    /// The next start of the app knows what happened while it was not running, and does not send again.
    func verify(_ answer: Entry, state: String) throws {
        sleep(2)   // launch() ends the process, which has to store the reply of the server first
        launch("verify")
        let report = try XCTUnwrap(wait(for: "verify", 120)).data
        let results = report["results"] as! [[String: Any]]
        XCTAssertEqual(results.map { $0["state"] as! String }, [state])
        XCTAssertEqual(results.first?["requestId"] as? String, answer.data["requestId"] as? String)
        XCTAssertEqual(results.first?["attempts"] as? Int, answers())
    }

    // MARK: - Mock server

    struct Entry { let data: [String: Any]; let headers: [String: Any] }

    func wait(for type: String, _ seconds: TimeInterval, where match: ([String: Any]) -> Bool = { _ in true }) -> Entry? {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            for entry in call("log") where entry["type"] as? String == type {
                let data = entry["data"] as? [String: Any] ?? [:]
                if match(data) { return Entry(data: data, headers: entry["headers"] as? [String: Any] ?? [:]) }
            }
            usleep(200_000)
        } while Date() < end
        return nil
    }

    func call(_ path: String, _ data: [String: Any] = [:]) -> [[String: Any]] {
        let done = expectation(description: path)
        var log: [[String: Any]] = []
        var request = URLRequest(url: URL(string: "\(server)/\(path)")!)
        request.httpMethod = "POST"
        request.httpBody = Data(json(data).utf8)
        URLSession.shared.dataTask(with: request) { data, _, _ in
            log = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 20)
        return log
    }

    func json(_ object: Any) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object, options: .sortedKeys), encoding: .utf8)!
    }
}
