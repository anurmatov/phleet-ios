import XCTest
@testable import Phleet

final class SpeechTransportTests: XCTestCase {
    func testSessionSpeechIsOptIn() throws {
        let decoder = JSONDecoder()
        let modern = Data(#"{"principalId":"owner","speech":{"stt":true,"tts":false}}"#.utf8)
        let legacy = Data(#"{"principalId":"owner"}"#.utf8)
        XCTAssertEqual(try decoder.decode(SessionResponse.self, from: modern).speech,
                       SessionSpeech(stt: true, tts: false))
        XCTAssertEqual(try decoder.decode(SessionResponse.self, from: legacy).speech, .disabled)
    }

    func testAuthenticatedMultipartAndSynthesisRoutes() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SpeechURLProtocol.self]
        let transport = URLSession(configuration: configuration)
        defer { transport.invalidateAndCancel() }
        let api = URLSessionFleetAPIClient(session: transport, serviceToken: nil)
        let origin = try XCTUnwrap(URL(string: "https://speech.example.invalid"))
        let transcript = try await api.transcribeAudio(
            origin: origin, accessToken: "sample", data: Data("recording".utf8),
            filename: "dictation.m4a", mimeType: "audio/mp4"
        )
        XCTAssertEqual(transcript, "spoken words")

        let response = try await api.synthesizeSpeech(
            origin: origin, accessToken: "sample", text: String(repeating: "a", count: 1999) + "🙂 trailing"
        )
        XCTAssertEqual(response, Data([0x49, 0x44, 0x33]))
    }
}

private final class SpeechURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sample")
        let contentType = request.value(forHTTPHeaderField: "Content-Type") ?? ""
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }

        let mime: String
        let answer: Data
        switch request.url?.path {
        case "/v1/speech/transcribe":
            let prefix = "multipart/form-data; boundary="
            XCTAssertTrue(contentType.hasPrefix(prefix))
            let boundary = String(contentType.dropFirst(prefix.count))
            XCTAssertEqual(String(decoding: body, as: UTF8.self),
                "--\(boundary)\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"dictation.m4a\"\r\n"
                + "Content-Type: audio/mp4\r\n\r\nrecording\r\n--\(boundary)--\r\n")
            mime = "application/json"
            answer = Data(#"{"protocol":"fleet.conversation.v1","text":"spoken words"}"#.utf8)
        case "/v1/speech/synthesize":
            XCTAssertEqual(contentType, "application/json")
            let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: String]
            XCTAssertEqual(object, ["text": String(repeating: "a", count: 1999)])
            mime = "audio/mpeg"
            answer = Data([0x49, 0x44, 0x33])
        default:
            XCTFail("Unexpected path")
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": mime])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer)
        client?.urlProtocolDidFinishLoading(self)
    }
}
