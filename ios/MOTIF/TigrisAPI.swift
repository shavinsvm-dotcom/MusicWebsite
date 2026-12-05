import Foundation

/// Tigris object storage. The app only uses it as a cache for streamed audio:
/// there is no cloud copy of the library anymore.
enum TigrisAPI {
    static let baseURL = URL(string: "https://site-6ac7ea8ef8c0420ba8de8cc93361c186.freebuff.page")!

    enum APIError: LocalizedError {
        case invalidResponse
        case server(Int)

        var errorDescription: String? {
            switch self {
            case .invalidResponse:
                return "The audio cache returned an unreadable response."
            case .server(let status):
                return "The audio cache is unavailable right now (HTTP \(status))."
            }
        }
    }

    static func uploadAudio(fileURL: URL, key: String, contentType: String) async throws -> URL {
        guard let url = audioURL(key: key) else { throw APIError.invalidResponse }

        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.timeoutInterval = 300
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")

        let (_, response) = try await URLSession.shared.upload(for: request, fromFile: fileURL)
        try validate(response)
        return url
    }

    static func audioURL(key: String) -> URL? {
        guard var components = URLComponents(
            string: baseURL.absoluteString + "/api/tigris/audio"
        ) else { return nil }
        components.queryItems = [URLQueryItem(name: "key", value: key)]
        return components.url
    }

    private static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.server(http.statusCode)
        }
    }
}
