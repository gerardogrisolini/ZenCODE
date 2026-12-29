//
//  SessionLinkChannel.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The SwiftNIO side of the link: how its channels are set up, and their end.
//

import Foundation
import NIOCore
import NIOPosix
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

enum SessionLinkChannel {
    /// The process-wide group, shared with the remote transport.
    static var group: MultiThreadedEventLoopGroup { NIOSingletons.posixEventLoopGroup }

    /// Keeps the socket of `channel` from the child processes, which NIO does
    /// not do by itself. It does keep a peer that closed from raising
    /// `SIGPIPE`. To be called on the event loop of the channel.
    static func closeOnExec(_ channel: any Channel) throws {
        let done: Void? = try channel.pipeline.syncOperations.withUnsafeTransportIfAvailable(of: CInt.self) {
            guard fcntl($0, F_SETFD, FD_CLOEXEC) == 0 else {
                throw SessionLinkError.systemCall("fcntl", errno)
            }
        }
        guard done != nil else {
            throw ChannelError.operationUnsupported
        }
    }

    /// Passes the messages `channel` receives to `receive`, in order and on its
    /// event loop. What is not a message closes it. To be called on that loop.
    static func configure(
        _ channel: any Channel,
        receive: @escaping @Sendable (SessionLinkMessage) -> Void
    ) throws {
        try channel.pipeline.syncOperations.addHandler(ByteToMessageHandler(SessionLinkFrameDecoder()))
        try channel.pipeline.syncOperations.addHandler(SessionLinkInboundHandler(receive: receive))
    }

    /// Queues `message`. Throws only when it cannot be a frame: a failed write
    /// closes the channel.
    static func send(_ message: SessionLinkMessage, on channel: any Channel) throws {
        channel.writeAndFlush(try message.frame(), promise: nil)
    }

    /// Returns once `channel` is closed, or the task is cancelled.
    static func waitUntilClosed(_ channel: any Channel) async {
        let (closed, continuation) = AsyncStream<Void>.makeStream()
        channel.closeFuture.whenComplete { _ in continuation.finish() }
        for await _ in closed {}
    }
}

private final class SessionLinkInboundHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private let receive: @Sendable (SessionLinkMessage) -> Void
    /// Frames already read may follow the one that closed the channel.
    private var isClosing = false

    init(receive: @escaping @Sendable (SessionLinkMessage) -> Void) {
        self.receive = receive
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !isClosing else { return }
        do {
            if let message = try SessionLinkMessage(json: Data(unwrapInboundIn(data).readableBytesView)) {
                receive(message)
            }
        } catch {
            close(context)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        close(context)
    }

    private func close(_ context: ChannelHandlerContext) {
        isClosing = true
        context.close(promise: nil)
    }
}
