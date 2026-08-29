import XCTest
@testable import OurButton

final class BackendClientNotificationMuteTests: XCTestCase {
    func testMuteRequestUsesMinimalIdempotentDevicePayload() async throws {
        let space = FamilySpace(name: "우리 집")
        let deviceID = UUID()
        let session = makeSession { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/devices")
            let body = try Self.requestBodyData(request)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(UUID(uuidString: try XCTUnwrap(json["spaceID"] as? String)), space.id)
            XCTAssertEqual(json["secret"] as? String, space.secret)
            XCTAssertEqual(UUID(uuidString: try XCTUnwrap(json["deviceID"] as? String)), deviceID)
            XCTAssertEqual(json["notificationsMuted"] as? Bool, true)
            XCTAssertNil(json["token"])
            return (HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 204,
                httpVersion: nil,
                headerFields: nil
            )!, Data())
        }

        try await HTTPBackendClient(
            configuration: BackendConfiguration(baseURL: URL(string: "https://button.test")),
            session: session
        ).setNotificationsMuted(true, space: space, deviceID: deviceID)
    }

    func testMemberDirectoryDecodesExactMuteStatus() async throws {
        let space = FamilySpace(name: "우리 집")
        let deviceID = UUID()
        let response = try JSONSerialization.data(withJSONObject: [
            "members": [[
                "deviceID": deviceID.uuidString,
                "name": "첫째",
                "role": "child",
                "notificationsMuted": true
            ]]
        ])
        let session = makeSession { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Space-Secret"), space.secret)
            return (HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!, response)
        }

        let members = try await HTTPBackendClient(
            configuration: BackendConfiguration(baseURL: URL(string: "https://button.test")),
            session: session
        ).fetchMembers(space: space)

        XCTAssertEqual(members.count, 1)
        XCTAssertEqual(members.first?.deviceID, deviceID)
        XCTAssertEqual(members.first?.notificationsMuted, true)
    }

    func testInboxFetchUsesOpaqueCursorAndValidatesEvents() async throws {
        let space = FamilySpace(name: "우리 집")
        let deviceID = UUID()
        let event = CallEvent(
            kind: .voiceMessage,
            spaceID: space.id,
            senderName: "대표 아이폰",
            senderRole: .general,
            targetID: deviceID,
            sentAt: Date(timeIntervalSince1970: 1_720_000_000),
            voiceData: Data([1, 2, 3])
        )
        let eventJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: CallEventCoder.encode(event)) as? [String: Any]
        )
        let response = try JSONSerialization.data(withJSONObject: [
            "events": [eventJSON],
            "cursor": "1720000000:\(event.id.uuidString)",
            "hasMore": true
        ])
        let opaqueCursor = "1719999999:이전+event/id"
        let session = makeSession { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/v1/spaces/\(space.id.uuidString)/events")
            let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
            XCTAssertEqual(components.queryItems?.first(where: { $0.name == "deviceID" })?.value, deviceID.uuidString)
            XCTAssertEqual(components.queryItems?.first(where: { $0.name == "cursor" })?.value, opaqueCursor)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Space-Secret"), space.secret)
            return (HTTPURLResponse(
                url: try XCTUnwrap(request.url), statusCode: 200,
                httpVersion: nil, headerFields: nil
            )!, response)
        }

        let page = try await HTTPBackendClient(
            configuration: BackendConfiguration(baseURL: URL(string: "https://button.test")),
            session: session
        ).fetchEvents(space: space, deviceID: deviceID, cursor: opaqueCursor)

        XCTAssertEqual(page.events, [event])
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.cursor, "1720000000:\(event.id.uuidString)")
    }

    func testInboxAcknowledgementIsDeviceScopedAndIdempotent() async throws {
        let space = FamilySpace(name: "우리 집")
        let deviceID = UUID()
        let eventID = UUID()
        let session = makeSession { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(
                request.url?.path,
                "/v1/spaces/\(space.id.uuidString)/events/\(eventID.uuidString)/ack"
            )
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Space-Secret"), space.secret)
            let body = try Self.requestBodyData(request)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(UUID(uuidString: try XCTUnwrap(json["deviceID"] as? String)), deviceID)
            return (HTTPURLResponse(
                url: try XCTUnwrap(request.url), statusCode: 200,
                httpVersion: nil, headerFields: nil
            )!, Data(#"{"acknowledged":true,"duplicate":true}"#.utf8))
        }

        try await HTTPBackendClient(
            configuration: BackendConfiguration(baseURL: URL(string: "https://button.test")),
            session: session
        ).acknowledgeEvent(id: eventID, space: space, deviceID: deviceID)
    }

    private func makeSession(
        handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    ) -> URLSession {
        URLProtocolStub.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        return URLSession(configuration: configuration)
    }

    private static func requestBodyData(_ request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var body = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw try XCTUnwrap(stream.streamError) }
            if count == 0 { break }
            body.append(buffer, count: count)
        }
        return body
    }
}

private final class URLProtocolStub: URLProtocol, @unchecked Sendable {
    static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let handler = try XCTUnwrap(Self.handler)
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
