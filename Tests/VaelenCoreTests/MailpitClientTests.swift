import XCTest
@testable import VaelenCore

final class MailpitClientTests: XCTestCase {
    func testDecodeListMatchesMailpitPayload() throws {
        let list = try MailpitClient.decodeList(Data(Self.listJSON.utf8))
        XCTAssertEqual(list.total, 1)
        XCTAssertEqual(list.unread, 1)
        XCTAssertEqual(list.messages.count, 1)
        let message = try XCTUnwrap(list.messages.first)
        XCTAssertEqual(message.id, "6vEM9QeOTsNuvG6U9dtn7d")
        XCTAssertFalse(message.isRead)
        XCTAssertEqual(message.from.displayName, "Atlas Orders <orders@atlas.test>")
        XCTAssertEqual(message.to.first?.address, "you@atlas.test")
        XCTAssertEqual(message.subject, "Order #1042 confirmed")
        XCTAssertEqual(message.attachmentCount, 1)
        XCTAssertEqual(message.size, 946)
        XCTAssertNotNil(message.created)
        XCTAssertTrue(message.snippet.hasPrefix("Hi,"))
    }

    func testDecodeDetailMatchesMailpitPayload() throws {
        let detail = try MailpitClient.decodeDetail(Data(Self.detailJSON.utf8))
        XCTAssertEqual(detail.subject, "Order #1042 confirmed")
        XCTAssertTrue(detail.text.contains("Total EUR 54.00."))
        XCTAssertEqual(detail.cc, [])
        XCTAssertEqual(detail.attachments.count, 1)
        XCTAssertEqual(detail.attachments.first?.fileName, "invoice-1042.pdf")
        XCTAssertEqual(detail.attachments.first?.partID, "2")
        XCTAssertEqual(detail.attachments.first?.contentType, "application/pdf")
        XCTAssertEqual(detail.attachments.first?.size, 8)
        XCTAssertNotNil(detail.date)
    }

    func testDecodeListRejectsMalformedPayload() {
        XCTAssertThrowsError(try MailpitClient.decodeList(Data("{\"nope\":true}".utf8))) { error in
            guard let mailpitError = error as? MailpitClientError, case .decoding = mailpitError else {
                return XCTFail("Expected decoding error, got \(error)")
            }
        }
    }

    func testDeleteSendsIDsBodyToMessagesEndpoint() async throws {
        let transport = RecordingTransport(data: Data("ok".utf8), status: 200)
        let client = MailpitClient(baseURL: URL(string: "http://127.0.0.1:18025")!, transport: transport)
        try await client.deleteMessages(ids: ["abc"])
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.url?.path, "/api/v1/messages")
        let body = try XCTUnwrap(request.httpBody)
        XCTAssertEqual(String(decoding: body, as: UTF8.self), "{\"IDs\":[\"abc\"]}")
    }

    func testListMapsHTTPErrorStatus() async {
        let transport = RecordingTransport(data: Data(), status: 503)
        let client = MailpitClient(baseURL: URL(string: "http://127.0.0.1:18025")!, transport: transport)
        do {
            _ = try await client.listMessages()
            XCTFail("Expected httpStatus error")
        } catch let error as MailpitClientError {
            XCTAssertEqual(error, .httpStatus(503))
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }

    func testAttachmentDataUsesPartEndpoint() async throws {
        let transport = RecordingTransport(data: Data("PDFBYTES".utf8), status: 200)
        let client = MailpitClient(baseURL: URL(string: "http://127.0.0.1:18025")!, transport: transport)
        let data = try await client.attachmentData(messageID: "abc", partID: "2")
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "PDFBYTES")
        XCTAssertEqual(transport.requests.first?.url?.path, "/api/v1/message/abc/part/2")
    }

    private static let listJSON = """
    {"total":1,"unread":1,"count":1,"messages_count":1,"messages_unread":1,"start":0,"tags":[],"messages":[{"ID":"6vEM9QeOTsNuvG6U9dtn7d","MessageID":"0tp7fNQo7OLoXlo0AZMFPt@mailpit","Read":false,"From":{"Name":"Atlas Orders","Address":"orders@atlas.test"},"To":[{"Name":"","Address":"you@atlas.test"}],"Cc":null,"Bcc":null,"ReplyTo":[],"Subject":"Order #1042 confirmed","Created":"2026-12-10T15:07:11.855+01:00","Username":"","Tags":[],"Size":946,"Attachments":1,"Snippet":"Hi, Good news - order #1042 is confirmed. Total EUR 54.00."}]}
    """

    private static let detailJSON = """
    {"ID":"6vEM9QeOTsNuvG6U9dtn7d","MessageID":"0tp7fNQo7OLoXlo0AZMFPt@mailpit","From":{"Name":"Atlas Orders","Address":"orders@atlas.test"},"To":[{"Name":"","Address":"you@atlas.test"}],"Cc":[],"Bcc":[],"ReplyTo":[],"ReturnPath":"orders@atlas.test","Subject":"Order #1042 confirmed","Date":"2026-12-10T15:07:11.855+01:00","Tags":[],"Username":"","Text":"Hi,\\r\\n\\r\\nGood news - order #1042 is confirmed.\\r\\n\\r\\nTotal EUR 54.00.\\r\\n","HTML":"","Size":946,"Inline":[],"Attachments":[{"PartID":"2","FileName":"invoice-1042.pdf","ContentType":"application/pdf","ContentID":"","Size":8}]}
    """
}

private final class RecordingTransport: MailpitTransport, @unchecked Sendable {
    let data: Data
    let status: Int
    private let lock = NSLock()
    private(set) var requests: [URLRequest] = []

    init(data: Data, status: Int) {
        self.data = data
        self.status = status
    }

    func data(for request: URLRequest) throws -> (Data, HTTPURLResponse) {
        lock.lock()
        requests.append(request)
        lock.unlock()
        let response = HTTPURLResponse(url: request.url ?? URL(string: "http://127.0.0.1")!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (data, response)
    }
}
