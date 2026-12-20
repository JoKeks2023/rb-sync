import Foundation
import Security
import Network
import AppKit
import CryptoKit

private struct Credentials: Codable {
    let client: String
    let secret: String
    let refresh: String
}

private func encoded(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

private func form(_ fields: [String: String]) -> String {
    fields.map { key, value in
        key + "=" + (value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
    }.joined(separator: "&")
}

// One loopback listener per user-initiated login. All mutable callback state
// is confined to its serial queue. Only a matching state can finish the flow.
private final class Callback {
    let queue = DispatchQueue(label: "com.jokeks2023.rbsync.oauth")
    let ready = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    let state = UUID().uuidString
    var code: String?
    var finished = false

    func authorize(_ drive: Drive, client: String, verifier: String) throws -> (String, String) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        defer { listener.cancel() }
        listener.stateUpdateHandler = { [weak self] value in
            switch value {
            case .ready, .failed: self?.ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self = self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            self.receive(connection, Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 10) == .success, let port = listener.port else {
            throw Failure("Cannot open local sign-in callback.")
        }
        let host = drive == .google ? "127.0.0.1" : "localhost"
        let redirect = "http://" + host + ":" + String(port.rawValue) + "/"
        let endpoint = drive == .google ? "https://accounts.google.com/o/oauth2/v2/auth" :
            "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"
        var fields = ["client_id": client, "redirect_uri": redirect, "response_type": "code",
                      "state": state, "code_challenge_method": "S256",
                      "code_challenge": encoded(Data(SHA256.hash(data: Data(verifier.utf8)))),
                      "scope": drive == .google ? "https://www.googleapis.com/auth/drive.appdata" : "offline_access Files.ReadWrite.AppFolder"]
        if drive == .google { fields["access_type"] = "offline"; fields["prompt"] = "consent" }
        guard let url = URL(string: endpoint + "?" + form(fields)) else { throw Failure("Invalid login URL.") }
        DispatchQueue.main.async { NSWorkspace.shared.open(url) }
        guard done.wait(timeout: .now() + 180) == .success, let value = queue.sync(execute: { code }) else {
            throw Failure("Cloud sign-in cancelled or timed out.")
        }
        return (value, redirect)
    }

    private func receive(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, end, error in
            guard let self = self, let data = data, error == nil, !self.finished,
                  buffer.count + data.count <= 16384 else { connection.cancel(); return }
            let bytes = buffer + data
            let line = String(decoding: bytes, as: UTF8.self)
            guard line.contains("\r\n") else {
                if end { connection.cancel() } else { self.receive(connection, bytes) }
                return
            }
            let parts = line.split(separator: " ")
            guard parts.count >= 3, parts[0] == "GET", parts[1].hasPrefix("/?"),
                  let items = URLComponents(string: String(parts[1]))?.queryItems,
                  items.first(where: { $0.name == "state" })?.value == self.state else {
                connection.cancel()
                return
            }
            self.finished = true
            self.code = items.first(where: { $0.name == "code" })?.value
            let message = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nConnection: close\r\n\r\nReturn to RB Sync."
            connection.send(content: Data(message.utf8), completion: .contentProcessed { _ in connection.cancel() })
            self.done.signal()
        }
    }
}

public struct CloudAccount: Codable {
    public let drive: Drive
    public let root: String
    private let account: UUID

    public var directory: String {
        let id = Data(SHA256.hash(data: Data((drive.rawValue + root).utf8)))
        return "Cloud-" + encoded(id)
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.jokeks2023.rbsync.oauth",
         kSecAttrAccount as String: account.uuidString]
    }

    private func store(_ credentials: Credentials) throws {
        let data = try JSONEncoder().encode(credentials)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure("Cannot save sign-in to Keychain.") }
    }

    public func forget() { SecItemDelete(query as CFDictionary) }

    private static func exchange(_ drive: Drive, _ fields: [String: String]) throws -> [String: Any] {
        guard let endpoint = URL(string: drive.tokenURL) else { throw Failure("Invalid token endpoint.") }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form(fields).utf8)
        let response = try HTTP.send(request)
        guard response.code == 200 else { throw Failure("Sign-in failed. Check OAuth settings or reconnect the account.") }
        return try response.object()
    }

    public static func connect(_ drive: Drive, client: String, secret: String, code: String) throws -> CloudAccount {
        guard !client.isEmpty, code.isEmpty || validKey(code) else { throw Failure("Check client ID and pairing code.") }
        let verifier = UUID().uuidString + UUID().uuidString
        let (auth, redirect) = try Callback().authorize(drive, client: client, verifier: verifier)
        var fields = ["client_id": client, "code": auth, "code_verifier": verifier,
                      "grant_type": "authorization_code", "redirect_uri": redirect]
        let clientSecret = drive == .google ? secret : ""
        if !clientSecret.isEmpty { fields["client_secret"] = clientSecret }
        let result = try exchange(drive, fields)
        guard let access = result["access_token"] as? String, let refresh = result["refresh_token"] as? String else {
            throw Failure("Offline access required. Grant consent again.")
        }
        let api = DriveAPI(drive) { access }
        let root = try code.isEmpty ? CloudStorage.initialize(api) : code
        guard try CloudStorage.validRoot(api, root) else { throw Failure("Check pairing code and account.") }
        let account = CloudAccount(drive: drive, root: root, account: UUID())
        try account.store(Credentials(client: client, secret: clientSecret, refresh: refresh))
        return account
    }

    public func provider() -> CloudStorage {
        var access = ""
        var expiry = Date.distantPast
        let api = DriveAPI(drive) {
            if expiry > Date() { return access }
            var lookup = query
            lookup[kSecReturnData as String] = true
            var result: CFTypeRef?
            guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
                  let data = result as? Data else { throw Failure("Unlock Keychain or sign in again.") }
            let creds = try JSONDecoder().decode(Credentials.self, from: data)
            var fields = ["grant_type": "refresh_token", "client_id": creds.client, "refresh_token": creds.refresh]
            if !creds.secret.isEmpty { fields["client_secret"] = creds.secret }
            let response = try Self.exchange(drive, fields)
            guard let bearer = response["access_token"] as? String else { throw Failure("Sign in again.") }
            if let refresh = response["refresh_token"] as? String {
                try store(Credentials(client: creds.client, secret: creds.secret, refresh: refresh))
            }
            access = bearer
            expiry = Date().addingTimeInterval((response["expires_in"] as? Double ?? 3600) - 90)
            return bearer
        }
        return CloudStorage(store: api, root: root)
    }
}
