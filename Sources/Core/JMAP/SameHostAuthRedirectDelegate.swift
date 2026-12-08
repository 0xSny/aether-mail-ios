import Foundation

final class SameHostAuthRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var redirected = request
        if let originalURL = task.originalRequest?.url,
           let targetURL = request.url,
           originalURL.host?.lowercased() == targetURL.host?.lowercased(),
           targetURL.scheme?.lowercased() == "https",
           let authHeader = task.originalRequest?.value(forHTTPHeaderField: "Authorization"),
           redirected.value(forHTTPHeaderField: "Authorization") == nil {
            redirected.setValue(authHeader, forHTTPHeaderField: "Authorization")
        }
        completionHandler(redirected)
    }
}
