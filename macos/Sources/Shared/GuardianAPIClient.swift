import Foundation

public enum GuardianAPIError: Error, LocalizedError {
    case tokenRequestFailed(status: Int)
    case invalidTokenResponse
    case requestFailed(status: Int, body: String)
    case transport(Error)

    public var errorDescription: String? {
        switch self {
        case .tokenRequestFailed(let status): "Entra token request failed with status \(status)"
        case .invalidTokenResponse: "Entra token response was missing an access token"
        case .requestFailed(let status, let body): "App Guardian API request failed with status \(status): \(body)"
        case .transport(let error): error.localizedDescription
        }
    }
}

/// Thin, domain-agnostic HTTPS client for the App Guardian API: acquires an OAuth2 client-credentials
/// token for the device's Entra app registration, caches it in memory only, and sends typed JSON
/// requests. It has no knowledge of inventory or update-eligibility types — those are supplied by
/// the caller — so this target has no dependency on GuardianInventory.
public actor GuardianAPIClient {
    private let configuration: DeviceCredentialConfiguration
    private let urlSession: URLSession
    private var cachedToken: (value: String, expiresAt: Date)?

    public init(configuration: DeviceCredentialConfiguration, urlSession: URLSession = .shared) {
        self.configuration = configuration
        self.urlSession = urlSession
    }

    private struct EmptyBody: Encodable {}

    public func send<Response: Decodable>(method: String, path: String, as responseType: Response.Type) async throws -> Response {
        try await send(method: method, path: path, body: Optional<EmptyBody>.none, as: responseType)
    }

    public func send<Request: Encodable, Response: Decodable>(
        method: String,
        path: String,
        body: Request? = nil,
        as responseType: Response.Type
    ) async throws -> Response {
        let token = try await accessToken()
        var request = URLRequest(url: configuration.apiBaseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            request.httpBody = try encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await urlSession.data(for: request)
        } catch {
            throw GuardianAPIError.transport(error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw GuardianAPIError.requestFailed(status: -1, body: "No HTTP response")
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw GuardianAPIError.requestFailed(status: httpResponse.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Response.self, from: data)
    }

    private func accessToken() async throws -> String {
        if let cachedToken, cachedToken.expiresAt > Date() {
            return cachedToken.value
        }

        var request = URLRequest(url: URL(string: "https://login.microsoftonline.com/\(configuration.tenantId)/oauth2/v2.0/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let parameters = [
            "grant_type": "client_credentials",
            "client_id": configuration.clientId,
            "client_secret": configuration.clientSecret,
            "scope": "\(configuration.apiAudience)/.default",
        ]
        request.httpBody = parameters
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? "")" }
            .joined(separator: "&")
            .data(using: .utf8)

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await urlSession.data(for: request)
        } catch {
            throw GuardianAPIError.transport(error)
        }
        guard let httpResponse = response as? HTTPURLResponse, (200..<300).contains(httpResponse.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw GuardianAPIError.tokenRequestFailed(status: status)
        }

        struct TokenResponse: Decodable { let access_token: String; let expires_in: Int }
        guard let token = try? JSONDecoder().decode(TokenResponse.self, from: data) else {
            throw GuardianAPIError.invalidTokenResponse
        }

        // Refresh a little before actual expiry so a request never races an expiring token.
        let expiresAt = Date().addingTimeInterval(TimeInterval(max(0, token.expires_in - 60)))
        cachedToken = (token.access_token, expiresAt)
        return token.access_token
    }
}

private extension CharacterSet {
    static let urlQueryValueAllowed: CharacterSet = {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return allowed
    }()
}
