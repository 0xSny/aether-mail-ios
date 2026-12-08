import Foundation

@MainActor
final class JMAPEventSource {
    private var listenTask: Task<Void, Never>?
    private let redirectDelegate = SameHostAuthRedirectDelegate()

    func start(
        eventSourceTemplate: String,
        authHeaderProvider: @escaping @Sendable () async -> String?,
        onStateChange: @escaping @MainActor () -> Void,
        onConnectionChanged: @escaping @MainActor (Bool) -> Void
    ) {
        stop()

        let resolvedURLString = eventSourceTemplate
            .replacingOccurrences(of: "{types}", with: "Email,Mailbox")
            .replacingOccurrences(of: "{closeafter}", with: "no")
            .replacingOccurrences(of: "{ping}", with: "45")

        guard let url = URL(string: resolvedURLString) else {
            onConnectionChanged(false)
            return
        }

        let delegate = self.redirectDelegate
        listenTask = Task {
            var backoffSeconds: Double = 3
            while !Task.isCancelled {
                guard let header = await authHeaderProvider() else {
                    onConnectionChanged(false)
                    try? await Task.sleep(for: .seconds(5))
                    continue
                }

                var request = URLRequest(url: url)
                request.httpMethod = "GET"
                request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                request.setValue(header, forHTTPHeaderField: "Authorization")
                request.timeoutInterval = 300

                let config = URLSessionConfiguration.default
                config.timeoutIntervalForRequest = 300
                config.timeoutIntervalForResource = 3600
                let urlSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)

                do {
                    let (bytes, response) = try await urlSession.bytes(for: request)
                    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                        onConnectionChanged(false)
                        urlSession.invalidateAndCancel()
                        try? await Task.sleep(for: .seconds(backoffSeconds))
                        backoffSeconds = min(30, backoffSeconds * 2)
                        continue
                    }

                    onConnectionChanged(true)
                    backoffSeconds = 3
                    var currentEvent = ""

                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        if line.hasPrefix("event:") {
                            currentEvent = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            if currentEvent == "state" {
                                onStateChange()
                            }
                        } else if line.isEmpty {
                            currentEvent = ""
                        }
                    }
                    onConnectionChanged(false)
                } catch {
                    onConnectionChanged(false)
                }

                urlSession.invalidateAndCancel()
                if Task.isCancelled { break }
                try? await Task.sleep(for: .seconds(backoffSeconds))
                backoffSeconds = min(30, backoffSeconds * 2)
            }
        }
    }

    func stop() {
        listenTask?.cancel()
        listenTask = nil
    }
}
