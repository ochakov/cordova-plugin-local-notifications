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
        try arm(update: ["text": "Changed by update()"])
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
    func arm(delay: Int = 12, update: [String: Any]? = nil) throws {
        launch("arm", options: ["trigger": ["in": delay, "unit": "second"]], update: update)
        XCTAssertNotNil(wait(for: "armed", 120), "the page did not schedule the notification")
    }

    func launch(_ suite: String, options: [String: Any] = [:], update: [String: Any]? = nil) {
        var config: [String: Any] = ["server": server, "answer": env["LN_ANSWER"]!, "token": env["LN_TOKEN"]!,
                                     "host": env["LN_HOST"]!, "ready": env["LN_READY"]!, "suite": suite, "options": options]
        config["update"] = update
        app.launchEnvironment["LN_TESTS"] = json(config)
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

    /// Expand the banner of the test notification and tap one of its buttons.
    func tap(_ button: String, within seconds: TimeInterval = 60) throws {
        let banner = self.banner
        XCTAssertTrue(banner.waitForExistence(timeout: seconds), "no notification")
        banner.press(forDuration: 1.2)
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
