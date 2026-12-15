import Foundation

public struct MobileSummaryClientConfig: Equatable, Sendable {
    public let baseURL: URL
    public let bearerToken: String?
    public let period: String
    public let offset: Int
    public var includeAPIValue = false
    public let usesClientStatistics: Bool
    public let timezone: String?

    public init(
        baseURL: URL, bearerToken: String?, period: String, offset: Int = 0,
        usesClientStatistics: Bool = false, timezone: String? = nil
    ) {
        self.baseURL = baseURL
        self.bearerToken = bearerToken
        self.period = period
        self.offset = offset
        self.usesClientStatistics = usesClientStatistics
        self.timezone = timezone
    }
}

public enum MobileSummaryClientError: Error, Equatable {
    case invalidURL
    case invalidResponse
    case statusCode(Int)
}

public protocol MobileSummaryTransport {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

extension URLSession: MobileSummaryTransport {}

public struct MobileSummaryClient {
    private let config: MobileSummaryClientConfig
    private let transport: MobileSummaryTransport
    private let decoder: JSONDecoder
    private let retryAttempts: Int

    public init(
        config: MobileSummaryClientConfig,
        transport: MobileSummaryTransport = URLSession.shared,
        decoder: JSONDecoder = JSONDecoder(),
        retryAttempts: Int = 3
    ) {
        self.config = config
        self.transport = transport
        self.decoder = decoder
        self.retryAttempts = max(1, retryAttempts)
    }

    public func load() async throws -> MobileSummary {
        var lastURLError: URLError?
        for _ in 0..<retryAttempts {
            do {
                return try await loadOnce()
            } catch let error as URLError {
                lastURLError = error
            }
        }
        if let lastURLError {
            throw lastURLError
        }
        throw MobileSummaryClientError.invalidResponse
    }

    public func loadPlanValue() async throws -> PlanValueResponse {
        var request = authorizedRequest(config.baseURL.appendingPathComponent("api/plan-value").appending(queryItems: [URLQueryItem(name: "include", value: "agy")]))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        return try await fetch(request, as: PlanValueResponse.self)
    }

    private func loadOnce() async throws -> MobileSummary {
        try await fetch(makeRequest(), as: MobileSummary.self)
    }

    private func fetch<T: Decodable>(_ request: URLRequest, as type: T.Type) async throws -> T {
        let (data, response) = try await transport.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw MobileSummaryClientError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw MobileSummaryClientError.statusCode(httpResponse.statusCode)
        }
        return try decoder.decode(type, from: data)
    }

    private func makeRequest() throws -> URLRequest {
        let endpoint = config.baseURL.appendingPathComponent("api/mobile/summary")
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw MobileSummaryClientError.invalidURL
        }
        var query = [URLQueryItem(name: "period", value: config.period), URLQueryItem(name: "offset", value: String(config.offset))]
        if config.usesClientStatistics {
            query.append(URLQueryItem(name: "statistics", value: "client"))
            if config.period == "today", config.offset == 0, let timezone = config.timezone {
                query.append(URLQueryItem(name: "timezone", value: timezone))
            }
        }
        if config.includeAPIValue { query.append(URLQueryItem(name: "value", value: "usd")) }
        components.queryItems = query
        guard let url = components.url else {
            throw MobileSummaryClientError.invalidURL
        }

        return authorizedRequest(url)
    }

    private func authorizedRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = config.bearerToken, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }
}
