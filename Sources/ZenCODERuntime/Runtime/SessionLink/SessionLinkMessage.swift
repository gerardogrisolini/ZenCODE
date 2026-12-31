//
//  SessionLinkMessage.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The format of the link: frames of a big-endian `UInt32` length and that many
//  bytes of JSON, each a message named by its `type`.
//

import Foundation
import NIOCore
import ToolCore

enum SessionLinkMessage: Sendable, Equatable {
    /// The first message of the peer, to the controller.
    case hello(version: Int)
    case call(id: Int, tool: String, session: String, arguments: JSONValue)
    case cancel(id: Int)
    case result(id: Int, text: String, isError: Bool)
    /// News of the peer, to the controller.
    case event(SessionToolEvent)
    /// What the user decided, in the chat of the controller, about a request of
    /// the peer (``SessionToolEvent/userRequest``). Nothing answers it: the peer
    /// sends the end of the request as news.
    case decision(request: UUID, answer: SessionToolUserAnswer)
    /// The controller asks the peer to end. Nothing answers it: the peer closes
    /// the link once it is done.
    case exit

    static let version = 1
    /// The most bytes of JSON in a frame, in each direction.
    static let maximumBytes = 1024 * 1024

    private enum Kind: String, Codable {
        case hello, call, cancel, result, event, decision, exit
    }

    private struct Header: Decodable {
        var type: String
    }

    private struct Body: Codable {
        var type: Kind
        var version: Int?
        var id: Int?
        var tool: String?
        var session: String?
        var arguments: JSONValue?
        var text: String?
        var isError: Bool?
        var event: SessionToolEvent?
        var request: UUID?
        var answer: SessionToolUserAnswer?
    }

    /// The message in the JSON of a frame; `nil` for a `type` this version does
    /// not know. Throws for anything that is not a message.
    init?(json: Data) throws {
        let decoder = JSONDecoder()
        // The type alone first: a message this version does not know may have
        // any fields.
        guard Kind(rawValue: try decoder.decode(Header.self, from: json).type) != nil else {
            return nil
        }
        let body = try decoder.decode(Body.self, from: json)
        func required<Value>(_ value: Value?) throws -> Value {
            guard let value else {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: [], debugDescription: "A field of “\(body.type)” is missing.")
                )
            }
            return value
        }
        switch body.type {
        case .hello:
            self = .hello(version: try required(body.version))
        case .call:
            self = .call(
                id: try required(body.id),
                tool: try required(body.tool),
                session: try required(body.session),
                arguments: body.arguments ?? .object([:])
            )
        case .cancel:
            self = .cancel(id: try required(body.id))
        case .result:
            self = .result(
                id: try required(body.id),
                text: try required(body.text),
                isError: try required(body.isError)
            )
        case .event:
            self = .event(try required(body.event))
        case .decision:
            self = .decision(request: try required(body.request), answer: try required(body.answer))
        case .exit:
            self = .exit
        }
    }

    /// The frame that carries the message.
    func frame() throws -> ByteBuffer {
        let body = switch self {
        case let .hello(version):
            Body(type: .hello, version: version)
        case let .call(id, tool, session, arguments):
            Body(type: .call, id: id, tool: tool, session: session, arguments: arguments)
        case let .cancel(id):
            Body(type: .cancel, id: id)
        case let .result(id, text, isError):
            Body(type: .result, id: id, text: text, isError: isError)
        case let .event(event):
            Body(type: .event, event: event)
        case let .decision(request, answer):
            Body(type: .decision, request: request, answer: answer)
        case .exit:
            Body(type: .exit)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let json = try encoder.encode(body)
        guard json.count <= Self.maximumBytes else {
            throw SessionLinkError.messageTooLong(json.count)
        }
        var frame = ByteBuffer()
        frame.writeInteger(UInt32(json.count))
        frame.writeBytes(json)
        return frame
    }
}

/// Cuts the bytes of a connection into the JSON of its frames. A frame over the
/// limit is an error before any of it is buffered.
struct SessionLinkFrameDecoder: ByteToMessageDecoder {
    typealias InboundOut = ByteBuffer

    mutating func decode(context: ChannelHandlerContext, buffer: inout ByteBuffer) throws -> DecodingState {
        guard let length = buffer.getInteger(at: buffer.readerIndex, as: UInt32.self) else {
            return .needMoreData
        }
        guard length <= SessionLinkMessage.maximumBytes else {
            throw SessionLinkError.messageTooLong(Int(length))
        }
        let header = MemoryLayout<UInt32>.size
        guard buffer.readableBytes - header >= Int(length),
              let json = buffer.getSlice(at: buffer.readerIndex + header, length: Int(length)) else {
            return .needMoreData
        }
        buffer.moveReaderIndex(forwardBy: header + Int(length))
        context.fireChannelRead(wrapInboundOut(json))
        return .continue
    }
}
