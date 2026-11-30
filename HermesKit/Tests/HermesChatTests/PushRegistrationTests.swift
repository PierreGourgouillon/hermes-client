import Foundation
import HermesAPI
import Testing

@testable import HermesChat

/// The system permission, scripted.
actor FakeAuthorizer: NotificationAuthorizing {
    var status: NotificationAuthorization
    /// What the user answers when asked.
    var grants: Bool
    private(set) var requests = 0

    init(_ status: NotificationAuthorization, grants: Bool = true) {
        self.status = status
        self.grants = grants
    }

    func set(_ status: NotificationAuthorization) {
        self.status = status
    }

    func authorization() async -> NotificationAuthorization {
        status
    }

    func requestAuthorization() async -> Bool {
        requests += 1
        status = grants ? .authorized : .denied
        return grants
    }
}

/// Counts the token requests made to the system.
@MainActor
final class FakeRegistrar: RemoteNotificationRegistering {
    private(set) var count = 0

    func registerForRemoteNotifications() {
        count += 1
    }
}

/// Every device call the fake sidecars receive, in order, and the failures they answer with.
actor DeviceCallLog {
    enum Call: Equatable {
        case register(sidecar: String, token: String, platform: DevicePlatform, environment: PushEnvironment)
        case unregister(sidecar: String, token: String)
    }

    private(set) var calls: [Call] = []
    private var registerFailure: DeviceError?
    private var unregisterFailure: DeviceError?

    func failRegisters(with error: DeviceError?) {
        registerFailure = error
    }

    func failUnregisters(with error: DeviceError?) {
        unregisterFailure = error
    }

    func record(_ call: Call) throws {
        calls.append(call)
        switch call {
        case .register: if let registerFailure { throw registerFailure }
        case .unregister: if let unregisterFailure { throw unregisterFailure }
        }
    }
}

/// A sidecar at one location, which logs its device calls.
struct FakeDeviceSidecar: DeviceRegistering {
    let url: URL
    let log: DeviceCallLog

    func registerDevice(token: String, platform: DevicePlatform, environment: PushEnvironment) async throws {
        try await log.record(
            .register(sidecar: url.absoluteString, token: token, platform: platform, environment: environment))
    }

    func unregisterDevice(token: String) async throws {
        try await log.record(.unregister(sidecar: url.absoluteString, token: token))
    }
}

/// In-memory storage, shared between the registrations of one test like `UserDefaults` between launches.
final class MemoryPushStorage: PushRegistrationStorage, @unchecked Sendable {
    var state: PushRegistrationState?

    init(_ state: PushRegistrationState? = nil) {
        self.state = state
    }

    func load() -> PushRegistrationState? { state }
    func save(_ state: PushRegistrationState) { self.state = state }
}

@MainActor
@Suite("Push registration")
struct PushRegistrationTests {
    private static let sidecar = URL(string: "https://hermes.example.test/sidecar")!
    private static let otherSidecar = URL(string: "https://other.example.test/sidecar")!
    private static let tokenData = Data([0x0a, 0xb1, 0xff, 0x00, 0x12, 0x34, 0x56, 0x78])
    private static let token = "0ab1ff0012345678"
    private static let newTokenData = Data([0xde, 0xad, 0xbe, 0xef, 0x00, 0x00, 0x00, 0x01])
    private static let newToken = "deadbeef00000001"

    let log = DeviceCallLog()
    let storage: MemoryPushStorage
    let authorizer: FakeAuthorizer
    let registrar = FakeRegistrar()

    init(state: PushRegistrationState? = nil, authorization: NotificationAuthorization = .authorized) {
        storage = MemoryPushStorage(state)
        authorizer = FakeAuthorizer(authorization)
    }

    init() {
        self.init(state: nil)
    }

    private func makeRegistration(sidecarURL: URL? = Self.sidecar, hasKey: Bool = true) -> PushRegistration {
        let log = log
        return PushRegistration(
            platform: .ios,
            environment: .sandbox,
            storage: storage,
            authorizer: authorizer,
            registrar: registrar,
            currentSidecarURL: { sidecarURL },
            makeClient: { url in hasKey ? FakeDeviceSidecar(url: url, log: log) : nil }
        )
    }

    private static func registered(_ token: String = token, sidecar: URL = sidecar) -> DeviceCallLog.Call {
        .register(sidecar: sidecar.absoluteString, token: token, platform: .ios, environment: .sandbox)
    }

