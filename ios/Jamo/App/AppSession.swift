import Foundation
import Observation
import os

/// When the app lock asks again (DESIGN.md §5.3): on every cold start, and when the app comes
/// back after 2 minutes or more in the background.
nonisolated enum AppLockPolicy {
    static let graceSeconds: TimeInterval = 120

    static func requiresUnlock(backgroundedAt: Date?, now: Date) -> Bool {
        guard let backgroundedAt else { return false }
        return now.timeIntervalSince(backgroundedAt) >= graceSeconds || now < backgroundedAt
    }
}

/// The signed-in state of this device. The session token lives only in the Keychain; the
/// app lock (PIN, optionally Face ID) protects it on the device but is not a sign-in factor.
@MainActor
@Observable
final class AppSession {
    enum Phase: Equatable {
        case signedOut
        /// Signed in, but no app-lock PIN yet: nothing else is reachable until one is set.
        case needsPin
        case locked
        case unlocked
    }

    enum SignedOutReason: Equatable {
        case user
        case tooManyPinAttempts
        case sessionEnded
    }

    private(set) var phase: Phase
    private(set) var profile: Profile?
    private(set) var signedOutReason: SignedOutReason?
    private(set) var faceIDEnabled: Bool
    /// DESIGN.md §14.11: amounts are redacted on every tab while true. Lasts until the app locks;
    /// each unlock starts from `hideBalancesByDefault`.
    var balancesHidden: Bool
    /// A preference on this phone, not financial data; removed on sign-out.
    private(set) var hideBalancesByDefault: Bool

    let api: AuthAPI?
    /// ADR-0031: financial data, in memory only; cleared on lock and sign-out.
    let accounts = AccountsStore()
    let transactions = TransactionsStore()
    let goals = GoalsStore()
    let rates = RatesStore()
    private let keychain: Keychain
    private let defaults: UserDefaults
    private var backgroundedAt: Date?
    private let logger = Logger(subsystem: "com.jamo.app", category: "session")
    private static let faceIDKey = "appLock.biometricsEnabled"
    private static let hideBalancesKey = "privacy.hideBalancesByDefault"

    init(api: AuthAPI?, keychain: Keychain = .app, defaults: UserDefaults = .standard) {
        self.api = api
        self.keychain = keychain
        self.defaults = defaults
        faceIDEnabled = defaults.bool(forKey: Self.faceIDKey)
        let hide = defaults.bool(forKey: Self.hideBalancesKey)
        hideBalancesByDefault = hide
        balancesHidden = hide
        let hasToken = (try? keychain.read(.sessionToken)) != nil
        if !hasToken {
            phase = .signedOut
        } else {
            phase = CryptoLayer.hasPin(keychain: keychain) ? .locked : .needsPin
        }
        accounts.session = self
        transactions.session = self
        goals.session = self
        rates.session = self
    }

    static func live() -> AppSession {
        AppSession(api: GatewayConfig.current.map { AuthAPI(client: GatewayClient(baseURL: $0)) })
    }

    var biometricsAvailable: Biometrics.Kind? { Biometrics.available }

    // MARK: Signing in

    /// Before a sign-up or sign-in: a new device key, since the server binds a key to one account.
    func prepareDeviceKey() throws(CryptoLayerError) {
        try CryptoLayer.createDeviceKey(keychain: keychain)
    }

    func didSignIn(token: String) {
        do {
            try keychain.write(.sessionToken, Data(token.utf8))
        } catch {
            logger.error("Could not store the session token")
            wipe(reason: .sessionEnded)
            return
        }
        signedOutReason = nil
        phase = CryptoLayer.hasPin(keychain: keychain) ? .unlocked : .needsPin
        if phase == .unlocked { Task { await loadProfile() } }
    }

    // MARK: App lock

    func createPin(_ pin: String, enableFaceID: Bool) throws(CryptoLayerError) {
        try CryptoLayer.setPin(pin, keychain: keychain)
        setFaceID(enableFaceID)
        phase = .unlocked
        Task { await loadProfile() }
    }

    func setHideBalancesByDefault(_ hide: Bool) {
        hideBalancesByDefault = hide
        defaults.set(hide, forKey: Self.hideBalancesKey)
        balancesHidden = hide
    }

    func setFaceID(_ enabled: Bool) {
        faceIDEnabled = enabled && Biometrics.available != nil
        defaults.set(faceIDEnabled, forKey: Self.faceIDKey)
    }

    /// Returns the result so the lock screen can show attempts left.
    func unlock(pin: String) -> PinCheck {
        let result: PinCheck
        do {
            result = try CryptoLayer.checkPin(pin, keychain: keychain)
        } catch {
            // The PIN cannot be checked at all: fail closed.
            result = .lockedOut
        }
        switch result {
        case .correct:
            phase = .unlocked
            Task { await loadProfile() }
        case .lockedOut:
            Task { await signOut(reason: .tooManyPinAttempts) }
        case .wrong:
            break
        }
        return result
    }

