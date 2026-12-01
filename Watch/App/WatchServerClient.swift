import Foundation
import Security

/// Sends one ``WatchAction`` straight to the Baby Buddy server. Returns what reached it, or `nil`
/// when nothing did: then the action goes to the iPhone as it is, and the iPhone sends it.
///
/// Requests are short (10 seconds): a watch that can't reach the server should hand over to the
/// iPhone quickly. Redirects are refused, so the token and custom headers never go to another host.
struct WatchServerClient {
    /// Where a record lives on the server.
    struct Ref: Equatable {
        var path: String
        var id: Int
    }

    private enum Failure: Error {
        /// No answer, or a server error: worth trying again later, or through the iPhone.
        case unreachable
        case notFound
        /// The server refused the request. The iPhone queues it and shows why in Pending Changes.
        case rejected
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    let credentials: WatchCredentials

    /// `target` is where the timer or record the action names lives on the server, if known.
    func deliver(_ action: WatchAction, target: Ref?) async -> WatchDirectResult? {
        do {
            switch action.command {
            case let .logChange(recordID, childID, time, wet, solid):
                let body = WatchAPI.change(childID: childID, time: time, wet: wet, solid: solid)
                let answer = try await send("POST", WatchAPI.changes, body: body)
                return WatchDirectResult(records: [recordID: .init(path: WatchAPI.changes, payload: answer)], complete: true)

            case let .startTimer(timerID, childID, activity, start):
                let body = WatchAPI.timer(childID: childID, activity: activity, start: start)
                let answer = try await send("POST", WatchAPI.timers, body: body)
                return WatchDirectResult(records: [timerID: .init(path: WatchAPI.timers, payload: answer)], complete: true)

            case let .setTimerStart(timerID, start):
                guard let timer = target else { return nil }
                let answer = try await send("PATCH", timer.path, id: timer.id, body: ["start": WatchAPI.iso(start)])
                return WatchDirectResult(records: [timerID: .init(path: timer.path, payload: answer)], complete: true)

            case let .finishTimer(timerID, recordID, record):
                // A timer the server no longer has (another device logged it) is the iPhone's to
                // judge: it parks the record as a likely duplicate.
                guard let timer = target else { return nil }
                try await send("DELETE", timer.path, id: timer.id)
                let (path, body) = WatchAPI.record(record)
                do {
                    let answer = try await send("POST", path, body: body)
                    return WatchDirectResult(records: [recordID: .init(path: path, payload: answer)],
                                             deleted: [timerID], complete: true)
                } catch {
                    // The timer is stopped on the server; the iPhone logs the record.
                    return WatchDirectResult(deleted: [timerID], complete: false)
                }

            case let .logRecord(recordID, record):
                let (path, body) = WatchAPI.record(record)
                let answer = try await send("POST", path, body: body)
                return WatchDirectResult(records: [recordID: .init(path: path, payload: answer)], complete: true)

            case let .setRecordTimes(recordID, start, end):
                guard let record = target else { return nil }
                let answer = try await send("PATCH", record.path, id: record.id, body: WatchAPI.times(start: start, end: end))
                return WatchDirectResult(records: [recordID: .init(path: record.path, payload: answer)], complete: true)

            case let .discardTimer(timerID):
                guard let timer = target else { return nil }
                try await deleteIfThere(timer)
                return WatchDirectResult(deleted: [timerID], complete: true)

            case let .deleteRecord(recordID):
                guard let record = target else { return nil }
                try await deleteIfThere(record)
                return WatchDirectResult(deleted: [recordID], complete: true)
            }
        } catch {
            return nil
        }
    }

    private func deleteIfThere(_ ref: Ref) async throws {
        do {
            try await send("DELETE", ref.path, id: ref.id)
        } catch Failure.notFound {
            // Already gone: what was asked for is true.
        }
    }

    @discardableResult
    private func send(_ method: String, _ path: String, id: Int? = nil, body: [String: Any]? = nil) async throws -> Data {
        let route = id.map { "\(path)/\($0)/" } ?? "\(path)/"
        var request = URLRequest(url: credentials.baseURL.appendingPathComponent("api").appendingPathComponent(route))
        request.httpMethod = method
        for header in credentials.headers { request.setValue(header.value, forHTTPHeaderField: header.name) }
        request.setValue("Token \(credentials.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request, delegate: NoRedirects())
        } catch {
            throw Failure.unreachable
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.unreachable }
        switch http.statusCode {
        case 200...299:
            // Anything but JSON is a gate or a portal answering in the server's place.
            if method != "DELETE", (try? JSONSerialization.jsonObject(with: data)) == nil { throw Failure.unreachable }
            return data
        case 404: throw Failure.notFound
        case 400...499: throw Failure.rejected
        default: throw Failure.unreachable
        }
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

/// The server credentials the iPhone handed over, in this watch's keychain only.
enum WatchKeychain {
    private static let service = "com.kurtisguy.BabyBuddy.watch"
    private static let account = "server-credentials"

    static var credentials: WatchCredentials? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data
        else { return nil }
        return try? WatchCoding.decoder.decode(WatchCredentials.self, from: data)
    }

    /// Store `credentials`, or remove them for `nil` (the iPhone signed out).
    static func save(_ credentials: WatchCredentials?) {
        SecItemDelete(baseQuery as CFDictionary)
        guard let credentials, let data = try? WatchCoding.encoder.encode(credentials) else { return }
        var query = baseQuery
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(query as CFDictionary, nil)
    }

    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}
