import Foundation

/// Why a chat stream ended early in a way that a caller following a sidecar turn can recover from.
///
/// `HermesAPIError.from(_:)` maps these back to the error a reader would see without that recovery:
/// `.interrupted` to the transport error it wraps, `.notActive` to `.notFound`.
public enum ChatStreamError: Error, Sendable, Equatable {
    /// The connection dropped or timed out after the server had answered the request with a 2xx status: the
    /// turn was accepted and may go on server side. On iOS this is what a stream gets when the app is
    /// suspended in the background (`URLError.networkConnectionLost`).
    case interrupted(HermesAPIError)
    /// `404` with the code `stream_not_active` from the sidecar's `GET /sessions/{id}/stream`: no turn runs in
    /// the session, because it ended. Not a failure: the stored messages hold the reply.
    case notActive
}

/// The error body of the sidecar: `{"error":{"code":"…","message":"…"}}`.
struct SidecarErrorBody: Decodable {
    struct Detail: Decodable {
        let code: String
        let message: String?
    }

    let error: Detail

    /// The code of an error body, or `nil` when `data` is not one.
    static func code(in data: Data) -> String? {
        detail(in: data)?.code
    }

    /// The code and message of an error body, or `nil` when `data` is not one.
    static func detail(in data: Data) -> Detail? {
        (try? JSONDecoder().decode(SidecarErrorBody.self, from: data))?.error
    }
}
