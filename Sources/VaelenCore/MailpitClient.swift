import Foundation

public struct MailpitAddress: Codable, Equatable, Sendable, Identifiable {
    public var id: String { "\(name)\u{0}\(address)" }
    public let name: String
    public let address: String

    public init(name: String, address: String) {
        self.name = name
        self.address = address
    }

    public var displayName: String {
        name.isEmpty ? address : "\(name) <\(address)>"
    }

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case address = "Address"
    }
}

public struct MailpitMessageSummary: Equatable, Sendable, Identifiable {
    public let id: String
    public let isRead: Bool
    public let from: MailpitAddress
    public let to: [MailpitAddress]
    public let subject: String
    public let created: Date?
    public let size: Int
    public let attachmentCount: Int
    public let snippet: String

    public init(id: String, isRead: Bool, from: MailpitAddress, to: [MailpitAddress], subject: String, created: Date?, size: Int, attachmentCount: Int, snippet: String) {
        self.id = id
        self.isRead = isRead
        self.from = from
        self.to = to
        self.subject = subject
        self.created = created
        self.size = size
        self.attachmentCount = attachmentCount
        self.snippet = snippet
    }
}

public struct MailpitAttachment: Equatable, Sendable, Identifiable {
    public var id: String { partID }
    public let partID: String
    public let fileName: String
    public let contentType: String
    public let size: Int

    public init(partID: String, fileName: String, contentType: String, size: Int) {
        self.partID = partID
        self.fileName = fileName
        self.contentType = contentType
        self.size = size
    }
}

public struct MailpitMessageDetail: Equatable, Sendable {
    public let id: String
    public let from: MailpitAddress
    public let to: [MailpitAddress]
    public let cc: [MailpitAddress]
    public let subject: String
    public let date: Date?
    public let text: String
    public let html: String
    public let attachments: [MailpitAttachment]

    public init(id: String, from: MailpitAddress, to: [MailpitAddress], cc: [MailpitAddress], subject: String, date: Date?, text: String, html: String, attachments: [MailpitAttachment]) {
        self.id = id
        self.from = from
        self.to = to
        self.cc = cc
        self.subject = subject
        self.date = date
        self.text = text
        self.html = html
        self.attachments = attachments
    }
}

public struct MailpitMessageList: Equatable, Sendable {
    public let total: Int
    public let unread: Int
    public let messages: [MailpitMessageSummary]

    public init(total: Int, unread: Int, messages: [MailpitMessageSummary]) {
        self.total = total
        self.unread = unread
        self.messages = messages
    }
}

public enum MailpitClientError: Error, Equatable, Sendable {
    case invalidEndpoint
    case httpStatus(Int)
    case decoding(String)
}

public protocol MailpitTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionMailpitTransport: MailpitTransport {
    public let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw MailpitClientError.invalidEndpoint }
        return (data, http)
    }
}

public struct MailpitClient: Sendable {
    public let baseURL: URL
    public let transport: any MailpitTransport

    public init(baseURL: URL, transport: any MailpitTransport = URLSessionMailpitTransport()) {
        self.baseURL = baseURL
        self.transport = transport
    }

    public func listMessages(start: Int = 0, limit: Int = 50) async throws -> MailpitMessageList {
        var components = URLComponents(url: baseURL.appendingPathComponent("api/v1/messages"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "start", value: String(max(0, start))),
            URLQueryItem(name: "limit", value: String(max(1, limit)))
        ]
        guard let url = components?.url else { throw MailpitClientError.invalidEndpoint }
        let data = try await fetch(URLRequest(url: url))
        return try Self.decodeList(data)
    }

    public func message(id: String) async throws -> MailpitMessageDetail {
        guard let url = URL(string: "api/v1/message/\(id)", relativeTo: baseURL)?.absoluteURL else { throw MailpitClientError.invalidEndpoint }
        let data = try await fetch(URLRequest(url: url))
        return try Self.decodeDetail(data)
    }

