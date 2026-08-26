import Foundation

enum AppUpdateAvailability: Equatable {
    case latest
    case available(version: String, destination: URL)
}

enum AppUpdateCheckError: Error, LocalizedError {
    case missingAppInformation
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .missingAppInformation:
            return "App Store 정보를 찾지 못했어요. TestFlight에서 확인하거나 다시 시도해 주세요."
        case .invalidResponse:
            return "버전 정보를 확인하지 못했어요. 연결을 확인하고 다시 시도해 주세요."
        }
    }
}

struct AppUpdateChecker {
    private struct LookupResponse: Decodable {
        struct Result: Decodable {
            let version: String
            let trackViewUrl: URL?
        }

        let results: [Result]
    }

    var session: URLSession = .shared

    func check(bundleID: String, currentVersion: String) async throws -> AppUpdateAvailability {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")
        components?.queryItems = [
            URLQueryItem(name: "bundleId", value: bundleID),
            URLQueryItem(name: "country", value: "kr")
        ]
        guard let url = components?.url else { throw AppUpdateCheckError.invalidResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            throw AppUpdateCheckError.invalidResponse
        }
        guard let result = try JSONDecoder().decode(LookupResponse.self, from: data).results.first else {
            throw AppUpdateCheckError.missingAppInformation
        }
        guard result.version.compare(currentVersion, options: .numeric) == .orderedDescending else {
            return .latest
        }
        let destination = result.trackViewUrl ?? URL(string: "itms-beta://")!
        return .available(version: result.version, destination: destination)
    }
}
