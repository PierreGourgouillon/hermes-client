import Foundation
import HermesAPI

#if !os(Linux)
    import Observation
#endif

extension PushEnvironment {
    /// The APNs environment of a build, from its `aps-environment` entitlement value (the app's Info.plist key
    /// `HermesAPSEnvironment`): `development` gets sandbox tokens, `production` production ones. `nil` for
    /// anything else.
    public init?(apsEnvironment: String) {
        switch apsEnvironment.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "development": self = .sandbox
        case "production": self = .production
        default: return nil
        }
    }
}

/// APNs device tokens.
public enum DeviceToken {
    /// The token as the sidecar takes it: lowercase hex, two digits per byte.
    public static func hex(_ token: Data) -> String {
        let digits = Array("0123456789abcdef")
        var text = ""
        text.reserveCapacity(token.count * 2)
        for byte in token {
            text.append(digits[Int(byte >> 4)])
            text.append(digits[Int(byte & 0x0F)])
        }
        return text
    }
}

/// The sidecar's device routes. `SidecarClient` conforms; tests provide a fake.
public protocol DeviceRegistering: Sendable {
    func registerDevice(token: String, platform: DevicePlatform, environment: PushEnvironment) async throws
    func unregisterDevice(token: String) async throws
}

extension SidecarClient: DeviceRegistering {}

/// Whether the system lets the app show notifications.
public enum NotificationAuthorization: Sendable, Equatable {
    /// Allowed (provisional and ephemeral included).
    case authorized
    /// Turned off in the system settings.
    case denied
    /// Never asked.
    case notDetermined
}

/// The system's notification permission (`UNUserNotificationCenter` in the app).
public protocol NotificationAuthorizing: Sendable {
    func authorization() async -> NotificationAuthorization
    /// Asks the user to allow alerts and sounds. `true` when allowed.
    func requestAuthorization() async -> Bool
}

/// Asks the system for an APNs device token (`registerForRemoteNotifications()` in the app). The token
/// arrives later, through the app delegate, in `PushRegistration.didRegister(deviceToken:)`.
@MainActor
public protocol RemoteNotificationRegistering {
    func registerForRemoteNotifications()
}

/// What `PushRegistration` keeps between launches: the Notifications toggle, and the token last registered
/// with the sidecar at `sidecarURL`, so that it can be removed from there later.
public struct PushRegistrationState: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    /// The hex token the sidecar has, or `nil` when it has none of this device (as far as the app knows).
    public var token: String?
    /// The sidecar `token` was registered with.
    public var sidecarURL: String?

    public init(isEnabled: Bool = false, token: String? = nil, sidecarURL: String? = nil) {
        self.isEnabled = isEnabled
        self.token = token
        self.sidecarURL = sidecarURL
    }
}

/// Persistence of `PushRegistrationState`.
public protocol PushRegistrationStorage: Sendable {
    func load() -> PushRegistrationState?
    func save(_ state: PushRegistrationState)
}

/// `UserDefaults`-backed storage, like `UserDefaultsSettingsStorage`. A device token is not a secret.
public final class UserDefaultsPushRegistrationStorage: PushRegistrationStorage, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "pushRegistration"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> PushRegistrationState? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(PushRegistrationState.self, from: data)
    }

    public func save(_ state: PushRegistrationState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: key)
    }
}

/// Registers this device with the sidecar for push notifications, and keeps that registration right: the
/// Notifications toggle of the settings.
///
/// - On: asks the system for permission, then for a token, which the app delegate hands to
///   `didRegister(deviceToken:)`; that registers it (`PUT /devices/{token}`).
/// - Off: unregisters the stored token (`DELETE /devices/{token}`). If that fails it is kept, and
///   `refresh()` tries again.
/// - `refresh()`, on each launch and when the connection settings change: with the toggle on and permission
///   granted, asks for the token again (it can change). Permission turned off in the system settings turns the
///   toggle off and unregisters the token.
/// - A new token unregisters the old one, then registers the new one. A new sidecar location unregisters the
///   token from the old sidecar (best effort), then registers it with the new one.
///
/// Operations run one after the other, in the order they are called.
@MainActor
#if !os(Linux)
    @Observable
#endif
public final class PushRegistration {
    /// The toggle: `true` while the user wants notifications and the system allows them.
    public private(set) var isEnabled: Bool
    /// Why the last operation failed, for the settings. `nil` after a success.
    public private(set) var problem: String?
    /// `true` while an operation runs.
    public private(set) var isUpdating = false

    public let platform: DevicePlatform
    public let environment: PushEnvironment

    private var state: PushRegistrationState
    private let storage: any PushRegistrationStorage
    private let authorizer: any NotificationAuthorizing
    private let registrar: any RemoteNotificationRegistering
    private let currentSidecarURL: @MainActor () -> URL?
    private let makeClient: @MainActor (URL) -> (any DeviceRegistering)?
    /// The operation running or queued last: the next one waits for it.
    private var tail: Task<Void, Never>?