    private static func unregistered(_ token: String = token, sidecar: URL = sidecar) -> DeviceCallLog.Call {
        .unregister(sidecar: sidecar.absoluteString, token: token)
    }

    // MARK: Pure helpers

    @Test("the entitlement environment maps to the sidecar's", arguments: [
        ("development", PushEnvironment?.some(.sandbox)),
        ("production", .production),
        (" Production\n", .production),
        ("", nil),
        ("$(APS_ENVIRONMENT)", nil),
    ])
    func environmentMapping(value: String, expected: PushEnvironment?) {
        #expect(PushEnvironment(apsEnvironment: value) == expected)
    }

    @Test("a token is lowercase hex, two digits per byte")
    func hexEncoding() {
        #expect(DeviceToken.hex(Self.tokenData) == Self.token)
        #expect(DeviceToken.hex(Data()) == "")
    }

    @Test("the storage round-trips the state through UserDefaults")
    func userDefaultsStorage() throws {
        let suite = "test.push.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let storage = UserDefaultsPushRegistrationStorage(defaults: defaults)
        #expect(storage.load() == nil)

        let state = PushRegistrationState(isEnabled: true, token: Self.token, sidecarURL: Self.sidecar.absoluteString)
        storage.save(state)

        #expect(UserDefaultsPushRegistrationStorage(defaults: defaults).load() == state)
    }

    // MARK: Toggle

