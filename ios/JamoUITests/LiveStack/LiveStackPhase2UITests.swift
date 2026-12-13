import XCTest

// ADR-0030: Phase 2 flows against the running stack (manual accounts, transactions, goals).
// Same setup and helpers as LiveStackUITests; kept apart so each file stays readable.
extension LiveStackUITests {
    /// Phase 2: a manual account is added, shows in the Accounts tab and in the Home total,
    /// can be changed, and is removed. The currency is the account's display currency.
    @MainActor
    func testManualAccountShowsOnHomeAndCanBeRemoved() async throws {
        let app = SignedOut.launch()
        _ = try await signUp(app)

        app.tabBars.buttons["Accounts"].tap()
        let add = app.buttons["accounts-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let name = app.textFields["account-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        type("M-Pesa", into: name)
        let save = app.buttons["account-save"]
        XCTAssertFalse(save.isEnabled, "No balance yet")
        type("1250.50", into: app.textFields["account-balance"])
        XCTAssertTrue(save.isEnabled)
        keep(app, "Add account")
        save.tap()

        let row = app.buttons.containing(.staticText, identifier: "M-Pesa").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The account is listed")
        keep(app, "Accounts")

        app.tabBars.buttons["Home"].tap()
        let total = app.staticTexts.matching(identifier: "net-worth-total").firstMatch
        XCTAssertTrue(total.waitForExistence(timeout: 10))
        XCTAssertTrue(total.label.contains("1,250.50"), "Home total is the balance (\(total.label))")
        keep(app, "Home with an account")

        app.tabBars.buttons["Accounts"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let balance = app.textFields["account-balance"]
        XCTAssertTrue(balance.waitForExistence(timeout: 5))
        // Put the cursor after the last character, then delete the old balance.
        balance.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        let old = (balance.value as? String) ?? ""
        balance.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + "99")
        app.buttons["account-save"].tap()

        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(total.waitForExistence(timeout: 10))
        XCTAssertTrue(total.label.contains("99.00"), "Home total follows the new balance (\(total.label))")

        app.tabBars.buttons["Accounts"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let remove = app.buttons["account-remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        keep(app, "Edit account")
        remove.tap()
        app.sheets.buttons["Remove account"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["No accounts yet"].waitForExistence(timeout: 10), "The account is gone")
    }

    /// Phase 2: a transaction moves the account's balance, shows in Activity and in Home's
    /// "Spent", and removing it puts the balance back.
    @MainActor
    func testTransactionMovesTheBalanceAndShowsOnHome() async throws {
        let app = SignedOut.launch()
        _ = try await signUp(app)

        app.tabBars.buttons["Accounts"].tap()
        let addAccount = app.buttons["accounts-add"]
        XCTAssertTrue(addAccount.waitForExistence(timeout: 10))
        addAccount.tap()
        let name = app.textFields["account-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        type("M-Pesa", into: name)
        type("1000", into: app.textFields["account-balance"])
        app.buttons["account-save"].tap()
        XCTAssertTrue(app.staticTexts["M-Pesa"].waitForExistence(timeout: 10))

        app.tabBars.buttons["Activity"].tap()
        let add = app.buttons["activity-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        XCTAssertTrue(add.isEnabled, "An account exists, so a transaction can be added")
        add.tap()
        let amount = app.textFields["transaction-amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        type("250.50", into: amount)
        type("Lunch", into: app.textFields["transaction-description"])
        keep(app, "Add transaction")
        app.buttons["transaction-save"].tap()

        let row = app.buttons.containing(.staticText, identifier: "Lunch").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The transaction is listed")
        keep(app, "Activity")

        app.tabBars.buttons["Home"].tap()
        let total = app.staticTexts.matching(identifier: "net-worth-total").firstMatch
        XCTAssertTrue(total.waitForExistence(timeout: 10))
        XCTAssertTrue(total.label.contains("749.50"), "The balance went down by the amount (\(total.label))")
        let spent = app.descendants(matching: .any).matching(identifier: "home-spent").firstMatch
        XCTAssertTrue(spent.waitForExistence(timeout: 10))
        XCTAssertTrue(spent.label.contains("250.50"), "Home shows this month's spending (\(spent.label))")
        keep(app, "Home with spending")

        app.tabBars.buttons["Activity"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let remove = app.buttons["transaction-remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        app.sheets.buttons["Remove transaction"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["No activity yet"].waitForExistence(timeout: 10), "The transaction is gone")

        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(total.waitForExistence(timeout: 10))
        XCTAssertTrue(total.label.contains("1,000.00"), "The balance is back (\(total.label))")
    }

    /// Phase 2: a goal is set from Home's goals tile, shows its progress, and is removed.
    @MainActor
    func testGoalShowsProgressOnHome() async throws {
        let app = SignedOut.launch()
        _ = try await signUp(app)

        let tile = app.descendants(matching: .any).matching(identifier: "home-goals").firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        tile.tap()
        let add = app.buttons["goals-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let name = app.textFields["goal-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        type("Laptop", into: name)
        type("4000", into: app.textFields["goal-target"])
        type("1000", into: app.textFields["goal-saved"])
        keep(app, "Add goal")
        app.buttons["goal-save"].tap()

        let row = app.buttons.containing(.staticText, identifier: "Laptop").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The goal is listed")
        XCTAssertTrue(app.descendants(matching: .any)["25 percent"].waitForExistence(timeout: 5), "Its ring shows 25%")
        keep(app, "Goals")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        XCTAssertTrue(tile.label.contains("25%") && tile.label.contains("Laptop"), "Home shows the goal (\(tile.label))")

        tile.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let remove = app.buttons["goal-remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        app.sheets.buttons["Remove goal"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["No goals yet"].waitForExistence(timeout: 10), "The goal is gone")
    }
}
