import Foundation

/// Decides from one HTTP request to a service's `port` or `url` whether it is serving yet.
public enum Readiness {
    /// Any HTTP response means the server is up, including 404 or 500 (the app answered).
    /// 502, 503 and 504 are what proxies and dev servers send while the app behind them is still starting.
    public static func isReady(statusCode: Int) -> Bool {
        ![502, 503, 504].contains(statusCode)
    }

    /// Nothing listening yet, or no answer in time: keep waiting. Any other failure means something accepted
    /// the connection (a non-HTTP service such as Redis, or HTTPS with a self-signed certificate), so it is up.
    public static func isReady(error: URLError.Code) -> Bool {
        switch error {
        case .cannotConnectToHost, .timedOut, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet:
            return false
        default:
            return true
        }
    }
}
