import XCTest

// ADR-0030: Phase 2 flows against the running stack (manual accounts, transactions, goals,
// display currency, hide balances, export). The currency test needs rates: run infra/scripts/dev-fx-rates.sh first.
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

    /// Phase 2: changing the display currency converts the Home total with a dated rate ("≈"),
    /// using the local fixture rates (KES 129.25 per USD).
    @MainActor
    func testDisplayCurrencyConvertsTheTotal() async throws {
        let app = SignedOut.launch()
        _ = try await signUp(app)
        try await chooseDisplayCurrency("USD", in: app)

        app.tabBars.buttons["Accounts"].tap()
        let add = app.buttons["accounts-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let name = app.textFields["account-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        type("Wallet", into: name)
        type("10", into: app.textFields["account-balance"])
        app.buttons["account-save"].tap()
        XCTAssertTrue(app.buttons.containing(.staticText, identifier: "Wallet").firstMatch.waitForExistence(timeout: 10))

        app.tabBars.buttons["Home"].tap()
        try await chooseDisplayCurrency("KES", in: app)
        let total = app.staticTexts.matching(identifier: "net-worth-total").firstMatch
        XCTAssertTrue(total.waitForExistence(timeout: 10))
        // Fails the test if Home does not show about Ksh 1,292.50 ($10.00 at 129.25) in time.
        let converted = NSPredicate(format: "label CONTAINS '≈' AND label CONTAINS '1,292.50'")
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: converted, object: total)], timeout: 10)
        let source = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'test rates'")).firstMatch
        XCTAssertTrue(source.exists, "The rate's source is shown")
        keep(app, "Home converted to KES")
    }

    /// Phase 2: the eye on Home hides every amount and shows them again (DESIGN.md §14.11).
    @MainActor
    func testHideBalancesRedactsAmounts() async throws {
        let app = SignedOut.launch()
        _ = try await signUp(app)

        app.tabBars.buttons["Accounts"].tap()
        let add = app.buttons["accounts-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let name = app.textFields["account-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        type("Savings", into: name)
        type("4321.09", into: app.textFields["account-balance"])
        app.buttons["account-save"].tap()
        XCTAssertTrue(app.buttons.containing(.staticText, identifier: "Savings").firstMatch.waitForExistence(timeout: 10))

        app.tabBars.buttons["Home"].tap()
        let amount = app.staticTexts.containing(NSPredicate(format: "label CONTAINS '4,321.09'")).firstMatch
        XCTAssertTrue(amount.waitForExistence(timeout: 10), "The balance shows")
        let eye = app.buttons["home-hide-balances"]
        XCTAssertTrue(eye.waitForExistence(timeout: 5))
        eye.tap()
        let gone = NSPredicate(format: "exists == false")
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: gone, object: amount)], timeout: 5)
        keep(app, "Home with balances hidden")

        app.tabBars.buttons["Accounts"].tap()
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS '4,321.09'")).firstMatch.exists,
                       "Hidden on every tab")
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(eye.waitForExistence(timeout: 5))
        eye.tap()
        XCTAssertTrue(amount.waitForExistence(timeout: 5), "Shown again")
    }

    /// Phase 2: Profile → Privacy → Export my data builds the file and saves it through the system's
    /// save sheet (ADR-0032). A new sign-up is still freshly confirmed, so no step-up is asked.
    @MainActor
    func testExportMyDataSavesAFile() async throws {
        let app = SignedOut.launch()
        _ = try await signUp(app)

        app.buttons["Profile and Security Centre"].tap()
        let privacy = app.buttons["profile-privacy"]
        XCTAssertTrue(privacy.waitForExistence(timeout: 5))
        privacy.tap()
        let export = app.buttons["export-start"]
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        keep(app, "Privacy")
        export.tap()

        // The save sheet's own button: "Save", or "Move" / "Export" on some iOS versions.
        let save = app.buttons.matching(NSPredicate(format: "label IN {'Save', 'Export', 'Move'}")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 20), "The save sheet opens")
        keep(app, "Saving the export")
        save.tap()
        XCTAssertTrue(app.descendants(matching: .any)["export-saved"].waitForExistence(timeout: 10), "Saved")
    }

    /// From Home: Profile → Display currency → the code, back on Profile once saved, then Done.
    @MainActor
    private func chooseDisplayCurrency(_ code: String, in app: XCUIApplication) async throws {
        app.tabBars.buttons["Home"].tap()
        let profile = app.buttons["Profile and Security Centre"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        profile.tap()
        let row = app.buttons["profile-display-currency"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let choice = app.buttons["currency-\(code)"]
        for _ in 0..<15 where !(choice.exists && choice.isHittable) { app.swipeUp() }
        XCTAssertTrue(choice.isHittable, "\(code) is in the list")
        choice.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Back on Profile once saved")
        let saved = NSPredicate(format: "label CONTAINS %@", code)
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: saved, object: row)], timeout: 10)
        app.buttons["Done"].tap()
    }
}
