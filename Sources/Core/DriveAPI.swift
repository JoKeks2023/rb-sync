import Foundation

public enum Drive: String, Codable, CaseIterable {
    case google = "Google Drive"
    case microsoft = "OneDrive"

    var tokenURL: String {
        self == .google ? "https://oauth2.googleapis.com/token" : "https://login.microsoftonline.com/common/oauth2/v2.0/token"
    }
}

struct Response {
    let code: Int
    let data: Data
    let location: URL?
    init(_ code: Int, _ data: Data = Data(), location: URL? = nil) {
        self.code = code
        self.data = data
        self.location = location
    }

    func object() throws -> [String: Any] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure("Invalid provider response.")
        }
        return json
    }

    func requireSuccess() throws {
        switch code {
        case 200...299: return
        case 401, 403: throw Failure("Cloud access denied. Sign in again and check permissions.")
        case 409, 412: throw Failure("Another publication won. Check Status before retrying.", 4)
        case 429: throw Failure("Provider rate limit reached. Retry later.")
        case 507: throw Failure("Cloud storage full.", 5)
        default: throw Failure("Cloud request failed (HTTP " + String(code) + ").")
        }
    }
}

// Redirects from Graph carry pre-authorized URLs. Never forward the bearer token.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum HTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 300
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private final class Box: @unchecked Sendable { var response: Response? }

    static func send(_ request: URLRequest) throws -> Response {
        guard !Thread.isMainThread, request.url?.scheme == "https" else { throw Failure("Unsafe cloud request.") }
        let box = Box(), done = DispatchSemaphore(value: 0)
        session.dataTask(with: request) { data, response, error in
            defer { done.signal() }
            if error == nil, let response = response as? HTTPURLResponse {
                box.response = Response(response.statusCode, data ?? Data(),
                    location: response.value(forHTTPHeaderField: "Location").flatMap(URL.init(string:)))
            }
        }.resume()
        done.wait()
        guard let response = box.response else { throw Failure("Cloud connection interrupted. Check Status before retrying.") }
        return response
    }
}

final class DriveAPI: ObjectStore {
    let drive: Drive
    let token: () throws -> String
    var send: (URLRequest) throws -> Response = HTTP.send
    private let google = "https://www.googleapis.com/drive/v3/files"
    private let graph = "https://graph.microsoft.com/v1.0/me/drive/special/approot:/"
    private var ids = [String]()

    init(_ drive: Drive, token: @escaping () throws -> String) {
        self.drive = drive
        self.token = token
    }

    private func request(_ url: String, method: String = "GET", data: Data? = nil,
                         type: String = "application/json") throws -> Response {
        guard let target = URL(string: url), ["www.googleapis.com", "graph.microsoft.com"].contains(target.host) else {
            throw Failure("Invalid provider endpoint.")
        }
        var req = URLRequest(url: target)
        req.httpMethod = method
        req.setValue("Bearer " + (try token()), forHTTPHeaderField: "Authorization")
        if let data = data {
            req.httpBody = data
            req.setValue(type, forHTTPHeaderField: "Content-Type")
        }
        return try send(req)
    }

    func allocate() throws -> String {
        if drive == .microsoft { return UUID().uuidString }
        if ids.isEmpty {
            let response = try request(google + "/generateIds?count=32&space=appDataFolder")
            try response.requireSuccess()
            ids = try response.object()["ids"] as? [String] ?? []
        }
        guard let key = ids.popLast(), validKey(key) else { throw Failure("Cannot reserve cloud ID.") }
        return key
    }

    func read(_ key: String) throws -> Data? {
        guard validKey(key) else { throw Failure("Invalid cloud ID.") }
        let path = drive == .google ? google + "/" + key + "?alt=media" : graph + key + ".bin:/content"
        var response = try request(path)
        if response.code == 404 { return nil }
        if drive == .microsoft, response.code == 302, let location = response.location, location.scheme == "https" {
            response = try send(URLRequest(url: location))
        }
        try response.requireSuccess()
        return response.data
    }

    func create(_ key: String, data: Data) throws {
        guard validKey(key), !data.isEmpty else { throw Failure("Invalid upload.") }
        if drive == .google {
            let boundary = UUID().uuidString
            let meta: [String: Any] = ["id": key, "name": key + ".bin", "parents": ["appDataFolder"]]
            var body = Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
            body.append(try JSONSerialization.data(withJSONObject: meta))
            body.append(Data("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
            body.append(data)
            body.append(Data("\r\n--\(boundary)--\r\n".utf8))
            let response = try request("https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart",
                                       method: "POST", data: body, type: "multipart/related; boundary=" + boundary)
            try response.requireSuccess()
            guard try response.object()["id"] as? String == key else { throw Failure("Unexpected Google file ID.") }
        } else {
            let info = ["item": ["@microsoft.graph.conflictBehavior": "fail", "name": key + ".bin"]]
            let session = try request(graph + key + ".bin:/createUploadSession", method: "POST",
                                      data: JSONSerialization.data(withJSONObject: info))
            try session.requireSuccess()
            guard let raw = try session.object()["uploadUrl"] as? String,
                  let url = URL(string: raw), url.scheme == "https" else { throw Failure("Invalid upload session.") }
            var req = URLRequest(url: url)
            req.httpMethod = "PUT"
            req.httpBody = data
            req.setValue("bytes 0-\(data.count - 1)/\(data.count)", forHTTPHeaderField: "Content-Range")
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let response = try send(req)
            try response.requireSuccess()
            guard response.code == 201, try response.object()["name"] as? String == key + ".bin" else {
                throw Failure("Cloud creation unconfirmed. Check Status.")
            }
        }
    }
}
