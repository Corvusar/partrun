import XCTest

/// Creates accounts, so it only runs against a disposable server.
/// Set TEST_RUNNER_PARTRUN_SERVER=http://localhost:PORT for xcodebuild.
final class PartRunUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let server = ProcessInfo.processInfo.environment["PARTRUN_SERVER"] else {
            throw XCTSkip("Set TEST_RUNNER_PARTRUN_SERVER to a disposable local server.")
        }
        guard let url = URL(string: server), url.host == "localhost", url.port != nil else {
            throw XCTSkip("Use a disposable localhost fixture.")
        }
        // A test that failed on its side leaves the simulator that way.
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchEnvironment["PARTRUN_SERVER"] = server
        // A previous run may have used a different loopback port.
        app.launchArguments += ["-lastServer", server]
        app.launch()
    }

    @MainActor
    func testBOMConflict() async throws {
        let base = try XCTUnwrap(URL(string: try XCTUnwrap(app.launchEnvironment["PARTRUN_SERVER"])))
        var token: String?
        func send(_ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: base.appending(path: "v1/" + path))
            request.setValue(UUID().uuidString, forHTTPHeaderField: "X-PartRun-Device")
            if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
            if let body {
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertTrue((200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let login = try await send("accounts", [:])
        token = try XCTUnwrap(login["token"] as? String)
        // A completed stop cannot advance while the ledger is blocked by a refused edit.
        let shop = UUID().uuidString
        _ = try await send("commands", ["type": "saveShop", "id": UUID().uuidString, "shopID": shop,
                                      "name": "Test shop", "address": "Example Street"])
        _ = try await send("commands", ["type": "planRun", "id": UUID().uuidString,
                                      "stops": [["shopID": shop, "partIDs": ["connector"]]]])
        _ = try await send("commands", ["type": "receive", "id": UUID().uuidString,
                                      "partID": "connector", "quantity": "4"])
        let initial = try await send("snapshot")
        let expectedCursor = try XCTUnwrap(initial["cursor"] as? Int) + 2
        let lines = try XCTUnwrap(initial["demand"] as? [[String: Any]])
        let line = try XCTUnwrap(lines.first { $0["quantity"] as? String == "1" }?["id"] as? String)
        if !app.buttons["I have a recovery key"].waitForExistence(timeout: 5) { signOut() }
        recover(key: try XCTUnwrap(login["recoveryKey"] as? String))
        XCTAssertTrue(app.buttons["record.bearing"].waitForExistence(timeout: 20))
        setPause(on: true)
        tab("Projects").tap()
        app.staticTexts["CNC Prototype"].firstMatch.tap()
        app.buttons["Edit · Revision 1"].firstMatch.tap()
        let quantity = app.textFields["bom.quantity"]
        quantity.tap()
        quantity.typeText(XCUIKeyboardKey.delete.rawValue + "8")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Edit · Revision 2"].firstMatch.waitForExistence(timeout: 6))
        _ = try await send("commands", ["type": "editLine", "id": UUID().uuidString,
            "lineID": line, "baseRevision": 1, "quantity": "6", "reference": "CAD"])
        setPause(on: false)
        tab("Projects").tap()
        let reapply = app.buttons["Apply my edit to this revision"].firstMatch
        XCTAssertTrue(reapply.waitForExistence(timeout: 15))
        tab("Run").tap()
        let visit = app.buttons["Mark Visited"]
        XCTAssertTrue(visit.waitForExistence(timeout: 5))
        XCTAssertFalse(visit.isEnabled)
        expect(app.buttons["Sync status"], "1 needs review")
        tab("Projects").tap()
        reapply.tap()
        XCTAssertTrue(app.buttons["Edit · Revision 3"].firstMatch.waitForExistence(timeout: 15))
        // Local revision 3 is optimistic. Check that the service actually committed it.
        var final = try await send("snapshot")
        for _ in 0..<20 where final["cursor"] as? Int != expectedCursor {
            try await Task.sleep(for: .milliseconds(500))
            final = try await send("snapshot")
        }
        XCTAssertEqual(final["cursor"] as? Int, expectedCursor)
        let saved = try XCTUnwrap(final["demand"] as? [[String: Any]])
        XCTAssertTrue(saved.contains { $0["id"] as? String == line && $0["quantity"] as? String == "8" })
        signOut()
    }

    /// A second device revises the approved BOM while the iPhone is offline.
    @MainActor
    func testOfflineRevisionAndPartSwap() async throws {
        let base = try XCTUnwrap(URL(string: try XCTUnwrap(app.launchEnvironment["PARTRUN_SERVER"])))
        var token: String?
        func request(_ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
            var req = URLRequest(url: base.appending(path: "v1/" + path))
            req.setValue(UUID().uuidString, forHTTPHeaderField: "X-PartRun-Device")
            if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
            if let body {
                req.httpMethod = "POST"
                req.httpBody = try JSONSerialization.data(withJSONObject: body)
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let (data, response) = try await URLSession.shared.data(for: req)
            XCTAssertTrue((200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        func revise(_ line: String, part: String, count: String) async throws {
            let id = UUID().uuidString
            _ = try await request("commands", ["id": id, "type": "propose", "lineID": line,
                                              "baseRevision": 1, "partID": part, "quantity": count])
            _ = try await request("commands", ["id": UUID().uuidString, "type": "approve", "proposalID": id])
        }
        let login = try await request("accounts", [:])
        let key = try XCTUnwrap(login["recoveryKey"] as? String)
        token = try XCTUnwrap(login["token"] as? String)
        let initial = try await request("snapshot")
        let lines = try XCTUnwrap(initial["demand"] as? [[String: Any]]).filter { $0["part_id"] as? String == "bearing" }
        XCTAssertEqual(lines.count, 2)
        let robot = try XCTUnwrap(lines.first { $0["quantity"] as? String == "3" }?["id"] as? String)
        let cnc = try XCTUnwrap(lines.first { $0["quantity"] as? String == "1" }?["id"] as? String)
        let restore = app.buttons["I have a recovery key"]
        if !restore.waitForExistence(timeout: 5) { signOut() }
        app.buttons["PartRun server"].tap()
        recover(key: key)
        let record = app.buttons["record.bearing"]
        XCTAssertTrue(record.waitForExistence(timeout: 20))
        expect(record, "4 to buy")
        setPause(on: true)
        tab("Run").tap()
        record.tap()
        app.buttons["Save purchase"].tap()
        expect(record, "0 to buy")
        app.terminate()
        try await revise(robot, part: "bearing", count: "5")
        app.launch()
        if restore.waitForExistence(timeout: 5) { recover(key: key) }
        XCTAssertTrue(record.waitForExistence(timeout: 20))
        expect(record, "2 to buy")
        let updated = try await request("snapshot")
        let receipts = try XCTUnwrap(updated["receipts"] as? [[String: Any]])
        XCTAssertEqual(receipts.count, 1)
        XCTAssertEqual(receipts.first?["quantity"] as? String, "4")
        let balances = try XCTUnwrap(updated["balances"] as? [[String: Any]])
            .filter { $0["part_id"] as? String == "bearing" }
        XCTAssertEqual(balances.compactMap { $0["quantity"] as? String }.sorted(), ["1", "5"])

        setPause(on: true)
        tab("Run").tap()
        record.tap()
        app.buttons["Save purchase"].tap()
        expect(record, "0 to buy")
        try await revise(cnc, part: "bolt", count: "1")
        setPause(on: false)
        tab("Run").tap()
        expect(record, "2 to buy")
        let final = try await request("snapshot")
        let held = try XCTUnwrap(final["receipts"] as? [[String: Any]])
        XCTAssertEqual(held.count, 2)
        XCTAssertTrue(held.allSatisfy { $0["review"] as? Bool == true })
        signOut()
    }

    /// The undo time ends while a slow sync is still running. The purchase must go out by itself afterwards.
    @MainActor
    func testPurchaseDuringSlowSync() async throws {
        guard let slow = ProcessInfo.processInfo.environment["PARTRUN_SLOW_SERVER"] else {
            throw XCTSkip("Set TEST_RUNNER_PARTRUN_SLOW_SERVER to tools/slow_server.py.")
        }
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        if !app.buttons["I have a recovery key"].waitForExistence(timeout: 5) { signOut() }
        app.terminate()
        app.launchEnvironment["PARTRUN_SERVER"] = slow
        app.launchArguments += ["-lastServer", slow]
        app.launch()
        signIn(key)
        // The first sync has to finish before anything can be recorded.
        try await Task.sleep(for: .seconds(10))
        app.buttons["record.bearing"].tap()
        app.buttons["Save purchase"].tap()
        expect(app.buttons["record.bearing"], "0 to buy")
        try await eventually(within: 20) {
            (try await fixture.get("snapshot")["receipts"] as? [[String: Any]])?.count == 1
        }
        signOut()
    }

    @MainActor
    func testProjectOfflineCreationAndStock() async throws {
        let base = try XCTUnwrap(URL(string: try XCTUnwrap(app.launchEnvironment["PARTRUN_SERVER"])))
        var req = URLRequest(url: base.appending(path: "v1/accounts"))
        req.httpMethod = "POST"
        req.setValue(UUID().uuidString, forHTTPHeaderField: "X-PartRun-Device")
        let (body, _) = try await URLSession.shared.data(for: req)
        let login = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        let key = try XCTUnwrap(login["recoveryKey"])
        let token = try XCTUnwrap(login["token"])
        let restore = app.buttons["I have a recovery key"]
        if !restore.waitForExistence(timeout: 5) { signOut() }
        recover(key: key)
        XCTAssertTrue(app.buttons["record.bearing"].waitForExistence(timeout: 20))
        setPause(on: true)
        tab("Projects").tap()
        app.buttons["New project"].tap()
        let name = app.textFields["Project name"]
        name.tap()
        name.typeText("Lab build")
        app.buttons["Create"].tap()
        let project = app.staticTexts["Lab build"].firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 6))
        project.tap()
        app.buttons["Add part"].tap()
        let code = app.textFields["Part number"]
        code.tap()
        code.typeText("R-10K")
        let partName = app.textFields["Part name"]
        partName.tap()
        partName.typeText("Resistor")
        app.buttons["Electronic"].tap()
        app.buttons["Save"].tap()
        let row = app.staticTexts["R-10K"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        app.buttons["Edit · Revision 1"].firstMatch.tap()
        let quantity = app.textFields["bom.quantity"]
        quantity.tap()
        quantity.typeText(XCUIKeyboardKey.delete.rawValue + "5")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Edit · Revision 2"].waitForExistence(timeout: 6))
        app.terminate()
        app.launch()
        if restore.waitForExistence(timeout: 5) { recover(key: key) }
        XCTAssertTrue(tab("Projects").waitForExistence(timeout: 20))

        func snapshot() async throws -> [String: Any] {
            var read = URLRequest(url: base.appending(path: "v1/snapshot"))
            read.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            let (data, _) = try await URLSession.shared.data(for: read)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        var data = try await snapshot()
        for _ in 0..<20 where data["cursor"] as? Int != 3 {
            try await Task.sleep(for: .milliseconds(500))
            data = try await snapshot()
        }
        XCTAssertEqual(data["cursor"] as? Int, 3)
        let lines = try XCTUnwrap(data["demand"] as? [[String: Any]])
        XCTAssertTrue(lines.contains { $0["quantity"] as? String == "5" && $0["revision"] as? Int == 2 })
        tab("Projects").tap()
        project.tap()
        row.tap()
        app.buttons["Stock and orders"].firstMatch.tap()
        app.buttons["Record order"].tap()
        app.buttons["Use all 5"].tap()
        app.buttons["Confirm"].tap()
        let receive = app.buttons["Receive"].firstMatch
        XCTAssertTrue(receive.waitForExistence(timeout: 15))
        receive.tap()
        app.buttons["Confirm"].tap()
        XCTAssertTrue(app.staticTexts["4 of 5 still due"].waitForExistence(timeout: 15))
        let final = try await snapshot()
        let balances = try XCTUnwrap(final["balances"] as? [[String: Any]])
        XCTAssertTrue(balances.contains {
            $0["reserved"] as? String == "1" && $0["incoming"] as? String == "4" && $0["to_buy"] as? String == "0"
        })
        signOut()
    }

    func testPurchaseUndoOfflineAndRecovery() {
        let create = app.buttons["Create account"]
        if !create.waitForExistence(timeout: 10) { signOut() }
        XCTAssertTrue(create.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Self-hosted"].exists)
        // An earlier run may have left another server selected.
        app.buttons["PartRun server"].tap()
        app.buttons["Try recording one bearing"].tap()
        capture("1-welcome")
        create.tap()

        let key = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "prk1.")).firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 25))
        let recoveryKey = key.label
        app.buttons["I saved it"].tap()
        app.buttons["Yes, continue"].tap()

        let record = app.buttons["record.bearing"]
        XCTAssertTrue(record.waitForExistence(timeout: 25))
        expect(record, "4 to buy")
        capture("3-run")

        // A slip is undone before the server hears about it.
        record.tap()
        XCTAssertTrue(app.buttons["Save purchase"].waitForExistence(timeout: 5))
        capture("4-purchase")
        app.buttons["Save purchase"].tap()
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        capture("5-undo")
        undo.tap()
        expect(record, "4 to buy")

        setPause(on: true)
        tab("Run").tap()
        record.tap()
        app.buttons["One fewer"].tap()
        app.buttons["One fewer"].tap()
        XCTAssertTrue(app.staticTexts["Leaves 2 to buy"].waitForExistence(timeout: 5))
        app.buttons["Save purchase"].tap()
        expect(record, "2 to buy")
        // Let the undo window close, so only the pause is holding the purchase.
        XCTAssertTrue(undo.waitForNonExistence(timeout: 12))
        expect(app.buttons["Sync status"], "Paused · 1 waiting")
        capture("6-offline")

        app.staticTexts["608-2RS"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Show at counter"].waitForExistence(timeout: 5))
        capture("7-part")
        app.buttons["Show at counter"].tap()
        XCTAssertTrue(app.staticTexts["× 2"].waitForExistence(timeout: 5))
        capture("8-counter")
        app.buttons["Close"].tap()

        tab("Projects").tap()
        XCTAssertTrue(app.staticTexts["Robot V2"].waitForExistence(timeout: 5))
        capture("9-projects")
        app.staticTexts["Robot V2"].tap()
        XCTAssertTrue(app.staticTexts["M5 × 25"].waitForExistence(timeout: 5))
        capture("10-project")

        // Signing out keeps the unsent purchase for this account.
        signOut()
        recover(key: recoveryKey)
        XCTAssertTrue(record.waitForExistence(timeout: 25))
        expect(record, "2 to buy")

        app.terminate()
        app.launch()
        let restore = app.buttons["I have a recovery key"]
        // Unsigned builds may have no usable Keychain. Recovery must still
        // reconnect the durable SQLite outbox.
        if restore.waitForExistence(timeout: 5) { recover(key: recoveryKey) }
        XCTAssertTrue(record.waitForExistence(timeout: 25))
        expect(record, "2 to buy")
        signOut()
        XCTAssertTrue(restore.waitForExistence(timeout: 20))
        recover(key: recoveryKey)
        XCTAssertTrue(record.waitForExistence(timeout: 25))
        expect(record, "2 to buy")

        // Swiping a row records everything that is left.
        record.swipeRight(velocity: .slow)
        let gotAll = app.buttons["Got all 2"]
        if gotAll.waitForExistence(timeout: 2) { gotAll.tap() }
        // The row moves to Covered, which can be off screen at large text sizes.
        XCTAssertTrue(app.staticTexts["Recorded 2 × 608-2RS"].waitForExistence(timeout: 10))
        capture("11-covered")
    }

    /// The new key takes over only after it has been entered back. Then nothing older gets in, and this iPhone stays.
    @MainActor
    func testReplaceRecoveryKey() async throws {
        let fixture = try Fixture(app: app)
        let old = try await fixture.account()
        let computer = try await fixture.connect("Bench PC")
        signIn(old)
        let new = try startReplacing(old, wrongFirst: true)
        // Not yet: the old key still works, and it isn't taken for the new one.
        var status = try await fixture.call("POST", "sessions", ["key": new], token: "").0
        XCTAssertEqual(status, 401)
        status = try await fixture.call("POST", "sessions", ["key": old], token: "").0
        XCTAssertEqual(status, 200)
        fill("New recovery key", old)
        tapFront("Replace recovery key")
        XCTAssertTrue(element("That’s the old key").waitForExistence(timeout: 5))
        capture("key-old-refused")
        fill("New recovery key", new)
        tapFront("Replace recovery key")
        XCTAssertTrue(app.navigationBars["Key replaced"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Bench PC"].firstMatch.exists)
        capture("key-replaced")
        status = try await fixture.call("POST", "sessions", ["key": old], token: "").0
        XCTAssertEqual(status, 401)
        status = try await fixture.call("GET", "session", nil, token: computer).0
        XCTAssertEqual(status, 401)
        try await fixture.signIn(new)
        app.buttons["Done"].firstMatch.tap()

        // Still signed in, and still syncing.
        tab("Run").tap()
        app.buttons["record.bearing"].tap()
        XCTAssertTrue(app.buttons["Save purchase"].waitForExistence(timeout: 5))
        app.buttons["Save purchase"].tap()
        try await eventually(within: 25) {
            (try await fixture.get("snapshot")["receipts"] as? [[String: Any]])?.count == 1
        }
        signOut()
    }

    /// A purchase this iPhone hadn't sent survives another phone replacing the key, and goes out once.
    @MainActor
    func testUnsentPurchaseAfterKeyReplacedElsewhere() async throws {
        let fixture = try Fixture(app: app)
        let old = try await fixture.account()
        signIn(old)
        setPause(on: true)
        tab("Run").tap()
        app.buttons["record.bearing"].tap()
        XCTAssertTrue(app.buttons["Save purchase"].waitForExistence(timeout: 5))
        app.buttons["Save purchase"].tap()
        expect(app.buttons["record.bearing"], "0 to buy")
        XCTAssertTrue(app.buttons["Undo"].waitForNonExistence(timeout: 12))
        let new = try await fixture.replaceKey(old)
        // Syncing again signs this iPhone out at once, so the switch may be gone before it can be read.
        tab("Settings").tap()
        XCTAssertTrue(app.switches["Pause network sync"].waitForExistence(timeout: 5))
        flip(app.switches["Pause network sync"])
        XCTAssertTrue(app.buttons["I have a recovery key"].waitForExistence(timeout: 20))
        XCTAssertTrue(element("This iPhone was signed out").exists)
        capture("key-replaced-elsewhere")
        var receipts = try await fixture.get("snapshot")["receipts"] as? [[String: Any]]
        XCTAssertEqual(receipts?.count, 0)
        recover(key: new)
        XCTAssertTrue(app.buttons["record.bearing"].waitForExistence(timeout: 20))
        try await eventually(within: 20) {
            (try await fixture.get("snapshot")["receipts"] as? [[String: Any]])?.count == 1
        }
        try await Task.sleep(for: .seconds(2))
        receipts = try await fixture.get("snapshot")["receipts"] as? [[String: Any]]
        XCTAssertEqual(receipts?.count, 1)
        expect(app.buttons["record.bearing"], "0 to buy")
        signOut()
    }

    /// The server changes the key but its answer never arrives, while a slow sync still uses the old session.
    @MainActor
    func testReplacedKeyWhenTheAnswerIsLost() async throws {
        guard let slow = ProcessInfo.processInfo.environment["PARTRUN_SLOW_SERVER"] else {
            throw XCTSkip("Set TEST_RUNNER_PARTRUN_SLOW_SERVER to tools/slow_server.py.")
        }
        let fixture = try Fixture(app: app)
        let old = try await fixture.account()
        _ = try await fixture.connect("Bench PC")
        if !app.buttons["I have a recovery key"].waitForExistence(timeout: 5) { signOut() }
        app.terminate()
        app.launchEnvironment["PARTRUN_SERVER"] = slow
        app.launchArguments += ["-lastServer", slow]
        app.launch()
        signIn(old)
        let new = try startReplacing(old)
        fill("New recovery key", new)
        tapFront("Replace recovery key")
        XCTAssertTrue(app.navigationBars["Key replaced"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Bench PC"].firstMatch.exists)
        app.buttons["Done"].firstMatch.tap()
        // Long enough for a sync that began with the old session to be refused.
        try await Task.sleep(for: .seconds(18))
        XCTAssertFalse(app.buttons["I have a recovery key"].exists)
        XCTAssertTrue(tab("Run").exists)
        let status = try await fixture.call("POST", "sessions", ["key": old], token: "").0
        XCTAssertEqual(status, 401)
        signOut()
    }

    /// Settings up to the step that asks for the new key. Returns it.
    private func startReplacing(_ current: String, wrongFirst: Bool = false) throws -> String {
        tab("Settings").tap()
        let row = app.buttons["Replace recovery key"].firstMatch
        XCTAssertTrue(app.switches["Pause network sync"].waitForExistence(timeout: 5))
        for _ in 0..<6 where !(row.exists && row.isHittable) { app.swipeUp() }
        row.tap()
        let field = app.secureTextFields["Current recovery key"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // The warnings can fill the whole sheet at accessibility sizes.
        for _ in 0..<4 where !field.isHittable { app.swipeUp() }
        XCTAssertTrue(field.isHittable)
        capture("key-current")
        if wrongFirst {
            fill("Current recovery key", String(current.dropLast(4)) + "AAAA")
            app.buttons["Make a new key"].tap()
            let warning = element("This isn’t the current recovery key")
            XCTAssertTrue(warning.waitForExistence(timeout: 10))
            if app.keyboards.firstMatch.exists {
                XCTAssertLessThanOrEqual(warning.frame.maxY, app.keyboards.firstMatch.frame.minY)
            }
            capture("key-current-refused")
        }
        fill("Current recovery key", current)
        app.buttons["Make a new key"].tap()
        let shown = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "prk1.")).firstMatch
        XCTAssertTrue(shown.waitForExistence(timeout: 20))
        capture("key-new")
        let new = shown.label
        XCTAssertNotEqual(new, current)
        app.buttons["I saved it"].tap()
        XCTAssertTrue(app.secureTextFields["New recovery key"].waitForExistence(timeout: 5))
        return new
    }

    /// A sheet's button can share its title with one behind it.
    private func tapFront(_ title: String) {
        app.buttons.matching(NSPredicate(format: "label == %@", title)).allElementsBoundByIndex.last { $0.isHittable }?.tap()
    }

    private func fill(_ name: String, _ text: String) {
        let field = app.secureTextFields[name]
        XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 10))
        field.tap()
        // On a cold simulator the first tap can race keyboard startup. Retry focus
        // before entering anything, never replay a partially entered key.
        if !app.keyboards.firstMatch.waitForExistence(timeout: 4) { field.tap() }
        if (field.value as? String)?.contains("•") == true {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count))
        }
        field.typeText(text)
    }

    private func expect(_ element: XCUIElement, _ value: String) {
        let matches = expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: element)
        wait(for: [matches], timeout: 15)
    }

    @MainActor
    func testEmptyRunScopes() async throws {
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        let shop = UUID().uuidString
        try await fixture.command("project", ["name": "Empty project"])
        try await fixture.command("saveShop", ["shopID": shop, "name": "Empty stop", "address": "Example Street"])
        try await fixture.command("planRun", ["stops": [["shopID": shop, "partIDs": [String]()]]])
        signIn(key)
        setPause(on: true)
        tab("Run").tap()
        app.buttons["record.bearing"].tap()
        app.buttons["Save purchase"].tap()
        let sync = app.buttons["Sync status"]
        expect(sync, "Paused · 1 waiting")
        let filter = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show'")).firstMatch
        filter.tap()
        app.buttons["Empty stop"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["No parts assigned to Empty stop"].waitForExistence(timeout: 5))
        expect(sync, "Paused · 1 waiting")
        capture("empty-stop")
        app.buttons["Choose Parts"].tap()
        XCTAssertTrue(app.navigationBars["Choose Parts"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.tap()
        filter.tap()
        app.buttons["Empty project"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Nothing to buy for Empty project"].waitForExistence(timeout: 5))
        expect(sync, "Paused · 1 waiting")
        capture("empty-project")
        app.buttons["Add part"].tap()
        XCTAssertTrue(app.navigationBars["Add part"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.tap()
    }

    @MainActor
    func testScopedPurchaseAndCounter() async throws {
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        let rig = UUID().uuidString
        try await fixture.command("project", ["name": "Rig"], id: rig)
        try await fixture.command("addLine", ["projectID": rig, "partID": "bearing", "quantity": "2"])
        signIn(key)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show'")).firstMatch.tap()
        app.buttons["Rig"].firstMatch.tap()
        let record = app.buttons["record.bearing"]
        expect(record, "2 to buy")
        record.tap()
        let quantity = app.textFields["purchase.quantity"]
        expect(quantity, "2")
        app.buttons["Cancel"].firstMatch.tap()
        app.staticTexts["608-2RS"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Show at counter"].waitForExistence(timeout: 5))
        app.buttons["Show at counter"].tap()
        XCTAssertTrue(app.staticTexts["× 2"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        let action = app.buttons["Record purchase"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        let actionY = action.frame.midY
        app.buttons["Record purchase"].tap()
        expect(quantity, "2")
        app.buttons["Save purchase"].tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 5))
        capture("part-undo")
        XCTAssertLessThan(app.buttons["Undo"].frame.maxY, action.frame.minY)
        XCTAssertEqual(action.frame.midY, actionY, accuracy: 2)
        app.buttons["Undo"].tap()
        app.buttons["Record purchase"].tap()
        expect(quantity, "2")
        app.buttons["Save purchase"].tap()
        try await eventually(within: 20) {
            let lines = try await fixture.lines("bearing")
            return lines.contains { $0["project"] as? String == "Rig" && $0["toBuy"] as? Int == 0 }
                && lines.compactMap { $0["toBuy"] as? Int }.reduce(0, +) == 4
        }
    }

    @MainActor
    func testLargeOrderAndLongCode() async throws {
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        let rig = UUID().uuidString, id = UUID().uuidString.lowercased()
        let code = "GRM188R71H104KA93D"
        try await fixture.command("project", ["name": "Bulk"], id: rig)
        try await fixture.command("addLine", ["projectID": rig, "quantity": "1500",
                                             "part": ["code": code, "name": "Capacitor", "category": "electronic"]], id: id)
        signIn(key)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show'")).firstMatch.tap()
        app.buttons["Bulk"].firstMatch.tap()
        let record = app.buttons["record." + id]
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.swipeRight(velocity: .slow)
        if app.buttons["Record purchase"].waitForExistence(timeout: 2) { app.buttons["Record purchase"].tap() }
        expect(app.textFields["purchase.quantity"], "999")
        XCTAssertFalse(app.buttons["All 999"].exists)
        app.buttons["Cancel"].firstMatch.tap()
        app.staticTexts[code].firstMatch.tap()
        app.buttons["Show at counter"].tap()
        let number = app.staticTexts[code].firstMatch
        XCTAssertTrue(number.waitForExistence(timeout: 5))
        XCTAssertTrue(app.frame.contains(number.frame))
        capture("counter-long-code")
        // At the default size the fixture fits two large-title lines.
        XCTAssertLessThan(number.frame.height, 100, "The code left a character on a third line")
    }

    /// Shops and a run seeded through the API: the next stop leads Run and advances after a visit.
    @MainActor
    func testExpeditionNextStop() async throws {
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        let karakoy = UUID().uuidString, perpa = UUID().uuidString
        try await fixture.command("saveShop", ["shopID": karakoy, "name": "Karaköy Rulman",
                                               "address": "Kemankeş Cd. 12", "latitude": 41.0236, "longitude": 28.9772])
        try await fixture.command("saveShop", ["shopID": perpa, "name": "Perpa & Co", "address": "Okmeydanı"])
        try await fixture.command("planRun", ["stops": [["shopID": karakoy, "partIDs": ["bearing", "bolt"]],
                                                        ["shopID": perpa, "partIDs": ["connector"]]]])
        signIn(key)
        XCTAssertTrue(app.staticTexts["Next stop · 1"].waitForExistence(timeout: 10))
        app.staticTexts["Karaköy Rulman"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Stop 1"].waitForExistence(timeout: 5))
        let stopRecord = app.buttons["record.bearing"]
        XCTAssertTrue(stopRecord.waitForExistence(timeout: 5))
        let action = app.buttons["Mark Visited"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        let actionY = action.frame.midY
        stopRecord.tap()
        app.buttons["Save purchase"].tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 5))
        capture("stop-undo")
        XCTAssertLessThan(app.buttons["Undo"].frame.maxY, action.frame.minY)
        XCTAssertEqual(action.frame.midY, actionY, accuracy: 2)
        app.buttons["Undo"].tap()
        expect(stopRecord, "4 to buy")
        app.buttons["Mark Visited"].firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Next stop · 2"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Perpa & Co"].exists)
        try await eventually {
            let stops = try await fixture.get("workspace")["stops"] as? [[String: Any]]
            return stops?.first?["visited"] as? Bool == true
        }
    }

    /// Free stock on a Run row is used in one tap, and Inventory lists every part, printed ones too, until it's narrowed.
    @MainActor
    func testUseStockAndInventory() async throws {
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        try await fixture.command("receive", ["partID": "bearing", "quantity": "5", "stockOnly": true])
        try await fixture.command("receive", ["partID": "bearing", "quantity": "2", "stockOnly": true])
        signIn(key)
        XCTAssertTrue(app.staticTexts["7 free in stock"].waitForExistence(timeout: 10))
        app.buttons["useStock.bearing"].tap()
        XCTAssertFalse(app.buttons["useStock.bearing"].waitForExistence(timeout: 3))
        try await eventually { try await fixture.lines("bearing").allSatisfy { $0["toBuy"] as? Int == 0 } }
        // A printed part from the shelf, with a tag, that no project asked for.
        try await fixture.command("addStock", ["quantity": "2", "part": ["name": "Hub", "code": "Mini-Hub",
                                                                         "category": "printed", "tags": ["wheel"]]])
        tab("Inventory").tap()
        let bearing = row("608-2RS"), hub = row("Mini-Hub"), bolt = row("M5 × 25")
        XCTAssertTrue(bearing.waitForExistence(timeout: 10))
        for _ in 0..<3 where !hub.exists {
            pullToRefresh()
            _ = hub.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(hub.exists)
        XCTAssertTrue(bearing.label.contains("7 on hand · 3 free"), bearing.label)
        XCTAssertTrue(bearing.label.contains("Robot V2 · has 3 of 3"), bearing.label)
        // Nobody has this one yet, so it takes asking for.
        XCTAssertFalse(bolt.exists)
        capture("inventory")
        app.buttons["inventoryFilter"].tap()
        app.buttons["Include parts not on hand"].firstMatch.tap()
        XCTAssertTrue(bolt.waitForExistence(timeout: 5))
        XCTAssertTrue(bolt.label.contains("None on hand"), bolt.label)
        app.buttons["Free"].firstMatch.tap()
        XCTAssertTrue(bolt.waitForNonExistence(timeout: 5))
        XCTAssertTrue(bearing.exists && hub.exists)
        app.buttons["inventoryFilter"].tap()
        capture("inventory-filter")
        app.buttons["Not printed"].firstMatch.tap()
        XCTAssertTrue(hub.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Only: Not printed"].exists || app.descendants(matching: .any)["Only: Not printed"].firstMatch.exists)
        app.buttons["clearFilters"].tap()
        XCTAssertTrue(hub.waitForExistence(timeout: 5))
        app.buttons["On Order"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Clear All Filters"].waitForExistence(timeout: 5))
        app.buttons["Clear All Filters"].tap()
        XCTAssertTrue(hub.waitForExistence(timeout: 5))
        XCTAssertFalse(bolt.exists)

        // A tag picked from the search field narrows the list like the menu does.
        app.swipeDown()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        capture("inventory-suggestions")
        app.buttons["wheel"].firstMatch.tap()
        XCTAssertTrue(bearing.waitForNonExistence(timeout: 5))
        XCTAssertTrue(hub.exists)
        capture("inventory-token")
    }

    /// Tags and prices from the phone: an estimate, what a purchase cost, the project's total, and the switch that hides it all.
    @MainActor
    func testTagsAndPrices() async throws {
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        func part() async throws -> [String: Any] {
            let parts = try await fixture.get("workspace")["parts"] as? [[String: Any]] ?? []
            return parts.first { $0["id"] as? String == "connector" } ?? [:]
        }
        signIn(key)
        app.staticTexts["XT60"].firstMatch.tap()
        XCTAssertTrue(app.buttons["editTags"].waitForExistence(timeout: 5))
        app.buttons["editTags"].tap()
        let tag = app.textFields["tags.new"]
        XCTAssertTrue(tag.waitForExistence(timeout: 5))
        tag.tap()
        tag.typeText("power, 60 A")
        app.buttons["Save"].tap()
        try await eventually { (try await part()["tags"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["power", "60 A"] }

        app.buttons["editPrice"].tap()
        let amount = app.textFields["price.amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        amount.tap()
        amount.typeText("2.5")
        choose("EUR")
        capture("price-editor")
        app.buttons["Save"].tap()
        try await eventually { (try await part()["price"] as? [String: Any])?["amount"] as? String == "2.5" }

        app.buttons["Record purchase"].firstMatch.tap()
        let quantity = app.textFields["purchase.quantity"]
        XCTAssertTrue(quantity.waitForExistence(timeout: 5))
        quantity.tap()
        quantity.typeText("1")
        amount.tap()
        amount.typeText("3")
        choose("EUR")
        capture("purchase-price")
        let currency = app.buttons["price.currency"].firstMatch
        XCTAssertTrue(currency.isHittable)
        XCTAssertLessThanOrEqual(currency.frame.maxY, app.buttons["Save purchase"].frame.minY)
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        app.buttons["Save purchase"].tap()
        try await eventually(within: 20) { (try await part()["lots"] as? [[String: Any]])?.first?["paid"] as? String == "3" }

        // One paid at 3, three more at 2.50.
        tab("Projects").tap()
        app.staticTexts["CNC Prototype"].firstMatch.tap()
        let cost = app.descendants(matching: .any)["cost"].firstMatch
        XCTAssertTrue(cost.waitForExistence(timeout: 5))
        XCTAssertTrue(cost.label.contains("10.50") && cost.label.contains("1 of 2 parts priced"), cost.label)
        cost.tap()
        XCTAssertTrue(app.staticTexts["No Price Yet"].waitForExistence(timeout: 5))
        capture("cost")
        app.buttons["BackButton"].firstMatch.tap()

        tab("Settings").tap()
        let prices = app.switches["showPrices"]
        XCTAssertTrue(prices.waitForExistence(timeout: 5))
        flip(prices)
        XCTAssertEqual(prices.value as? String, "0")
        tab("Projects").tap()
        XCTAssertTrue(cost.waitForNonExistence(timeout: 5))
        tab("Run").tap()
        XCTAssertFalse(app.buttons["editPrice"].exists)
        // The setting outlives the test, so put it back.
        tab("Settings").tap()
        flip(prices)
        XCTAssertEqual(prices.value as? String, "1")
    }

    /// Parts built into a project leave the shelf without being bought again, and can be put back.
    @MainActor
    func testInstallAndPutBack() async throws {
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        try await fixture.command("receive", ["partID": "bearing", "quantity": "4"])
        func robot() async throws -> [String: Any]? {
            try await fixture.lines("bearing").first { $0["project"] as? String == "Robot V2" }
        }
        signIn(key)
        tab("Projects").tap()
        app.staticTexts["Robot V2"].firstMatch.tap()
        app.buttons["More"].firstMatch.tap()
        app.buttons["Mark Parts Installed"].firstMatch.tap()
        let field = app.textFields["install-608-2RS"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "3")
        // More than the shelf holds can't be confirmed.
        field.tap()
        field.typeText("9")
        XCTAssertFalse(app.buttons["Confirm"].isEnabled)
        field.typeText(XCUIKeyboardKey.delete.rawValue + "2")
        capture("install-parts")
        app.buttons["Confirm"].tap()
        try await eventually {
            let line = try await robot()
            return line?["installed"] as? Int == 2 && line?["reserved"] as? Int == 1 && line?["toBuy"] as? Int == 0
        }
        app.staticTexts["608-2RS"].firstMatch.tap()
        app.buttons["Stock and orders"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Put back"].waitForExistence(timeout: 10))
        capture("stock-installed")
        app.buttons["Put back"].tap()
        app.buttons["Confirm"].tap()
        try await eventually { try await robot()?["installed"] as? Int == 0 }
        XCTAssertFalse(app.buttons["Put back"].waitForExistence(timeout: 3))
    }

    /// One code connects a computer. Messages stay off until they are switched on here, and Disconnect ends everything.
    @MainActor
    func testConnectComputer() async throws {
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        signIn(key)
        tab("Settings").tap()
        app.buttons["Computers"].firstMatch.tap()
        app.buttons["Connect a Computer"].firstMatch.tap()
        let code = app.staticTexts["connectCode"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        capture("connect-code")
        let (_, joined) = try await fixture.call("POST", "computers", ["code": code.label, "name": "Bench PC"], token: "")
        let computer = try XCTUnwrap(joined["token"] as? String)
        XCTAssertTrue(app.staticTexts["Bench PC is connected"].waitForExistence(timeout: 15))
        let refused = try await fixture.call("POST", "computers/messages", [:], token: computer).0
        XCTAssertEqual(refused, 403)
        flip(app.switches["messages-Bench PC"].firstMatch)
        try await eventually { try await fixture.call("POST", "computers/messages", [:], token: computer).0 == 201 }
        capture("connected")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["Bench PC"].firstMatch.waitForExistence(timeout: 10))
        capture("computers")
        app.buttons["disconnect-Bench PC"].tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Disconnect' AND identifier != 'disconnect-Bench PC'"))
        XCTAssertTrue(confirm.firstMatch.waitForExistence(timeout: 5))
        confirm.allElementsBoundByIndex.last { $0.isHittable }?.tap()
        try await eventually { try await fixture.call("GET", "session", nil, token: computer).0 == 401 }
        XCTAssertFalse(app.buttons["disconnect-Bench PC"].waitForExistence(timeout: 3))
    }

    /// A computer connected for agents gets messages from the Agent tab, without connecting it again.
    @MainActor
    func testMessagesFromAgentTab() async throws {
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        signIn(key)
        tab("Agent").tap()
        XCTAssertTrue(app.staticTexts["No Computer Connected"].waitForExistence(timeout: 10))
        tab("Run").tap()
        let computer = try await fixture.connect("Bench PC")
        tab("Agent").tap()
        let messages = app.switches["messages-Bench PC"].firstMatch
        XCTAssertTrue(messages.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["No Computer Connected"].exists)
        XCTAssertTrue(app.buttons["Connect a Computer"].exists)
        capture("agent-computer")
        flip(messages)
        XCTAssertTrue(app.staticTexts["Next, on the computer"].waitForExistence(timeout: 10))
        let collected = try await fixture.call("POST", "computers/messages", [:], token: computer).0
        XCTAssertEqual(collected, 201)
        capture("agent-messages-on")
        flip(messages)
        try await eventually { try await fixture.call("POST", "computers/messages", [:], token: computer).0 == 403 }
        XCTAssertFalse(app.staticTexts["Next, on the computer"].waitForExistence(timeout: 3))
        // A different computer still gets its own code, whatever is connected already.
        app.buttons["Connect a Computer"].firstMatch.tap()
        let code = app.staticTexts["connectCode"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Bench PC is connected"].waitForExistence(timeout: 5))
        capture("agent-connect-another")
        let joined = try await fixture.call("POST", "computers", ["code": code.label, "name": "Laptop"], token: "").0
        XCTAssertEqual(joined, 201)
        XCTAssertTrue(app.staticTexts["Laptop is connected"].waitForExistence(timeout: 15))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.switches["messages-Laptop"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(messages.exists)
        capture("agent-two-computers")
    }

    /// A new line reserves free stock by default, and a project with nothing free borrows from another.
    @MainActor
    func testStockFirstAndBorrow() async throws {
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        try await fixture.command("receive", ["partID": "connector", "quantity": "10", "stockOnly": true])
        try await fixture.command("receive", ["partID": "bearing", "quantity": "4"])
        let rig = UUID().uuidString
        try await fixture.command("project", ["name": "Rig"], id: rig)
        try await fixture.command("addLine", ["projectID": rig, "partID": "bearing", "quantity": "2"])
        signIn(key)
        tab("Projects").tap()
        app.staticTexts["Rig"].firstMatch.tap()
        app.buttons["Add part"].firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Part'")).firstMatch.tap()
        app.buttons["XT60 · Connector · 10 free"].firstMatch.tap()
        XCTAssertTrue(app.switches["bom.reserve"].waitForExistence(timeout: 5))
        app.buttons["Save"].tap()
        try await eventually {
            try await fixture.lines("connector").contains { $0["project"] as? String == "Rig" && $0["reserved"] as? Int == 1 }
        }
        tab("Run").tap()
        XCTAssertFalse(app.buttons["borrow.bearing"].exists)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show'")).firstMatch.tap()
        app.buttons["Rig"].firstMatch.tap()
        XCTAssertTrue(app.buttons["borrow.bearing"].waitForExistence(timeout: 5))
        app.buttons["borrow.bearing"].tap()
        app.buttons["Take 2 from Robot V2"].tap()
        // Rig's view counts Rig's line only, so the bearing is covered there now.
        XCTAssertTrue(app.staticTexts["Covered"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["borrow.bearing"].exists)
        try await eventually {
            let lines = try await fixture.lines("bearing")
            return lines.contains { $0["project"] as? String == "Rig" && $0["reserved"] as? Int == 2 }
                && lines.contains { $0["project"] as? String == "Robot V2" && $0["toBuy"] as? Int == 2 }
        }
    }

    /// A plan written through the API: a plate is started and printed, and a step is ticked.
    @MainActor
    func testBuildPrintAndAssemble() async throws {
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        // A new part takes the command's ID, which the server writes in lowercase.
        let mini = UUID().uuidString, tyre = UUID().uuidString.lowercased()
        try await fixture.command("project", ["name": "Mini"], id: mini)
        try await fixture.command("addLine", ["projectID": mini, "quantity": "4",
                                              "part": ["name": "Tyre", "code": "Mini-Tyre", "category": "printed",
                                                       "material": "TPU"]], id: tyre)
        try await fixture.command("setBuildPlan", ["projectID": mini, "baseRevision": 0, "plan": [
            "plates": [["id": "tyres", "name": "Tyres", "material": "TPU 95A", "nozzle": "0.4",
                        "settings": ["walls": "3"], "grams": 40, "minutes": 120,
                        "items": [["partID": tyre, "quantity": 4]]]],
            "steps": [["id": "wheels", "phase": "Drive", "title": "Fit the tyres", "parts": [tyre]]]]])
        signIn(key)
        open("Mini", page: "Print")
        XCTAssertTrue(app.buttons["start-tyres"].waitForExistence(timeout: 10))
        // The row reads as one element for VoiceOver, so its count is part of the label.
        let row = app.descendants(matching: .any)["print-Mini-Tyre"].firstMatch
        XCTAssertTrue(row.label.contains("0/4"), row.label)
        capture("build-print")
        app.buttons["start-tyres"].tap()
        try await eventually { try await fixture.lines(tyre).first?["incoming"] as? Int == 4 }
        XCTAssertTrue(app.buttons["finish-tyres"].waitForExistence(timeout: 5))
        app.buttons["finish-tyres"].tap()
        let printed = expectation(for: NSPredicate(format: "label CONTAINS '4/4'"), evaluatedWith: row)
        await fulfillment(of: [printed], timeout: 5)
        try await eventually {
            let line = try await fixture.lines(tyre).first
            return line?["incoming"] as? Int == 0 && line?["reserved"] as? Int == 4
        }
        app.buttons["Assemble"].tap()
        XCTAssertTrue(app.buttons["tick-wheels"].waitForExistence(timeout: 5))
        app.buttons["tick-wheels"].tap()
        XCTAssertTrue(app.staticTexts["Every step is done"].waitForExistence(timeout: 5))
        capture("build-assemble")
        try await eventually {
            let builds = try await fixture.get("workspace")["builds"] as? [[String: Any]]
            let progress = builds?.first?["progress"] as? [String: [String: Any]]
            return progress?["wheels"]?["done"] as? Bool == true
        }
        // Printed parts are made, not bought, so Run doesn't list them.
        tab("Run").tap()
        XCTAssertFalse(app.staticTexts["Tyre"].exists)
    }

    /// A printed part is work as soon as it's on the BOM. No plan is needed, and nothing says covered before it's printed.
    @MainActor
    func testPrintedPartsWithoutAPlan() async throws {
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        let sled = UUID().uuidString, runner = UUID().uuidString.lowercased()
        try await fixture.command("project", ["name": "Sled"], id: sled)
        try await fixture.command("addLine", ["projectID": sled, "quantity": "2",
                                              "part": ["name": "Runner", "code": "Sled-Runner", "category": "printed",
                                                       "material": "PETG"]], id: runner)
        signIn(key)
        tab("Projects").tap()
        XCTAssertTrue(element("0 of 2 printed").waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Everything covered"].exists)
        capture("printed-project")
        // Run has nothing to buy for it, and opens the project's Print page instead.
        tab("Run").tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show'")).firstMatch.tap()
        app.buttons["Sled"].firstMatch.tap()
        // The same two pieces the project counts, not one kind of part.
        XCTAssertTrue(element("2 pieces not printed yet").waitForExistence(timeout: 5))
        capture("run-print-only")
        app.buttons["See What to Print"].tap()
        XCTAssertTrue(app.navigationBars["Sled"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Not on a Plate Yet"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No nozzle or print settings yet"].exists)
        capture("build-loose")
        app.buttons["start-\(runner)"].tap()
        try await eventually { try await fixture.lines(runner).first?["incoming"] as? Int == 2 }
        // On the printer isn't printed.
        XCTAssertTrue(app.staticTexts["0 of 2 printed"].waitForExistence(timeout: 5))
        app.buttons["finish-\(runner)"].tap()
        XCTAssertTrue(app.staticTexts["2 of 2 printed"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Not on a Plate Yet"].waitForNonExistence(timeout: 5))
        try await eventually { try await fixture.lines(runner).first?["reserved"] as? Int == 2 }
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Everything covered"].waitForExistence(timeout: 5))
    }

    // Every screen, looked at and audited. These run on each iPhone size we design for.

    @MainActor
    func testScreensInLight() async throws { try await tour("light") }

    /// The simulator has to be dark already: changing it from here had no effect on iOS 27.
    @MainActor
    func testScreensInDark() async throws {
        guard ProcessInfo.processInfo.environment["PARTRUN_DARK"] != nil else {
            throw XCTSkip("Turn on dark mode with simctl and set TEST_RUNNER_PARTRUN_DARK.")
        }
        _ = app.buttons["I have a recovery key"].waitForExistence(timeout: 5)
        let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixel = try XCTUnwrap(context.data).load(as: UInt8.self)
        XCTAssertLessThan(pixel, 100, "The app isn't in dark mode")
        try await tour("dark")
    }

    @MainActor
    func testScreensWithLargeText() async throws {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        try await tour("large")
    }

    @MainActor
    private func tour(_ mode: String) async throws {
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        let mini = UUID().uuidString, tyre = UUID().uuidString.lowercased(), lid = UUID().uuidString.lowercased()
        try await fixture.command("project", ["name": "Mini"], id: mini)
        for (id, code, name) in [(tyre, "Mini-Tyre", "Tyre"), (lid, "Mini-Lid", "Lid")] {
            try await fixture.command("addLine", ["projectID": mini, "quantity": "4", "part": [
                "name": name, "code": code, "category": "printed", "material": "TPU 95A"]], id: id)
        }
        try await fixture.command("setBuildPlan", ["projectID": mini, "baseRevision": 0, "plan": [
            "notes": "0.6 mm nozzle, textured plate.",
            "plates": [["id": "tyres", "name": "Tyres", "material": "TPU 95A", "nozzle": "0.6",
                        "settings": ["walls": "2", "infill": "0%"], "grams": 24, "minutes": 110,
                        "items": [["partID": tyre, "quantity": 4]]]],
            "steps": [["id": "wheels", "phase": "Wheels", "title": "Stretch the tyres onto the rims",
                       "detail": "Over the lip onto the seat. Pull-test each hub.", "parts": [tyre, "bolt"]]]]])
        try await fixture.command("receive", ["partID": "connector", "quantity": "3", "stockOnly": true])
        try await fixture.command("receive", ["partID": "bearing", "quantity": "2", "paid": "171", "currency": "TRY"])
        try await fixture.command("setPrice", ["partID": "bearing", "price": ["amount": "92.5", "currency": "TRY",
                                                                              "url": "https://shop.example.org/608"]])
        try await fixture.command("tagPart", ["partID": "bearing", "add": ["spindle", "8 mm shaft"]])
        let shop = UUID().uuidString
        try await fixture.command("saveShop", ["shopID": shop, "name": "Karaköy Rulman", "address": "Kemankeş Cd. 12",
                                               "latitude": 41.0236, "longitude": 28.9772])
        try await fixture.command("planRun", ["stops": [["shopID": shop, "partIDs": ["bearing", "bolt"]]]])
        _ = try await fixture.connect("Bench PC")
        if !app.buttons["I have a recovery key"].waitForExistence(timeout: 5) { signOut() }
        var issues: [String] = []
        func look(_ name: String) throws {
            capture("\(mode)-\(name)")
            try app.performAccessibilityAudit(for: [.contrast, .textClipped, .hitRegion, .sufficientElementDescription]) { issue in
                let element = issue.element.map { "\($0.elementType.rawValue) “\($0.label)” \($0.frame)" } ?? "no element"
                issues.append("\(name): \(issue.compactDescription) · \(element)")
                return true
            }
        }
        func open(_ element: XCUIElement) {
            _ = element.waitForExistence(timeout: 10)
            // A row under the tab bar counts as hittable, but the bar takes the tap.
            let bottom = app.frame.maxY - 110
            for _ in 0..<6 where !(element.exists && element.isHittable && element.frame.midY < bottom) { app.swipeUp() }
            element.tap()
        }
        func back() {
            let button = app.buttons["BackButton"].firstMatch
            (button.exists ? button : app.navigationBars.buttons.firstMatch).tap()
        }
        try look("welcome")
        recover(key: key)
        XCTAssertTrue(app.staticTexts["Next stop · 1"].waitForExistence(timeout: 20))
        try look("run")
        app.buttons["Expedition"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Karaköy Rulman"].firstMatch.waitForExistence(timeout: 5))
        try look("expedition")
        back()
        open(app.staticTexts["608-2RS"].firstMatch)
        XCTAssertTrue(app.buttons["Record purchase"].firstMatch.waitForExistence(timeout: 5))
        try look("part")
        app.buttons["Record purchase"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Save purchase"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["purchase.quantity"].isHittable)
        XCTAssertTrue(app.buttons["Save purchase"].isHittable)
        try look("purchase")
        app.buttons["Cancel"].firstMatch.tap()
        open(app.buttons["editPrice"].firstMatch)
        XCTAssertTrue(app.textFields["price.amount"].waitForExistence(timeout: 5))
        try look("price")
        app.buttons["Cancel"].firstMatch.tap()
        open(app.buttons["editTags"].firstMatch)
        XCTAssertTrue(app.textFields["tags.new"].waitForExistence(timeout: 5))
        try look("tags")
        app.buttons["Cancel"].firstMatch.tap()

        tab("Projects").tap()
        XCTAssertTrue(app.staticTexts["Mini"].firstMatch.waitForExistence(timeout: 5))
        try look("projects")
        open(app.staticTexts["Robot V2"].firstMatch)
        XCTAssertTrue(app.navigationBars["Robot V2"].waitForExistence(timeout: 5))
        try look("project")
        open(app.descendants(matching: .any)["cost"].firstMatch)
        XCTAssertTrue(app.navigationBars["Cost"].waitForExistence(timeout: 5))
        try look("cost")
        back()
        if !app.staticTexts["Mini"].firstMatch.exists { back() }
        open(app.staticTexts["Mini"].firstMatch)
        XCTAssertTrue(app.buttons["Assemble"].firstMatch.waitForExistence(timeout: 5))
        try look("project-pages")
        app.buttons["Print"].firstMatch.tap()
        try look("build")
        if mode == "large" {
            let summary = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label BEGINSWITH 'Tyres, TPU 95A'")).firstMatch
            XCTAssertTrue(summary.waitForExistence(timeout: 5))
            XCTAssertGreaterThan(summary.frame.height, 90, "Plate details must wrap at large sizes")
        }
        app.swipeUp()
        try look("build-loose")
        app.swipeDown()
        app.swipeDown()
        app.buttons["Assemble"].firstMatch.tap()
        try look("assemble")
        open(app.staticTexts["Stretch the tyres onto the rims"].firstMatch)
        XCTAssertTrue(app.navigationBars["Step"].waitForExistence(timeout: 5))
        try look("step")

        tab("Inventory").tap()
        XCTAssertTrue(app.buttons["addStock"].waitForExistence(timeout: 5))
        try look("inventory")
        app.buttons["addStock"].tap()
        XCTAssertTrue(app.textFields["addStock.quantity"].waitForExistence(timeout: 5))
        try look("add-stock")
        app.buttons["Cancel"].firstMatch.tap()

        tab("Agent").tap()
        XCTAssertTrue(app.switches["messages-Bench PC"].firstMatch.waitForExistence(timeout: 10))
        try look("agent")
        tab("Settings").tap()
        XCTAssertTrue(app.switches["Pause network sync"].waitForExistence(timeout: 5))
        try look("settings")
        _ = try startReplacing(key)
        try look("key-confirm")
        back()
        XCTAssertTrue(app.buttons["I saved it"].waitForExistence(timeout: 5))
        try look("key-save")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Stop"].firstMatch.waitForExistence(timeout: 5))
        tapFront("Stop")
        XCTAssertTrue(app.buttons["I saved it"].waitForNonExistence(timeout: 5))
        for _ in 0..<4 { app.swipeDown() }
        open(app.buttons["Computers"].firstMatch)
        XCTAssertTrue(app.staticTexts["Bench PC"].firstMatch.waitForExistence(timeout: 10))
        try look("computers")
        back()
        open(app.buttons["Storage"].firstMatch)
        XCTAssertTrue(app.staticTexts["storage.phoneSize"].waitForExistence(timeout: 10))
        try look("storage")

        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        try await Task.sleep(for: .seconds(2))
        capture("\(mode)-settings-landscape")
        tab("Projects").tap()
        try await Task.sleep(for: .seconds(1))
        capture("\(mode)-projects-landscape")
        // Wide enough for two columns: another project opens beside the list, and the list stays.
        if app.staticTexts["CNC Prototype"].exists, app.buttons["Assemble"].exists {
            app.staticTexts["Robot V2"].firstMatch.tap()
            XCTAssertTrue(app.staticTexts["M5 × 25"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["CNC Prototype"].exists)
            capture("\(mode)-projects-two-columns")
        }
        XCUIDevice.shared.orientation = .portrait
        try await Task.sleep(for: .seconds(2))
        capture("\(mode)-projects-portrait-again")

        let report = XCTAttachment(string: issues.joined(separator: "\n"))
        report.name = "audit-\(mode)"
        report.lifetime = .keepAlways
        add(report)
    }

    /// Pictures of the seeded project from showcase.py. Only on ci/codemagic.
    @MainActor
    func testShowcase() async throws { try await showcase(short: false) }

    /// The main screens again, for dark mode.
    @MainActor
    func testShowcaseShort() async throws { try await showcase(short: true) }

    /// A shot that can't be taken is reported, and the rest still are.
    @MainActor
    private func showcase(short: Bool) async throws {
        let scene = ProcessInfo.processInfo.environment
        guard let key = scene["SHOWCASE_RECOVERY"], let project = scene["SHOWCASE_PROJECT"], let part = scene["SHOWCASE_PART"],
              let words = scene["SHOWCASE_SEARCH"], let piece = scene["SHOWCASE_PIECE"], let step = scene["SHOWCASE_STEP"],
              let thread = scene["SHOWCASE_THREAD"] else {
            throw XCTSkip("Started by showcase.py.")
        }
        var count = 0
        func shoot(_ name: String, after seconds: Double = 1.2) async throws {
            try await Task.sleep(for: .seconds(seconds))
            count += 1
            capture(String(format: "%02d-", count) + name)
        }
        /// Scrolls to it if needed. False, and a note in the results, when it isn't there.
        func press(_ element: XCUIElement, _ name: String) -> Bool {
            _ = element.waitForExistence(timeout: 8)
            let bottom = app.frame.maxY - 110
            for _ in 0..<6 where !(element.exists && element.isHittable && element.frame.midY < bottom) { app.swipeUp() }
            guard element.exists, element.isHittable else {
                XCTFail("Not found: \(name)")
                return false
            }
            element.tap()
            return true
        }
        func back() {
            let button = app.buttons["BackButton"].firstMatch
            (button.exists ? button : app.navigationBars.buttons.firstMatch).tap()
        }
        func page(_ name: String) {
            tab("Projects").tap()
            if !app.navigationBars[project].waitForExistence(timeout: 2) { _ = press(app.staticTexts[project].firstMatch, project) }
            // The page switcher scrolls away with the list.
            let button = app.buttons[name].firstMatch
            _ = button.waitForExistence(timeout: 5)
            for _ in 0..<5 where !(button.exists && button.isHittable) { app.swipeDown() }
            _ = press(button, name)
        }

        if !app.buttons["I have a recovery key"].waitForExistence(timeout: 8) { signOut() }
        _ = app.buttons["I have a recovery key"].waitForExistence(timeout: 8)
        if !short { try await shoot("welcome") }
        recover(key: key)
        XCTAssertTrue(app.staticTexts["Next stop · 1"].waitForExistence(timeout: 30))
        // From here a missing screen costs its own picture, not the ones after it.
        continueAfterFailure = true

        if app.buttons["Got it"].exists { app.buttons["Got it"].tap() }
        try await shoot("run", after: 3)
        if !short {
            if press(app.buttons["Expedition"].firstMatch, "Expedition") {
                try await shoot("expedition")
                back()
            }
            if press(app.staticTexts[part].firstMatch, "Part") {
                try await shoot("part")
                if press(app.buttons["Show at counter"].firstMatch, "Show at counter") {
                    try await shoot("show-at-counter")
                    app.buttons["Close"].firstMatch.tap()
                }
                if press(app.buttons["Record purchase"].firstMatch, "Record purchase") {
                    try await shoot("record-purchase")
                    app.buttons["Cancel"].firstMatch.tap()
                }
                back()
            }
            tab("Projects").tap()
            try await shoot("projects")
            page("Parts")
            try await shoot("project-parts")
            if press(app.descendants(matching: .any)["cost"].firstMatch, "Cost") {
                try await shoot("project-cost")
                back()
            }
        }
        page("Print")
        try await shoot("project-print")
        if !short {
            app.swipeUp()
            try await shoot("project-plates")
        }

        page("Assemble")
        try await shoot("project-assemble")
        if press(app.staticTexts[step].firstMatch, "Step") {
            try await shoot("assembly-step")
            back()
        }

        if !short {
            tab("Inventory").tap()
            try await shoot("inventory")
        }
        tab("Agent").tap()
        if !short { try await shoot("agent", after: 3) }
        if press(app.staticTexts[thread].firstMatch, "Conversation") {
            try await shoot("agent-conversation", after: 4)
            if !short {
                app.swipeDown()
                try await shoot("agent-conversation-start")
                back()
                if press(element("Proposed changes ·"), "Proposed changes") { try await shoot("agent-proposed-change") }
            }
        }
        if !short {
            tab("Settings").tap()
            try await shoot("settings")
            openStorage()
            try await shoot("storage", after: 2)
            // The next pass signs out from Settings itself.
            back()
        }

        // The 3D views come last, so that trouble with them costs nothing else.
        page("Model")
        let canvas = app.descendants(matching: .any)["modelCanvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 40))
        try await Task.sleep(for: .seconds(4))
        // Some hosted Macs have no working graphics for the simulator, and the app goes down with them.
        guard app.state == .runningForeground else { return }
        try await shoot("model-assembled", after: 4)
        app.buttons["Exploded"].tap()
        try await shoot("model-exploded", after: 2.5)
        if !short {
            app.buttons["Inside"].tap()
            try await shoot("model-inside", after: 2.5)
            app.buttons["Assembled"].tap()
            if press(app.buttons["modelParts"].firstMatch, "Parts in the model") {
                let search = app.searchFields.firstMatch
                if search.waitForExistence(timeout: 5) {
                    search.tap()
                    search.typeText(words)
                    try await shoot("model-part-list")
                    let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", piece)).firstMatch
                    if press(row, "Piece") { try await shoot("model-one-part", after: 2.5) }
                }
            }
        }

        page("Assemble")
        if press(app.staticTexts[step].firstMatch, "Step"), press(app.buttons["stepModel"].firstMatch, "Step in 3D") {
            XCTAssertTrue(canvas.waitForExistence(timeout: 20))
            try await shoot("assembly-step-in-3d", after: 3)
        }
    }

    /// A model saves itself on the iPhone, so the server's copy can go, and opens without it.
    @MainActor
    func testStorage() async throws {
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        let cart = UUID().uuidString
        try await fixture.command("project", ["name": "Cart"], id: cart)
        let deck = UUID().uuidString.lowercased()
        try await fixture.command("addLine", ["projectID": cart, "quantity": "1", "part": [
            "name": "Deck", "code": "Cart-Deck", "category": "printed"]], id: deck)
        try await fixture.command("setBuildPlan", ["projectID": cart, "baseRevision": 0, "plan": [
            "plates": [["id": "body", "name": "Body", "material": "PETG", "items": [["partID": deck, "quantity": 1]]]],
            "steps": []]])
        try await fixture.upload("cart", to: cart)
        signIn(key)
        func row(_ start: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", start)).firstMatch
        }
        openStorage()
        // Nobody opened the model. It's here because it downloads by itself.
        XCTAssertTrue(row("· iPhone").waitForExistence(timeout: 20))
        capture("storage")
        app.buttons["Options for Cart"].firstMatch.tap()
        app.buttons["Delete from server"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Models saved on this iPhone stay here."].waitForExistence(timeout: 5))
        capture("storage-delete")
        tapFront("Delete from server")
        XCTAssertTrue(row("Only on this iPhone").waitForExistence(timeout: 10))
        open("Cart", page: "Model")
        XCTAssertTrue(app.descendants(matching: .any)["modelCanvas"].firstMatch.waitForExistence(timeout: 30))
        openStorage()
        app.buttons["Options for Cart"].firstMatch.tap()
        app.buttons["Delete from this iPhone"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["This is the only copy. An agent would have to send it again."].waitForExistence(timeout: 5))
        tapFront("Delete from this iPhone")
        XCTAssertTrue(app.buttons["Options for Cart"].waitForNonExistence(timeout: 10))
        capture("storage-empty")
    }

    /// Saving one account's model leaves the only copy of another's alone.
    @MainActor
    func testModelsOfTwoAccounts() async throws {
        func account(_ project: String, padding: Int) async throws -> (Fixture, String) {
            let fixture = try Fixture(app: app)
            let key = try await fixture.account()
            let id = UUID().uuidString
            try await fixture.command("project", ["name": project], id: id)
            let deck = UUID().uuidString.lowercased()
            try await fixture.command("addLine", ["projectID": id, "quantity": "1", "part": [
                "name": "Deck", "code": "Cart-Deck", "category": "printed"]], id: deck)
            try await fixture.command("setBuildPlan", ["projectID": id, "baseRevision": 0, "plan": [
                "plates": [["id": "body", "name": "Body", "material": "PETG", "items": [["partID": deck, "quantity": 1]]]],
                "steps": []]])
            try await fixture.upload("cart", to: id, padding: padding)
            return (fixture, key)
        }
        func waitUntilKept(_ fixture: Fixture) async throws {
            try await eventually(within: 30) {
                let models = try await fixture.get("storage")["models"] as? [[String: Any]]
                return models?.first?["kept"] as? Bool == true
            }
        }
        let (first, firstKey) = try await account("Cart", padding: 0)
        let (second, secondKey) = try await account("Trolley", padding: 4)
        signIn(firstKey)
        try await waitUntilKept(first)
        signOut()
        signIn(secondKey)
        try await waitUntilKept(second)
        signOut()
        // Nothing can bring the first account's model back now.
        try await first.dropModels()
        signIn(firstKey)
        openStorage()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Only on this iPhone"))
            .firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Options for Cart"].exists)
        capture("storage-two-accounts")
    }

    /// The cart fixture has blue waiting pieces or a blue selection. Check the
    /// center of the render, excluding navigation, overlays and the focus card.
    @MainActor
    private func modelColorSamples(_ name: String) throws -> Int {
        let screenshot = XCUIScreen.main.screenshot()
        capture(name, screenshot: screenshot)
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let region = CGRect(x: width * 0.10, y: height * 0.26, width: width * 0.80, height: height * 0.34)
        let crop = try XCTUnwrap(image.cropping(to: region))
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let context = try XCTUnwrap(CGContext(data: nil, width: 96, height: 82, bitsPerComponent: 8,
                                              bytesPerRow: 384, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 96, height: 82))
        defer { withExtendedLifetime(context) {} }
        let rgba = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return stride(from: 0, to: 96 * 82 * 4, by: 4).count { i in
            let blue = Int(rgba[i + 2])
            return blue > 100 && blue - Int(rgba[i]) > 48 && blue - Int(rgba[i + 1]) > 24
        }
    }

    /// The made-up cart in cart.prm: opened from its project, by name, by touch and from a step.
    @MainActor
    func testBuildModel() async throws {
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        let cart = UUID().uuidString
        try await fixture.command("project", ["name": "Cart"], id: cart)
        var ids: [String: String] = [:]
        for (code, name, count) in [("Cart-Deck", "Deck", 1), ("Cart-Cover", "Cover", 1), ("Cart-Wheel", "Wheel", 4),
                                    ("Cart-Bracket", "Bracket", 2)] {
            let id = UUID().uuidString.lowercased()
            ids[name] = id
            try await fixture.command("addLine", ["projectID": cart, "quantity": String(count),
                                                  "part": ["name": name, "code": code, "category": "printed"]], id: id)
        }
        let deck = try XCTUnwrap(ids["Deck"]), wheel = try XCTUnwrap(ids["Wheel"]), cover = try XCTUnwrap(ids["Cover"])
        try await fixture.command("setBuildPlan", ["projectID": cart, "baseRevision": 0, "plan": [
            "plates": [["id": "wheels", "name": "Wheels", "material": "TPU 95A", "items": [["partID": wheel, "quantity": 4]]],
                       ["id": "body", "name": "Body", "material": "PETG",
                        "items": [["partID": deck, "quantity": 1], ["partID": cover, "quantity": 1]]]],
            "steps": [["id": "roll", "phase": "Drive", "title": "Fit the wheels", "detail": "Push each one on until it clicks.",
                       "parts": [wheel], "view": "exploded"],
                      ["id": "close", "phase": "Body", "title": "Close the cover", "parts": [cover]]]]])
        let line = try await fixture.lines(deck).first?["lineID"] as? String
        try await fixture.command("receive", ["partID": deck, "lineID": try XCTUnwrap(line), "quantity": "1"])
        try await fixture.upload("cart", to: cart)
        signIn(key)
        open("Cart", page: "Model")
        let canvas = app.descendants(matching: .any)["modelCanvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        // Of eight printed pieces only the deck is printed.
        XCTAssertTrue(element("Translucent: 7 not printed yet").waitForExistence(timeout: 5))
        try await Task.sleep(for: .seconds(3))
        capture("model-assembled")
        app.buttons["Exploded"].tap()
        try await Task.sleep(for: .seconds(2))
        capture("model-exploded")
        app.buttons["Inside"].tap()
        try await Task.sleep(for: .seconds(1))
        capture("model-inside")
        app.buttons["Assembled"].tap()

        app.buttons["modelParts"].tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("wheel")
        let row = app.buttons["Wheel, Cart-Wheel, ×4"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        capture("model-parts")
        row.tap()
        XCTAssertTrue(app.staticTexts["0 of 4 printed"].waitForExistence(timeout: 5))
        try await Task.sleep(for: .seconds(2))
        let partSamples = try modelColorSamples("model-part")
        app.buttons["modelOpenPart"].tap()
        XCTAssertTrue(app.navigationBars["Cart-Wheel"].waitForExistence(timeout: 5))
        let back = app.buttons["BackButton"].firstMatch
        (back.exists ? back : app.navigationBars.buttons.firstMatch).tap()
        XCTAssertTrue(app.buttons["modelClear"].waitForExistence(timeout: 5))
        let returnedSamples = try modelColorSamples("model-returned")
        app.buttons["modelClear"].tap()
        XCTAssertTrue(app.buttons["modelClear"].waitForNonExistence(timeout: 5))
        let clearedSamples = try modelColorSamples("model-cleared")

        // Turned, zoomed and put back, the middle of the view is still the cart.
        canvas.swipeLeft()
        canvas.pinch(withScale: 1.6, velocity: 1)
        try await Task.sleep(for: .seconds(1))
        let turnedSamples = try modelColorSamples("model-turned")
        app.buttons["modelReset"].tap()
        try await Task.sleep(for: .seconds(1))
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        XCTAssertTrue(app.buttons["modelClear"].waitForExistence(timeout: 5))
        let touchedSamples = try modelColorSamples("model-touched")

        app.buttons["Assemble"].firstMatch.tap()
        app.staticTexts["Fit the wheels"].firstMatch.tap()
        app.buttons["stepModel"].tap()
        XCTAssertTrue(app.staticTexts["Step 1 of 2"].waitForExistence(timeout: 10))
        try await Task.sleep(for: .seconds(2))
        let stepSamples = try modelColorSamples("model-step")
        app.buttons["modelStepDone"].tap()
        try await eventually {
            let builds = try await fixture.get("workspace")["builds"] as? [[String: Any]]
            let progress = builds?.first?["progress"] as? [String: [String: Any]]
            return progress?["roll"]?["done"] as? Bool == true
        }
        app.buttons["modelNext"].tap()
        XCTAssertTrue(app.staticTexts["Step 2 of 2"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["modelNext"].isEnabled)
        // Collect every screenshot even when the first selection loses its material.
        for (state, count) in [("part", partSamples), ("returned", returnedSamples),
                               ("cleared", clearedSamples), ("turned", turnedSamples),
                               ("touched", touchedSamples), ("step", stepSamples)] {
            XCTAssertGreaterThan(count, 40, "Cart lost its color in the \(state) view")
        }
    }

    /// A project deleted on another device says so, instead of leaving a blank screen.
    @MainActor
    func testProjectDeletedElsewhere() async throws {
        let fixture = try Fixture(app: app)
        let key = try await fixture.account()
        let doomed = UUID().uuidString
        try await fixture.command("project", ["name": "Doomed"], id: doomed)
        signIn(key)
        tab("Projects").tap()
        app.staticTexts["Doomed"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Doomed"].waitForExistence(timeout: 5))
        try await fixture.command("deleteProject", ["projectID": doomed])
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.staticTexts["This project was deleted"].waitForExistence(timeout: 15))
        capture("project-deleted")
    }

    /// iPhone Duo puts the tabs in a bar down the side, which isn't a tab bar to XCTest.
    private func tab(_ name: String) -> XCUIElement {
        // Scrolling down leaves only the current tab's button, which brings the others back.
        let collapsed = app.buttons.matching(NSPredicate(format: "value == %@", "Collapsed")).firstMatch
        if collapsed.exists {
            collapsed.tap()
            _ = collapsed.waitForNonExistence(timeout: 5)
        }
        let bar = app.tabBars.buttons[name]
        let side = app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
        // iOS 27.3 leaves the collapsed button out of the accessibility tree. Scrolling up brings the tabs back too.
        for _ in 0..<2 where !bar.exists && !side.exists { app.swipeDown() }
        return bar.exists ? bar : side
    }

    /// One page of a project, from its list or wherever Projects was left.
    private func open(_ project: String, page: String) {
        tab("Projects").tap()
        if !app.navigationBars[project].waitForExistence(timeout: 1) { app.staticTexts[project].firstMatch.tap() }
        let button = app.buttons[page].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
    }

    /// An Inventory row reads as one element for VoiceOver.
    private func row(_ code: String) -> XCUIElement { app.descendants(matching: .any)["inventory-" + code].firstMatch }

    /// Text by what it says, whether or not its icon makes it something else to XCTest.
    private func element(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
    }

    private func choose(_ currency: String) {
        app.buttons["price.currency"].firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", currency)).allElementsBoundByIndex
            .last { $0.isHittable }?.tap()
    }

    private func openStorage() {
        tab("Settings").tap()
        // Settings stays where it was left.
        if app.navigationBars["Storage"].waitForExistence(timeout: 2) { return }
        let row = app.buttons["Storage"].firstMatch
        _ = row.waitForExistence(timeout: 10)
        for _ in 0..<4 where !(row.exists && row.isHittable) { app.swipeUp() }
        row.tap()
        XCTAssertTrue(app.navigationBars["Storage"].waitForExistence(timeout: 5))
    }

    private func signIn(_ key: String) {
        if !app.buttons["I have a recovery key"].waitForExistence(timeout: 5) { signOut() }
        recover(key: key)
        XCTAssertTrue(app.buttons["record.bearing"].waitForExistence(timeout: 20))
    }

    /// Server state settles after the app syncs.
    private func eventually(within seconds: Int = 10, _ check: () async throws -> Bool) async throws {
        for _ in 0..<(seconds * 2) {
            if try await check() { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTFail("The server never reached the expected state")
    }

    private func setPause(on: Bool) {
        tab("Settings").tap()
        let pause = app.switches["Pause network sync"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        if (pause.value as? String == "1") != on {
            flip(pause)
        }
        XCTAssertEqual(pause.value as? String, on ? "1" : "0")
        capture("settings")
    }

    /// A swipe is too short to refresh a list.
    private func pullToRefresh() {
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        top.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
    }

    /// In an iOS 26 form the switch is exposed as the entire row.
    private func flip(_ control: XCUIElement) {
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }

    private func signOut() {
        tab("Settings").tap()
        let button = app.buttons["Sign out"].firstMatch
        // Large text sizes push it below the fold.
        for _ in 0..<4 where !(button.exists && button.isHittable) { app.swipeUp() }
        let ready = expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: button)
        wait(for: [ready], timeout: 25)
        button.tap()
        let confirm = app.buttons.matching(identifier: "Sign out")
        XCTAssertTrue(confirm.element(boundBy: 1).waitForExistence(timeout: 5))
        confirm.allElementsBoundByIndex.last { $0.isHittable }?.tap()
    }

    private func recover(key: String) {
        app.buttons["I have a recovery key"].tap()
        let field = app.secureTextFields["Recovery key"]
        fill("Recovery key", key)
        let access = app.buttons["Access account"]
        XCTAssertTrue(access.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        access.tap()
        // The list behind the sheet can appear in XCTest before the sheet is dismissed.
        XCTAssertTrue(field.waitForNonExistence(timeout: 25))
    }

    private func capture(_ name: String, screenshot: XCUIScreenshot? = nil) {
        // The app's own screenshot is cropped in landscape.
        let shot = XCTAttachment(screenshot: screenshot ?? XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}

/// A fresh account on the disposable server, seeded through the same API the app uses.
private final class Fixture {
    let base: URL
    private var token: String?

    init(app: XCUIApplication) throws {
        base = try XCTUnwrap(URL(string: try XCTUnwrap(app.launchEnvironment["PARTRUN_SERVER"])))
    }

    /// Returns the recovery key, for the app to sign in with.
    func account() async throws -> String {
        let login = try await send("accounts", [:])
        token = try XCTUnwrap(login["token"] as? String)
        return try XCTUnwrap(login["recoveryKey"] as? String)
    }

    func signIn(_ key: String) async throws {
        let (status, login) = try await call("POST", "sessions", ["key": key], token: "")
        XCTAssertEqual(status, 200)
        token = try XCTUnwrap(login["token"] as? String)
    }

    /// What another signed-in phone does. Returns the new key.
    func replaceKey(_ key: String) async throws -> String {
        let started = try await send("recovery", ["key": key])
        let new = try XCTUnwrap(started["recoveryKey"] as? String)
        let done = try await send("recovery/confirm", ["key": new])
        token = try XCTUnwrap(done["token"] as? String)
        return new
    }

    func command(_ type: String, _ fields: [String: Any], id: String = UUID().uuidString) async throws {
        _ = try await send("commands", fields.merging(["type": type, "id": id]) { $1 })
    }

    func get(_ path: String) async throws -> [String: Any] { try await send(path, nil) }

    /// Connects a computer the way `partrun login CODE` does. Returns its token.
    func connect(_ name: String) async throws -> String {
        let made = try await send("computers/code", [:])
        let code = try XCTUnwrap(made["code"] as? String)
        let joined = try await call("POST", "computers", ["code": code, "name": name], token: "").1
        return try XCTUnwrap(joined["token"] as? String)
    }

    /// Any call, as anyone, with the status it got.
    func call(_ method: String, _ path: String, _ body: [String: Any]?, token: String) async throws -> (Int, [String: Any]) {
        var request = URLRequest(url: base.appending(path: "v1/" + path))
        request.httpMethod = method
        if !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0,
                (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
    }

    func lines(_ part: String) async throws -> [[String: Any]] {
        let parts = try await get("workspace")["parts"] as? [[String: Any]] ?? []
        return parts.first { $0["id"] as? String == part }?["requirements"] as? [[String: Any]] ?? []
    }

    /// Drops the server's copy of every model.
    func dropModels() async throws {
        let (status, _) = try await call("DELETE", "storage/models", nil, token: token ?? "")
        XCTAssertEqual(status, 204)
    }

    /// Uploads a model from the test bundle. `padding` bytes at the end change its hash and nothing else.
    func upload(_ name: String, to project: String, padding: Int = 0) async throws {
        let file = try XCTUnwrap(Bundle(for: Fixture.self).url(forResource: name, withExtension: "prm"))
        var request = URLRequest(url: base.appending(path: "v1/projects/\(project.lowercased())/model"))
        request.httpMethod = "PUT"
        request.setValue("Bearer " + (token ?? ""), forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await URLSession.shared.upload(for: request, from: Data(contentsOf: file) + Data(count: padding))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    private func send(_ path: String, _ body: [String: Any]?) async throws -> [String: Any] {
        var request = URLRequest(url: base.appending(path: "v1/" + path))
        request.setValue(UUID().uuidString, forHTTPHeaderField: "X-PartRun-Device")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        XCTAssertTrue((200..<300).contains(status), "\(path) returned \(status)")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