    func unlockWithBiometrics() async {
        guard phase == .locked, faceIDEnabled else { return }
        if await Biometrics.authenticate(reason: String(localized: "Unlock Jamo")) {
            phase = .unlocked
            await loadProfile()
        }
    }

    /// ADR-0028: the app lock again before approving another device. The same PIN counter as
    /// unlocking, so five wrong PINs sign this phone out.
    func confirmPin(_ pin: String) -> PinCheck {
        let result: PinCheck
        do {
            result = try CryptoLayer.checkPin(pin, keychain: keychain)
        } catch {
            result = .lockedOut
        }
        if result == .lockedOut { Task { await signOut(reason: .tooManyPinAttempts) } }
        return result
    }

    /// ADR-0028: Face ID instead of the PIN, if it is turned on. False for anything but a match.
    func confirmWithBiometrics(reason: String) async -> Bool {
        guard faceIDEnabled else { return false }
        return await Biometrics.authenticate(reason: reason)
    }

    func didEnterBackground(at date: Date = .now) {
        backgroundedAt = date
    }

    func didBecomeActive(at date: Date = .now) {
        defer { backgroundedAt = nil }
        if phase == .unlocked, AppLockPolicy.requiresUnlock(backgroundedAt: backgroundedAt, now: date) {
            lock()
        }
    }

    /// Back to the lock screen; financial data is forgotten until the next unlock (ADR-0031).
    func lock() {
        guard phase == .unlocked else { return }
        accounts.clear()
        transactions.clear()
        goals.clear()
        rates.clear()
        balancesHidden = hideBalancesByDefault
        phase = .locked
    }

    // MARK: Profile and signing out

    func loadProfile() async {
        guard let api, let token = sessionToken() else { return }
        do {
            profile = try await api.profile(token: token)
        } catch .unauthenticated {
            wipe(reason: .sessionEnded)
        } catch {
            // Offline or unavailable: keep the session; screens show what they have.
        }
    }

    /// Changes the display currency (no step-up, DESIGN.md §6.2). Returns a message, or nil.
    func setDisplayCurrency(_ code: String) async -> String? {
        do {
            profile = try await withSession { api, token throws(GatewayError) in try await api.setDisplayCurrency(token: token, code) }
            return nil
        } catch {
            return AuthMessages.text(for: error, in: .general)
        }
    }

    /// Tells the server (best effort), then removes the token, device key, PIN and settings.
    func signOut(reason: SignedOutReason = .user) async {
        if let api, let token = sessionToken() {
            try? await api.signOut(token: token)
        }
        wipe(reason: reason)
    }

    private func wipe(reason: SignedOutReason) {
        do {
            try keychain.deleteAll()
        } catch {
            logger.error("Could not remove every Keychain item on sign-out")
        }
        defaults.removeObject(forKey: Self.faceIDKey)
        faceIDEnabled = false
        defaults.removeObject(forKey: Self.hideBalancesKey)
        hideBalancesByDefault = false
        balancesHidden = false
        profile = nil
        accounts.clear()
        transactions.clear()
        goals.clear()
        rates.clear()
        signedOutReason = reason
        phase = .signedOut
    }

    // MARK: Step-up and the Security Centre

    /// Runs a signed-in request. If the server says the session has ended, this phone signs
    /// out (fail closed); every other error goes back to the screen.
    func withSession<T: Sendable>(
        _ work: @Sendable (AuthAPI, String) async throws(GatewayError) -> T
    ) async throws(GatewayError) -> T {
        guard let api else { throw .notConfigured }
        guard let token = sessionToken() else {
            wipe(reason: .sessionEnded)
            throw .unauthenticated
        }
        do {
            return try await work(api, token)
        } catch .unauthenticated {
            wipe(reason: .sessionEnded)
            throw .unauthenticated
        }
    }

    /// §5.4: a TOTP check makes the session fresh for 5 minutes. The server rotates the
    /// token, so the new one replaces the old one at once.
    func stepUp(code: String) async throws(GatewayError) {
        let signedIn = try await withSession { api, token throws(GatewayError) in
            try await api.stepUp(token: token, totpCode: code)
        }
        do {
            try keychain.write(.sessionToken, Data(signedIn.sessionToken.utf8))
        } catch {
            // The old token is already revoked; without the new one this phone is signed out.
            logger.error("Could not store the session token")
            wipe(reason: .sessionEnded)
            throw .unauthenticated
        }
    }

    /// After this phone removed itself from the account: the server has already signed it out.
    func didRemoveThisDevice() {
        wipe(reason: .user)
    }

    func sessionToken() -> String? {
        guard let data = try? keychain.read(.sessionToken) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