    @Test("turning on asks for permission, then for a token, which is registered with the sidecar")
    func turnOn() async {
        let test = PushRegistrationTests(authorization: .notDetermined)
        let registration = test.makeRegistration()

        await registration.setEnabled(true)

        #expect(registration.isEnabled)
        #expect(await test.authorizer.requests == 1)
        #expect(test.registrar.count == 1)
        #expect(await test.log.calls.isEmpty)

        await registration.didRegister(deviceToken: Self.tokenData)

        #expect(await test.log.calls == [Self.registered()])
        #expect(test.storage.state == PushRegistrationState(
            isEnabled: true, token: Self.token, sidecarURL: Self.sidecar.absoluteString))
        #expect(registration.problem == nil)
    }

    @Test("turning on when the user refuses leaves the toggle off and asks for no token")
    func turnOnRefused() async {
        let test = PushRegistrationTests(authorization: .notDetermined)
        await test.authorizer.setGrants(false)
        let registration = test.makeRegistration()

        await registration.setEnabled(true)

        #expect(!registration.isEnabled)
        #expect(test.storage.state?.isEnabled == false)
        #expect(test.registrar.count == 0)
        #expect(registration.problem != nil)
    }

    @Test("turning on when denied in the system settings does not ask again")
    func turnOnDenied() async {
        let test = PushRegistrationTests(authorization: .denied)
        let registration = test.makeRegistration()

        await registration.setEnabled(true)

        #expect(!registration.isEnabled)
        #expect(await test.authorizer.requests == 0)
        #expect(test.registrar.count == 0)
    }

    @Test("turning off unregisters the stored token from the sidecar it was registered with")
    func turnOff() async {
        let test = PushRegistrationTests(state: PushRegistrationState(
            isEnabled: true, token: Self.token, sidecarURL: Self.sidecar.absoluteString))
        let registration = test.makeRegistration()

        await registration.setEnabled(false)

        #expect(!registration.isEnabled)
        #expect(await test.log.calls == [Self.unregistered()])
        #expect(test.storage.state == PushRegistrationState(isEnabled: false))
    }

    @Test("a token the sidecar could not unregister is kept, and the next refresh tries again")
    func turnOffRetried() async {
        let test = PushRegistrationTests(state: PushRegistrationState(
            isEnabled: true, token: Self.token, sidecarURL: Self.sidecar.absoluteString))
        await test.log.failUnregisters(with: .api(.network))
        let registration = test.makeRegistration()

        await registration.setEnabled(false)

        #expect(!registration.isEnabled)
        #expect(test.storage.state?.token == Self.token)
        #expect(registration.problem != nil)

        await test.log.failUnregisters(with: nil)
        await test.makeRegistration().refresh()

        #expect(await test.log.calls == [Self.unregistered(), Self.unregistered()])
        #expect(test.storage.state == PushRegistrationState(isEnabled: false))
        #expect(test.registrar.count == 0)
    }

    @Test("a sidecar without push configuration cannot hold the token: turning off forgets it")
    func turnOffPushNotConfigured() async {
        let test = PushRegistrationTests(state: PushRegistrationState(
            isEnabled: true, token: Self.token, sidecarURL: Self.sidecar.absoluteString))
        await test.log.failUnregisters(with: .pushNotConfigured)
        let registration = test.makeRegistration()

        await registration.setEnabled(false)

        #expect(test.storage.state == PushRegistrationState(isEnabled: false))
        #expect(registration.problem == nil)
    }

    @Test("a registration the sidecar refuses shows why and stores no token")
    func registerFails() async {
        let test = PushRegistrationTests(state: PushRegistrationState(isEnabled: true))
        await test.log.failRegisters(with: .pushNotConfigured)
        let registration = test.makeRegistration()

        await registration.didRegister(deviceToken: Self.tokenData)

        #expect(registration.isEnabled)
        #expect(registration.problem == DeviceError.pushNotConfigured.errorDescription)
        #expect(test.storage.state?.token == nil)
    }

    @Test("a token is not registered while the toggle is off")
    func tokenWhileOff() async {
        let test = PushRegistrationTests(state: PushRegistrationState(isEnabled: false))
        let registration = test.makeRegistration()

        await registration.didRegister(deviceToken: Self.tokenData)

        #expect(await test.log.calls.isEmpty)
    }

    @Test("without the API key nothing is sent and the reason is shown")
    func noKey() async {
        let test = PushRegistrationTests(state: PushRegistrationState(isEnabled: true))
        let registration = test.makeRegistration(hasKey: false)

        await registration.didRegister(deviceToken: Self.tokenData)

        #expect(await test.log.calls.isEmpty)
        #expect(registration.problem != nil)
    }

    // MARK: Launch

    @Test("on launch with the toggle on and permission granted, a token is asked for and registered again")
    func launchAuthorized() async {
        let test = PushRegistrationTests(state: PushRegistrationState(
            isEnabled: true, token: Self.token, sidecarURL: Self.sidecar.absoluteString))
        let registration = test.makeRegistration()

        await registration.refresh()
        #expect(test.registrar.count == 1)
        await registration.didRegister(deviceToken: Self.tokenData)

        // Same token, same sidecar: registered again (the sidecar updates it), nothing to remove.
        #expect(await test.log.calls == [Self.registered()])
        #expect(registration.isEnabled)
    }

    @Test("on launch, permission denied in the system settings turns the toggle off and unregisters the token")
    func launchDenied() async {
        let test = PushRegistrationTests(
            state: PushRegistrationState(isEnabled: true, token: Self.token, sidecarURL: Self.sidecar.absoluteString),
            authorization: .denied
        )
        let registration = test.makeRegistration()

        await registration.refresh()

        #expect(!registration.isEnabled)
        #expect(test.registrar.count == 0)
        #expect(await test.log.calls == [Self.unregistered()])
        #expect(test.storage.state == PushRegistrationState(isEnabled: false))
    }

    @Test("on launch, a permission never asked (app reinstalled) turns the toggle off without asking")
    func launchNotDetermined() async {
        let test = PushRegistrationTests(
            state: PushRegistrationState(isEnabled: true, token: Self.token, sidecarURL: Self.sidecar.absoluteString),
            authorization: .notDetermined
        )
        let registration = test.makeRegistration()

        await registration.refresh()

        #expect(!registration.isEnabled)
        #expect(await test.authorizer.requests == 0)
        #expect(test.registrar.count == 0)
        #expect(await test.log.calls == [Self.unregistered()])
        #expect(test.storage.state == PushRegistrationState(isEnabled: false))
    }

    @Test("a token that arrives after the sidecar was removed is not registered")
    func tokenWithoutSidecar() async {
        let test = PushRegistrationTests(state: PushRegistrationState(isEnabled: true))
        let registration = test.makeRegistration(sidecarURL: nil)

        await registration.didRegister(deviceToken: Self.tokenData)

        #expect(await test.log.calls.isEmpty)
        #expect(test.storage.state?.token == nil)
    }

    @Test("turning off then on again unregisters the token, then registers it again")
    func offThenOn() async {
        let test = PushRegistrationTests(state: PushRegistrationState(
            isEnabled: true, token: Self.token, sidecarURL: Self.sidecar.absoluteString))
        let registration = test.makeRegistration()

        await registration.setEnabled(false)
        await registration.setEnabled(true)
        await registration.didRegister(deviceToken: Self.tokenData)

        #expect(registration.isEnabled)
        #expect(await test.log.calls == [Self.unregistered(), Self.registered()])
        #expect(test.storage.state == PushRegistrationState(
            isEnabled: true, token: Self.token, sidecarURL: Self.sidecar.absoluteString))
    }

    @Test("on launch with the toggle off nothing happens")
    func launchOff() async {
        let test = PushRegistrationTests(state: nil)
        let registration = test.makeRegistration()

        await registration.refresh()

        #expect(!registration.isEnabled)
        #expect(test.registrar.count == 0)
        #expect(await test.log.calls.isEmpty)
        #expect(await test.authorizer.requests == 0)
    }

    @Test("a new token unregisters the old one, then registers the new one")
    func newToken() async {
        let test = PushRegistrationTests(state: PushRegistrationState(
            isEnabled: true, token: Self.token, sidecarURL: Self.sidecar.absoluteString))
        let registration = test.makeRegistration()

        await registration.didRegister(deviceToken: Self.newTokenData)

        #expect(await test.log.calls == [Self.unregistered(), Self.registered(Self.newToken)])
        #expect(test.storage.state?.token == Self.newToken)
    }

    @Test("a new sidecar location unregisters the token from the old sidecar, then registers it with the new one")
    func newSidecar() async {
        let test = PushRegistrationTests(state: PushRegistrationState(
            isEnabled: true, token: Self.token, sidecarURL: Self.sidecar.absoluteString))
        let registration = test.makeRegistration(sidecarURL: Self.otherSidecar)

        await registration.refresh()
        await registration.didRegister(deviceToken: Self.tokenData)

        #expect(await test.log.calls == [Self.unregistered(), Self.registered(sidecar: Self.otherSidecar)])
        #expect(test.storage.state?.sidecarURL == Self.otherSidecar.absoluteString)
    }

    @Test("the old sidecar's unregistration is best effort: a failure does not stop the new registration")
    func newSidecarOldUnreachable() async {
        let test = PushRegistrationTests(state: PushRegistrationState(
            isEnabled: true, token: Self.token, sidecarURL: Self.sidecar.absoluteString))
        await test.log.failUnregisters(with: .api(.network))
        let registration = test.makeRegistration(sidecarURL: Self.otherSidecar)

        await registration.didRegister(deviceToken: Self.tokenData)

        #expect(await test.log.calls == [Self.unregistered(), Self.registered(sidecar: Self.otherSidecar)])
        #expect(test.storage.state == PushRegistrationState(
            isEnabled: true, token: Self.token, sidecarURL: Self.otherSidecar.absoluteString))
        #expect(registration.problem == nil)
    }

    @Test("without a sidecar any more, the token is unregistered and the toggle stays on")
    func sidecarRemoved() async {
        let test = PushRegistrationTests(state: PushRegistrationState(
            isEnabled: true, token: Self.token, sidecarURL: Self.sidecar.absoluteString))
        let registration = test.makeRegistration(sidecarURL: nil)

        await registration.refresh()

        #expect(registration.isEnabled)
        #expect(test.registrar.count == 0)
        #expect(await test.log.calls == [Self.unregistered()])
        #expect(test.storage.state == PushRegistrationState(isEnabled: true))
    }

    @Test("operations run in the order they are called")
    func serialized() async {
        let test = PushRegistrationTests(state: PushRegistrationState(isEnabled: true))
        let registration = test.makeRegistration()

        async let registered: Void = registration.didRegister(deviceToken: Self.tokenData)
        async let disabled: Void = registration.setEnabled(false)
        _ = await (registered, disabled)

        // Whatever order they started in, the end state is consistent: no token left behind while off.
        let calls = await test.log.calls
        if calls.count == 2 {
            #expect(calls == [Self.registered(), Self.unregistered()])
        } else {
            #expect(calls.isEmpty)
        }
        #expect(test.storage.state == PushRegistrationState(isEnabled: false))
    }

    @Test("a failure to get a token is shown")
    func tokenFailure() {
        let registration = makeRegistration()

        registration.didFailToRegister(URLError(.notConnectedToInternet))

        #expect(registration.problem != nil)
    }
}

extension FakeAuthorizer {
    func setGrants(_ grants: Bool) {
        self.grants = grants
    }
}
