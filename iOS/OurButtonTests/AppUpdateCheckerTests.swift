import XCTest
@testable import OurButton

final class AppUpdateCheckerTests: XCTestCase {
    func testReportsLatestWhenStoreVersionIsNotNewer() async throws {
        let checker = AppUpdateChecker(session: makeSession(version: "1.2.0"))

        let result = try await checker.check(bundleID: "com.armsone.button", currentVersion: "1.2.0")

        XCTAssertEqual(result, .latest)
    }

    func testReportsAvailableVersionWithStoreDestination() async throws {
        let checker = AppUpdateChecker(session: makeSession(version: "1.10.0"))

        let result = try await checker.check(bundleID: "com.armsone.button", currentVersion: "1.9.0")

        XCTAssertEqual(result, .available(
            version: "1.10.0",
            destination: URL(string: "https://apps.apple.com/app/id123")!
        ))
    }

    func testMissingStoreInformationReturnsActionableError() async {
        let checker = AppUpdateChecker(session: makeSession(responseData: Data("{\"results\":[]}".utf8)))

        do {
            _ = try await checker.check(bundleID: "com.armsone.button", currentVersion: "1.0.0")
            XCTFail("버전 정보가 없으면 성공하면 안 됩니다.")
        } catch {
            XCTAssertEqual(
                (error as? LocalizedError)?.errorDescription,
                "App Store 정보를 찾지 못했어요. TestFlight에서 확인하거나 다시 시도해 주세요."
            )
        }
    }

    private func makeSession(version: String) -> URLSession {
        makeSession(responseData: Data("""
        {"results":[{"version":"\(version)","trackViewUrl":"https://apps.apple.com/app/id123"}]}
        """.utf8))
    }

    private func makeSession(responseData: Data) -> URLSession {
        UpdateURLProtocolStub.responseData = responseData
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UpdateURLProtocolStub.self]
        return URLSession(configuration: configuration)
    }
}

private final class UpdateURLProtocolStub: URLProtocol, @unchecked Sendable {
    static var responseData = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.responseData)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