    /// `currentSidecarURL` reads the sidecar of the saved connection settings, `nil` without one. `makeClient`
    /// builds a client for a sidecar location (the current one, or the one a token was registered with), or
    /// `nil` when it cannot (no API key).
    public init(
        platform: DevicePlatform,
        environment: PushEnvironment,
        storage: any PushRegistrationStorage,
        authorizer: any NotificationAuthorizing,
        registrar: any RemoteNotificationRegistering,
        currentSidecarURL: @escaping @MainActor () -> URL?,
        makeClient: @escaping @MainActor (URL) -> (any DeviceRegistering)?
    ) {
        self.platform = platform
        self.environment = environment
        self.storage = storage
        self.authorizer = authorizer
        self.registrar = registrar
        self.currentSidecarURL = currentSidecarURL
        self.makeClient = makeClient
        let state = storage.load() ?? PushRegistrationState()
        self.state = state
        isEnabled = state.isEnabled
    }

    /// Turns notifications on or off, from the toggle.
    public func setEnabled(_ enabled: Bool) async {
        await serially { [self] in
            problem = nil
            if enabled {
                await enable()
            } else {
                setStoredEnabled(false)
                await unregisterStoredToken(retryLater: true)
            }
        }
    }

    /// Brings the registration in line with the permission and the settings: on each launch, and after the
    /// connection settings change.
    public func refresh() async {
        await serially { [self] in
            guard state.isEnabled else {
                // A token left by a failed unregistration.
                if state.token != nil {
                    await unregisterStoredToken(retryLater: true)
                }
                return
            }
            guard currentSidecarURL() != nil else {
                // No sidecar any more: nothing can be registered. The toggle stays on for when one is set.
                await unregisterStoredToken(retryLater: false)
                return
            }
            switch await authorizer.authorization() {
            case .authorized:
                registrar.registerForRemoteNotifications()
            case .denied, .notDetermined:
                setStoredEnabled(false)
                await unregisterStoredToken(retryLater: true)
            }
        }
    }

    /// The token the system gave, from the app delegate: registers it with the current sidecar.
    public func didRegister(deviceToken: Data) async {
        let token = DeviceToken.hex(deviceToken)
        await serially { [self] in
            guard state.isEnabled, let sidecarURL = currentSidecarURL() else { return }
            guard let client = makeClient(sidecarURL) else {
                problem = "The API key is missing: this device cannot be registered with the sidecar."
                return
            }
            if state.token != nil, state.token != token || state.sidecarURL != sidecarURL.absoluteString {
                await unregisterStoredToken(retryLater: false)
            }
            do {
                try await client.registerDevice(token: token, platform: platform, environment: environment)
                state.token = token
                state.sidecarURL = sidecarURL.absoluteString
                storage.save(state)
                problem = nil
            } catch is CancellationError {
                return
            } catch {
                problem = DeviceError.from(error).errorDescription
            }
        }
    }

    /// The system could not give a token, from the app delegate (no push entitlement, no network).
    public func didFailToRegister(_ error: any Error) {
        problem = "This device could not get a notification token: \(error.localizedDescription)"
    }

    // MARK: - Steps

    private func enable() async {
        setStoredEnabled(true)
        let allowed = switch await authorizer.authorization() {
        case .authorized: true
        case .notDetermined: await authorizer.requestAuthorization()
        case .denied: false
        }
        guard allowed else {
            setStoredEnabled(false)
            problem = "Notifications are turned off for Hermes in the system settings."
            return
        }
        guard currentSidecarURL() != nil else {
            problem = "Notifications need a sidecar."
            return
        }
        registrar.registerForRemoteNotifications()
    }

    /// Removes the stored token from the sidecar it was registered with. When that fails, `retryLater` keeps
    /// it for the next `refresh()`; otherwise it is forgotten. A sidecar without push configuration, or that
    /// refuses the token, cannot be holding it: it is forgotten too.
    private func unregisterStoredToken(retryLater: Bool) async {
        guard let token = state.token else { return }
        if let sidecarURL = state.sidecarURL.flatMap(URL.init(string:)), let client = makeClient(sidecarURL) {
            do {
                try await client.unregisterDevice(token: token)
            } catch DeviceError.pushNotConfigured, DeviceError.invalidDeviceToken {
                // Forgotten below.
            } catch {
                if retryLater {
                    problem = "This device could not be removed from the sidecar, it will be tried again. "
                        + (DeviceError.from(error).errorDescription ?? "")
                    return
                }
            }
        }
        state.token = nil
        state.sidecarURL = nil
        storage.save(state)
    }

    private func setStoredEnabled(_ enabled: Bool) {
        isEnabled = enabled
        state.isEnabled = enabled
        storage.save(state)
    }

    private func serially(_ operation: @escaping @MainActor @Sendable () async -> Void) async {
        let previous = tail
        let task = Task { @MainActor [weak self] in
            await previous?.value
            self?.isUpdating = true
            await operation()
            self?.isUpdating = false
        }
        tail = task
        await task.value
    }
}