    public func deleteMessages(ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        let url = baseURL.appendingPathComponent("api/v1/messages")
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(DeleteRequest(ids: ids))
        _ = try await fetch(request)
    }

    public func attachmentData(messageID: String, partID: String) async throws -> Data {
        guard let url = URL(string: "api/v1/message/\(messageID)/part/\(partID)", relativeTo: baseURL)?.absoluteURL else { throw MailpitClientError.invalidEndpoint }
        return try await fetch(URLRequest(url: url))
    }

    private func fetch(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await transport.data(for: request)
        guard (200..<300).contains(response.statusCode) else { throw MailpitClientError.httpStatus(response.statusCode) }
        return data
    }

    private struct DeleteRequest: Codable {
        let ids: [String]

        enum CodingKeys: String, CodingKey { case ids = "IDs" }
    }

    private struct ListPayload: Decodable {
        let total: Int
        let unread: Int?
        let messages: [SummaryPayload]
    }

    private struct SummaryPayload: Decodable {
        let id: String
        let read: Bool
        let from: MailpitAddress
        let to: [MailpitAddress]
        let subject: String
        let created: String?
        let size: Int
        let attachments: Int
        let snippet: String

        enum CodingKeys: String, CodingKey {
            case id = "ID"
            case read = "Read"
            case from = "From"
            case to = "To"
            case subject = "Subject"
            case created = "Created"
            case size = "Size"
            case attachments = "Attachments"
            case snippet = "Snippet"
        }
    }

    private struct DetailPayload: Decodable {
        let id: String
        let from: MailpitAddress
        let to: [MailpitAddress]
        let cc: [MailpitAddress]?
        let subject: String
        let date: String?
        let text: String
        let html: String
        let attachments: [AttachmentPayload]?

        enum CodingKeys: String, CodingKey {
            case id = "ID"
            case from = "From"
            case to = "To"
            case cc = "Cc"
            case subject = "Subject"
            case date = "Date"
            case text = "Text"
            case html = "HTML"
            case attachments = "Attachments"
        }
    }

    private struct AttachmentPayload: Decodable {
        let partID: String
        let fileName: String
        let contentType: String
        let size: Int

        enum CodingKeys: String, CodingKey {
            case partID = "PartID"
            case fileName = "FileName"
            case contentType = "ContentType"
            case size = "Size"
        }
    }

    public static func decodeList(_ data: Data) throws -> MailpitMessageList {
        do {
            let payload = try JSONDecoder().decode(ListPayload.self, from: data)
            return MailpitMessageList(total: payload.total, unread: payload.unread ?? 0, messages: payload.messages.map {
                MailpitMessageSummary(
                    id: $0.id,
                    isRead: $0.read,
                    from: $0.from,
                    to: $0.to,
                    subject: $0.subject,
                    created: parseDate($0.created),
                    size: $0.size,
                    attachmentCount: $0.attachments,
                    snippet: $0.snippet
                )
            })
        } catch let error as MailpitClientError {
            throw error
        } catch {
            throw MailpitClientError.decoding(String(describing: error))
        }
    }

    public static func decodeDetail(_ data: Data) throws -> MailpitMessageDetail {
        do {
            let payload = try JSONDecoder().decode(DetailPayload.self, from: data)
            return MailpitMessageDetail(
                id: payload.id,
                from: payload.from,
                to: payload.to,
                cc: payload.cc ?? [],
                subject: payload.subject,
                date: parseDate(payload.date),
                text: payload.text,
                html: payload.html,
                attachments: (payload.attachments ?? []).map {
                    MailpitAttachment(partID: $0.partID, fileName: $0.fileName, contentType: $0.contentType, size: $0.size)
                }
            )
        } catch let error as MailpitClientError {
            throw error
        } catch {
            throw MailpitClientError.decoding(String(describing: error))
        }
    }

    private static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }
}
