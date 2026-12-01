import Foundation

/// The platform of a device registered for push notifications on the sidecar.
public enum DevicePlatform: String, Sendable, Equatable, Codable {
    case ios
    case macos
}

/// Which APNs server the sidecar sends a device's notifications to. A build run from Xcode gets `sandbox`
/// tokens, an ad hoc or App Store build `production` ones; a token sent to the wrong one is rejected.
public enum PushEnvironment: String, Sendable, Equatable, Codable {
    case sandbox
    case production
}

/// Why a device request failed. The sidecar answers `{"error": {"code", "message"}}`; the codes the app
/// handles get their own case, every other failure is a `HermesAPIError`.
public enum DeviceError: Error, Sendable, Equatable {
    /// `503 push_not_configured`: the sidecar has no APNs configuration (its `APNS_*` variables are unset).
    case pushNotConfigured
    /// `422 invalid_device_token`: the token is not 16 to 400 hex characters.
    case invalidDeviceToken
    /// `400`, `415` or `422 invalid_body`: the sidecar refused the body. Carries its explanation.
    case invalidBody(String)
    /// Any other failure: network, key, server error, unexpected response.
    case api(HermesAPIError)

    /// Maps an error response of the sidecar: its code when the app knows it, else its status.
    static func from(status: Int, body: Data) -> DeviceError {
        let detail = SidecarErrorBody.detail(in: body)
        switch (status, detail?.code) {
        case (503, "push_not_configured"):
            return .pushNotConfigured
        case (422, "invalid_device_token"):
            return .invalidDeviceToken
        case (400, "invalid_body"), (415, "invalid_body"), (422, "invalid_body"):
            return .invalidBody(detail?.message ?? "")
        default:
            return .api(HermesAPIError.from(status: status) ?? .invalidResponse)
        }
    }

    /// Maps any error thrown by a device request: a `DeviceError` stays as is, anything else becomes `.api`.
    public static func from(_ error: any Error) -> DeviceError {
        if let error = error as? DeviceError {
            return error
        }
        return .api(HermesAPIError.from(error))
    }
}

extension DeviceError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .pushNotConfigured:
            "The sidecar cannot send notifications: its APNS_* variables are not set."
        case .invalidDeviceToken:
            "The sidecar refused this device's notification token."
        case .invalidBody(let reason):
            reason.isEmpty
                ? "The sidecar refused the registration." : "The sidecar refused the registration: \(reason)."
        case .api(.notFound):
            "The sidecar does not know devices (404). Update hermes-sidecar or check its location."
        case .api(let error):
            error.errorDescription
        }
    }
}
