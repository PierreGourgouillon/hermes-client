import Foundation

#if canImport(OSLog)
    import OSLog
#endif

/// Diagnostic log of chat streams (sending, attaching, failures, app lifecycle), to follow a turn across
/// the app leaving and returning to the foreground. Read it in Console.app with the subsystem `HermesKit`
/// and the category `stream`. Messages carry session ids, event names and error codes only: never the API
/// key, a header, a URL or message text.
public enum StreamDiagnostics {
    #if canImport(OSLog)
        private static let logger = Logger(subsystem: "HermesKit", category: "stream")
    #endif

    public static func log(_ message: String) {
        #if canImport(OSLog)
            logger.notice("\(message, privacy: .public)")
        #endif
    }

    /// A short description of an error for the log: its type and, for a `URLError`, its code.
    public static func describe(_ error: any Error) -> String {
        if let urlError = error as? URLError {
            return "URLError(\(urlError.code.rawValue) \(name(of: urlError.code)))"
        }
        if let apiError = error as? HermesAPIError {
            return "HermesAPIError.\(apiError)"
        }
        return String(describing: type(of: error))
    }

    private static func name(of code: URLError.Code) -> String {
        switch code {
        case .cancelled: "cancelled"
        case .timedOut: "timedOut"
        case .networkConnectionLost: "networkConnectionLost"
        case .notConnectedToInternet: "notConnectedToInternet"
        case .cannotConnectToHost: "cannotConnectToHost"
        case .cannotFindHost: "cannotFindHost"
        case .dnsLookupFailed: "dnsLookupFailed"
        case .secureConnectionFailed: "secureConnectionFailed"
        case .backgroundSessionWasDisconnected: "backgroundSessionWasDisconnected"
        default: "other"
        }
    }
}
