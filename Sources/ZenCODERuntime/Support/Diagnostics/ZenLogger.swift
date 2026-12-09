//
//  ZenLogger.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import Synchronization
import ToolCore

public enum ZenLogLevel: Int, Comparable, Sendable, CaseIterable {
    case debug = 0
    case info = 1
    case warning = 2
    case error = 3

    public static func < (lhs: ZenLogLevel, rhs: ZenLogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .debug:
            return "DEBUG"
        case .info:
            return "INFO"
        case .warning:
            return "WARNING"
        case .error:
            return "ERROR"
        }
    }

    /// Parses a level name as `settings.json` stores it, case-insensitively, with the
    /// aliases `trace`/`verbose`, `warn` and `err`; any other text is `nil`.
    public static func parse(_ rawValue: String) -> ZenLogLevel? {
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "debug", "trace", "verbose":
            return .debug
        case "info":
            return .info
        case "warn", "warning":
            return .warning
        case "error", "err":
            return .error
        default:
            return nil
        }
    }
}

public enum ZenLogCategory: String, Sendable {
    case memory = "MemoryService"
    case sessionService = "SessionService"
    case taskLifecycle = "TaskLifecycleService"
    case turnFileChangeTracker = "TurnFileChangeTracker"
    case viewModelRuntime = "ViewModelRuntimeService"
    case diagnostics = "Diagnostics"
}

/// Opt-in local diagnostic logger.
///
/// Logging is disabled by default so no diagnostic output is produced and the
/// ACP/chat stdout stream stays clean. It is enabled by the saved level
/// (`diagnosticLogLevel`, applied at startup) or programmatically via
/// ``configure(_:)``. Output is always redacted with ``ZenSecretRedactor`` and
/// is emitted through the shared platform system logger (Unified Logging on
/// Apple platforms, syslog/journal through `logger(1)` on Linux/WSL) — never to
/// stdout, stderr, or an application-owned file. There is no remote telemetry.
public enum ZenLogger {
    /// Maximum characters of a redacted diagnostic message body. Longer bodies
    /// are truncated so a single pathological diagnostic cannot flood the
    /// system log.
    public static let maximumMessageCharacters = 4_096

    public static func debug(
        _ category: ZenLogCategory,
        _ message: @autoclosure () -> String
    ) {
        log(.debug, category, message)
    }

    public static func info(
        _ category: ZenLogCategory,
        _ message: @autoclosure () -> String
    ) {
        log(.info, category, message)
    }

    public static func warning(
        _ category: ZenLogCategory,
        _ message: @autoclosure () -> String
    ) {
        log(.warning, category, message)
    }

    public static func error(
        _ category: ZenLogCategory,
        _ message: @autoclosure () -> String
    ) {
        log(.error, category, message)
    }

    public static func log(
        _ level: ZenLogLevel,
        _ category: ZenLogCategory,
        _ message: () -> String
    ) {
        log(level, category, store: .shared, emit: SystemLogEmitter.emit, message)
    }

    /// ``log(_:_:_:)`` over an explicit store and sink, so tests never touch the
    /// process-wide logger or the system log.
    static func log(
        _ level: ZenLogLevel,
        _ category: ZenLogCategory,
        store: ZenLogConfigurationStore,
        emit: (SystemLogRecord) -> Void,
        _ message: () -> String
    ) {
        guard store.isEnabled(for: level) else {
            // Disabled or below the active threshold: never evaluate the message
            // closure, so logging stays truly zero-cost when off.
            return
        }
        emit(
            systemLogRecord(
                level: level,
                category: category,
                message: message()
            )
        )
    }

    /// Renders the public, redacted, bounded system-log record for a message.
    /// Threshold gating happens in ``log(_:_:_:)``: rendering itself depends
    /// only on level, category, and body.
    static func systemLogRecord(
        level: ZenLogLevel,
        category: ZenLogCategory,
        message: String
    ) -> SystemLogRecord {
        SystemLogRecord(
            category: diagnosticCategory(for: category),
            severity: systemLogSeverity(for: level),
            message: limitedMessage(
                formattedMessage(
                    level: level,
                    category: category,
                    message: message
                )
            )
        )
    }

