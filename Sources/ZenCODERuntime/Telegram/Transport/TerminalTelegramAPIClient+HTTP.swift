//
//  TerminalTelegramAPIClient+HTTP.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension TerminalTelegramAPIClient {
    func multipartRequest(
        method: String,
        body: Data,
        contentType: String
    ) async throws -> TerminalTelegramMessage {
        try await post(method: method, body: body, contentType: contentType, timeout: Self.uploadTimeout)
    }

    func request<Request: Encodable, Response: Decodable>(
        method: String,
        body: Request
    ) async throws -> Response {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return try await post(
            method: method,
            body: try encoder.encode(body),
            contentType: "application/json",
            timeout: .seconds(35)
        )
    }

    /// POSTs a pre-encoded body and decodes the standard Bot API envelope.
    private func post<Response: Decodable>(
        method: String,
        body: Data,
        contentType: String,
        timeout: Duration
    ) async throws -> Response {
        guard let url = URL(string: "https://api.telegram.org/bot\(token)/\(method)") else {
            throw TerminalTelegramControlError.invalidToken
        }
        try await preflight()
        let response = try await transport.send(
            url: url,
            method: "POST",
            headers: [RemoteHTTPHeader(name: "Content-Type", value: contentType)],
            body: body,
            timeout: timeout
        )
        let decoded: TerminalTelegramAPIResponse<Response>
        do {
            decoded = try JSONDecoder().decode(
                TerminalTelegramAPIResponse<Response>.self,
                from: response.body
            )
        } catch {
            guard (200..<300).contains(response.status) else {
                throw TerminalTelegramControlError.httpError(
                    response.status,
                    String(validating: response.body, as: UTF8.self)
                )
            }
            throw TerminalTelegramControlError.unexpectedResponse
        }
        guard (200..<300).contains(response.status),
              decoded.ok,
              let result = decoded.result else {
            throw TerminalTelegramControlError.apiFailure(
                status: response.status,
                errorCode: decoded.errorCode,
                description: decoded.description,
                retryAfter: decoded.parameters?.retryAfter
            )
        }
        return result
    }
}
