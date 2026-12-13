import XCTest

/// DESIGN.md §16, ADR-0030: sign-up, sign-in on a new device and step-up through the real UI
/// against the local Compose stack (`docker compose up`). Each test makes its own synthetic
/// account. Skipped when the stack is not running.
final class LiveStackUITests: XCTestCase {
    private struct Account {
        let email: String
        let password: String
        let secret: String
        var lastStep: UInt64
    }

    private let pin = "246813"

    override func setUp() async throws {
        continueAfterFailure = false
        let running = await LiveStack.isRunning()
        try XCTSkipUnless(running, "The local stack is not running (docker compose up -d --wait)")
    }

    @MainActor
    func testSignUpReachesHomeAsASettledDevice() async throws {
        let app = SignedOut.launch()
        _ = try await signUp(app)

        openSecurityCentre(app)
        XCTAssertTrue(app.buttons["security-new-codes"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["security-cooling-off"].exists, "The first device is settled")
        XCTAssertTrue(app.buttons["security-new-codes"].isEnabled)
    }

    @MainActor
    func testSignInOnANewDeviceStartsCoolingOff() async throws {
        var app = SignedOut.launch()
        var account = try await signUp(app)

        // Signing out deletes this phone's device key, so signing in again is a new device.
        app = SignedOut.launch()
        app.buttons["welcome-email"].tap()
        let email = app.textFields["signin-email"]
        XCTAssertTrue(email.waitForExistence(timeout: 5))
        type(account.email, into: email)
        type(account.password, into: app.secureTextFields["signin-password"])
        let totp = try await LiveStack.freshTotp(secret: account.secret, after: account.lastStep)
        account.lastStep = totp.step
        type(totp.code, into: app.textFields["digits-field"])
        app.buttons["Sign in"].tap()
        setUpPin(app)

        openSecurityCentre(app)
        XCTAssertTrue(app.descendants(matching: .any)["security-cooling-off"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["security-new-codes"].isEnabled, "No security changes during cooling-off")
    }

    /// Waits out the five minutes a sign-up counts as freshly confirmed (§5.4), so new
    /// recovery codes ask for an authenticator code first.
    @MainActor
    func testNewRecoveryCodesNeedStepUp() async throws {
        let app = SignedOut.launch()
        let account = try await signUp(app)
        openSecurityCentre(app)
        let newCodes = app.buttons["security-new-codes"]
        XCTAssertTrue(newCodes.waitForExistence(timeout: 10))

        try await Task.sleep(for: .seconds(5 * 60 + 15))
        newCodes.tap()

        XCTAssertTrue(app.staticTexts["Confirm it's you"].waitForExistence(timeout: 10), "Step-up is asked for")
        let totp = try await LiveStack.freshTotp(secret: account.secret, after: account.lastStep)
        type(totp.code, into: app.textFields["digits-field"])

        XCTAssertTrue(app.staticTexts["Your new recovery codes"].waitForExistence(timeout: 10))
        tapToggle(app.switches["recovery-saved"])
        app.buttons["Done"].tap()
        XCTAssertTrue(newCodes.waitForExistence(timeout: 5))
    }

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

    // MARK: Flows

    /// Welcome → details → email code → password → authenticator → recovery codes → PIN → Home.
    @MainActor
    private func signUp(_ app: XCUIApplication) async throws -> Account {
        let email = "ui-\(UUID().uuidString.lowercased())@example.com"
        let password = "ui test \(UUID().uuidString.prefix(13))"

        app.buttons["welcome-email"].tap()
        let createAccount = app.buttons["signin-create-account"]
        XCTAssertTrue(createAccount.waitForExistence(timeout: 5))
        createAccount.tap()
        let emailField = app.textFields["signup-email"]
        XCTAssertTrue(emailField.waitForExistence(timeout: 5))
        type(email, into: emailField)
        type("Amina", into: app.textFields["signup-name"])
        app.buttons["Continue"].tap()

        let digits = app.textFields["digits-field"]
        XCTAssertTrue(digits.waitForExistence(timeout: 10), "Check your email")
        let emailCode = try await LiveStack.emailedCode(
            to: email, subject: "Your Jamo code", pattern: #"code to finish signing up is (\d{6})"#
        )
        type(emailCode, into: digits)

        let newPassword = app.secureTextFields["signup-password"]
        XCTAssertTrue(newPassword.waitForExistence(timeout: 10), "Create a password")
        type(password, into: newPassword)
        type(password, into: app.secureTextFields["signup-password-confirm"])
        app.buttons["Continue"].tap()

        let secretText = app.staticTexts["totp-secret"]
        XCTAssertTrue(secretText.waitForExistence(timeout: 10), "Set up an authenticator")
        let secret = secretText.label.replacingOccurrences(of: " ", with: "")
        let totp = try await LiveStack.freshTotp(secret: secret, after: nil)
        type(totp.code, into: app.textFields["digits-field"])

        let saved = app.switches["recovery-saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 10), "Save your recovery codes")
        tapToggle(saved)
        app.buttons["Continue"].tap()

        setUpPin(app)
        return Account(email: email, password: password, secret: secret, lastStep: totp.step)
    }

    /// Choose a PIN, enter it again, decline Face ID if offered, and arrive at Home.
    @MainActor
    private func setUpPin(_ app: XCUIApplication) {
        let field = app.secureTextFields["digits-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "Choose a PIN")
        type(pin, into: field)
        XCTAssertTrue(app.staticTexts["Enter your PIN again"].waitForExistence(timeout: 5))
        type(pin, into: app.secureTextFields["digits-field"])

        let home = app.buttons["Profile and Security Centre"]
        let notNow = app.buttons["Not now"]
        _ = home.waitForExistence(timeout: 10) || notNow.exists
        if notNow.exists { notNow.tap() }
        XCTAssertTrue(home.waitForExistence(timeout: 10), "Home")
    }

    @MainActor
    private func openSecurityCentre(_ app: XCUIApplication) {
        app.buttons["Profile and Security Centre"].tap()
        let link = app.buttons["profile-security-centre"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
    }

    // MARK: Input

    /// Taps until the field has the keyboard, then types; a tap during a keyboard animation can miss.
    @MainActor
    private func type(_ text: String, into element: XCUIElement) {
        for _ in 0..<3 {
            element.tap()
            if (element.value(forKey: "hasKeyboardFocus") as? Bool) == true { break }
        }
        element.typeText(text)
    }

    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Taps the switch itself, at the trailing end of the row.
    @MainActor
    private func tapToggle(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    }
}