    /// Maps ``ZenLogLevel`` onto the shared system-log severity scale.
    static func systemLogSeverity(for level: ZenLogLevel) -> SystemLogSeverity {
        switch level {
        case .debug:
            return .debug
        case .info:
            return .info
        case .warning:
            return .warning
        case .error:
            return .error
        }
    }

    static func diagnosticCategory(for category: ZenLogCategory) -> String {
        "diagnostics-\(category.rawValue)"
    }

    static func limitedMessage(_ message: String) -> String {
        guard message.count > maximumMessageCharacters else {
            return message
        }
        return String(message.prefix(maximumMessageCharacters)) + "…"
    }

    public static func formattedMessage(
        level: ZenLogLevel,
        category: ZenLogCategory,
        message: String
    ) -> String {
        let body = ZenSecretRedactor.redact(
            messageBody(category: category, message: message)
        )
        return "[\(category.rawValue)][\(level.label)] \(body)"
    }

    /// Sets the process-wide configuration; `nil` turns logging off. Primarily for
    /// explicit hosts: `zen` and the app use `AgentRuntimeSettingsApplication`.
    public static func configure(_ configuration: ZenLoggerConfiguration?) {
        ZenLogConfigurationStore.shared.configure(level: configuration?.minimumLevel)
    }

    private static func messageBody(
        category: ZenLogCategory,
        message: String
    ) -> String {
        let normalizedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let categoryPrefix = "[\(category.rawValue)]"
        if normalizedMessage.hasPrefix(categoryPrefix) {
            return normalizedMessage
                .dropFirst(categoryPrefix.count)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return normalizedMessage
    }
}

/// Immutable resolved logger configuration.
public struct ZenLoggerConfiguration: Sendable, Equatable {
    public enum Destination: Sendable, Equatable {
        /// Records are emitted through the shared platform system logger
        /// (Unified Logging on Apple platforms, syslog/journal via `logger(1)`
        /// on Linux/WSL) under subsystem `com.zencode.zen`.
        case systemLog

        /// The legacy file destination was removed together with the
        /// application-owned log file and its timestamp/retention behaviour.
        /// Use ``systemLog``.
        @available(*, unavailable, message: "ZenCODE diagnostics now use the system log; use .systemLog")
        case file(URL)

        /// The legacy stderr destination was removed: diagnostics never write
        /// to stdout or stderr. Use ``systemLog``.
        @available(*, unavailable, message: "ZenCODE diagnostics never write to stderr; use .systemLog")
        case standardError
    }

    public let minimumLevel: ZenLogLevel
    public let destination: Destination

    public init(minimumLevel: ZenLogLevel, destination: Destination) {
        self.minimumLevel = minimumLevel
        self.destination = destination
    }

    /// A secret-free description of the destination for diagnostics/help.
    public var destinationDescription: String {
        switch destination {
        case .systemLog:
            return "system log"
        }
    }

    /// The configuration of a saved level, `nil` when logging is off. Pure: it
    /// touches no process-wide state, so `zen --doctor` stays read-only.
    public init?(settingsLevel: ZenLogLevel?) {
        guard let settingsLevel else {
            return nil
        }
        self.init(minimumLevel: settingsLevel, destination: .systemLog)
    }
}

/// Process-wide diagnostic level. Lock-free: it lives in one atomic, so the check
/// every log call makes while logging is off is a single relaxed load. It starts
/// off; only ``AgentRuntimeSettingsApplication`` and ``ZenLogger/configure(_:)``
/// turn it on.
final class ZenLogConfigurationStore: Sendable {
    static let shared = ZenLogConfigurationStore()

    /// The stored value of an off logger; real levels are their `rawValue`.
    private static let off = -1

    private let storedLevel = Atomic(ZenLogConfigurationStore.off)

    /// Turns the logger on from `level` up, or off for `nil`.
    func configure(level: ZenLogLevel?) {
        storedLevel.store(level?.rawValue ?? Self.off, ordering: .relaxed)
    }

    func isEnabled(for level: ZenLogLevel) -> Bool {
        let minimum = storedLevel.load(ordering: .relaxed)
        return minimum != Self.off && level.rawValue >= minimum
    }

    func resolvedConfiguration() -> ZenLoggerConfiguration? {
        ZenLoggerConfiguration(settingsLevel: ZenLogLevel(rawValue: storedLevel.load(ordering: .relaxed)))
    }
}
