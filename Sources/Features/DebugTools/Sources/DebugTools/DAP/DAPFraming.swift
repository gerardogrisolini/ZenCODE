import Foundation
import ToolCore

/// `Content-Length` framing shared by the stdio and TCP transports.
enum DAPFraming {
    static let maximumFrameBytes = 64 * 1024 * 1024
    private static let separator = Data("\r\n\r\n".utf8)

    static func encode(_ message: JSONValue) throws -> Data {
        let body = try message.jsonData()
        var frame = Data("Content-Length: \(body.count)\r\n\r\n".utf8)
        frame.append(body)
        return frame
    }

    enum FramingError: Error, Equatable {
        case missingContentLength
        case frameTooLarge(Int)
        case headerTooLarge
    }

    /// Incremental parser: feed arbitrary chunks, get complete JSON payloads.
    struct Parser {
        private var buffer = Data()

        /// Malformed JSON bodies are skipped; a malformed header is fatal
        /// because the stream cannot be resynchronised.
        mutating func append(_ chunk: Data) throws -> [JSONValue] {
            buffer.append(chunk)
            var messages: [JSONValue] = []
            while true {
                guard let headerEnd = buffer.range(of: DAPFraming.separator) else {
                    if buffer.count > 16 * 1024 { throw FramingError.headerTooLarge }
                    break
                }
                let header = String(decoding: buffer[buffer.startIndex ..< headerEnd.lowerBound], as: UTF8.self)
                guard let length = Self.contentLength(header) else { throw FramingError.missingContentLength }
                guard length <= DAPFraming.maximumFrameBytes else { throw FramingError.frameTooLarge(length) }
                let bodyStart = headerEnd.upperBound
                guard buffer.endIndex - bodyStart >= length else { break }
                let body = buffer.subdata(in: bodyStart ..< bodyStart + length)
                buffer = buffer.subdata(in: bodyStart + length ..< buffer.endIndex)
                if let value = try? JSONDecoder().decode(JSONValue.self, from: body) {
                    messages.append(value)
                }
            }
            return messages
        }

        private static func contentLength(_ header: String) -> Int? {
            for line in header.components(separatedBy: "\r\n") {
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2,
                      parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length"
                else { continue }
                guard let value = Int(parts[1].trimmingCharacters(in: .whitespaces)), value >= 0 else { return nil }
                return value
            }
            return nil
        }
    }
}

enum DAPMessage: Sendable, Equatable {
    case request(seq: Int, command: String, arguments: JSONValue?)
    case response(requestSeq: Int, success: Bool, command: String, message: String?, body: JSONValue?)
    case event(name: String, body: JSONValue?)

    init?(_ value: JSONValue) {
        guard let type = value["type"]?.stringValue else { return nil }
        switch type {
        case "request":
            guard let seq = value["seq"]?.intValue, let command = value["command"]?.stringValue else { return nil }
            self = .request(seq: seq, command: command, arguments: value["arguments"])
        case "response":
            guard let requestSeq = value["request_seq"]?.intValue else { return nil }
            self = .response(
                requestSeq: requestSeq,
                success: value["success"]?.boolValue ?? false,
                command: value["command"]?.stringValue ?? "",
                message: value["message"]?.stringValue,
                body: value["body"]
            )
        case "event":
            guard let name = value["event"]?.stringValue else { return nil }
            self = .event(name: name, body: value["body"])
        default:
            return nil
        }
    }

    /// The most specific error text of a failed response: the formatted
    /// `body.error`, then `message`.
    static func errorText(message: String?, body: JSONValue?) -> String {
        if let error = body?["error"], var format = error["format"]?.stringValue {
            if let variables = error["variables"]?.objectValue {
                for (key, value) in variables {
                    format = format.replacingOccurrences(of: "{\(key)}", with: value.flexibleStringValue ?? "")
                }
            }
            if !format.isEmpty { return format }
        }
        return message?.nilIfBlank ?? "unknown error"
    }

    static func request(seq: Int, command: String, arguments: JSONValue?) -> JSONValue {
        var object: [String: JSONValue] = ["seq": .int(seq), "type": .string("request"), "command": .string(command)]
        if let arguments { object["arguments"] = arguments }
        return .object(object)
    }

    static func errorResponse(seq: Int, requestSeq: Int, command: String, message: String) -> JSONValue {
        .object([
            "seq": .int(seq),
            "type": .string("response"),
            "request_seq": .int(requestSeq),
            "success": .bool(false),
            "command": .string(command),
            "message": .string("notSupported"),
            "body": .object(["error": .object(["id": .int(1), "format": .string(message)])])
        ])
    }
}
