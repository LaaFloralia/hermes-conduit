//
//  ConnectionDiagnosticsRing.swift
//  Conduit
//
//  A bounded, persistent ring of the chat socket's connection steps (ticket
//  mint, upgrade, close code, drop, reconnect) so a WebSocket that never
//  reached the server can be explained from the device afterwards
//  (fnd_2baf75665c790c92: 63 of 327 minted tickets, 19%, never reached the
//  socket; the in-memory timeline was overwritten by the next launch).
//
//  Zero secrets and zero bodies: every field is a code-owned step name, a
//  duration, a close code, a host-free error category
//  (`ConnectionTimeline.summary(of:)`) and the path class. No URL, host,
//  ticket, header, message or session id is ever stored.
//

import Foundation

struct ConnectionDiagnosticsEvent: Codable, Equatable, Sendable {
    /// Unix milliseconds.
    let t: Int64
    /// Code-owned step: `ticket`, `socket_open`, `socket_refused`,
    /// `socket_closed`, `socket_receive_failed`, `reconnect`, `connect`,
    /// `network_changed`, `network_returned`, `app_active`.
    let step: String
    /// The step's own duration, when it had one (ticket mint, upgrade).
    var ms: Int?
    let ok: Bool
    /// `ConnectionTimeline.summary(of:)`: a typed category, never the error's text.
    var error: String?
    /// `URLSessionWebSocketTask.CloseCode` raw value when a socket ended.
    var close: Int?
    /// `offline`, `metered` or `unmetered`.
    var path: String?
    var lowPower: Bool?
}

final class ConnectionDiagnosticsRing: @unchecked Sendable {
    static let shared = ConnectionDiagnosticsRing()
    static let capacity = 64
    static let filename = "ws-ring.json"

    /// The steps the ring keeps, by `noteConnectionStep` label. Anything else
    /// (chat lists, roster reads) is not a transport step and stays out.
    static let stepForLabel: [String: String] = [
        "Ticket": "ticket",
        "Password sign-in and ticket": "ticket",
        "Socket open": "socket_open",
        "Socket refused": "socket_refused",
        "Socket closed": "socket_closed",
        "Reconnecting": "reconnect",
        "Connecting": "connect",
        "Network changed": "network_changed",
        "Network returned during connect": "network_returned",
        "App active": "app_active",
    ]

    private let directory: URL
    private let queue = DispatchQueue(label: "connection.diagnostics.ring", qos: .utility)
    private var events: [ConnectionDiagnosticsEvent]?

    init(directory: URL = ConnectionTimeline.persistenceDirectory) {
        self.directory = directory
    }

    private var file: URL { directory.appendingPathComponent(Self.filename) }

    /// Records a `noteConnectionStep` label when it is a transport step.
    func note(label: String, since startedAt: Date?, error: Error?, path: String?, lowPower: Bool?,
              at date: Date = Date(), completion: (@Sendable () -> Void)? = nil) {
        guard let step = Self.stepForLabel[label] else { completion?(); return }
        record(step: step, since: startedAt, error: error, close: nil, path: path, lowPower: lowPower,
               at: date, completion: completion)
    }

    func record(step: String, since startedAt: Date? = nil, error: Error? = nil, close: Int? = nil,
                path: String? = nil, lowPower: Bool? = nil, at date: Date = Date(),
                completion: (@Sendable () -> Void)? = nil) {
        let event = ConnectionDiagnosticsEvent(
            t: Int64((date.timeIntervalSince1970 * 1000).rounded()),
            step: String(step.prefix(32)),
            ms: startedAt.map { Int((max(0, date.timeIntervalSince($0)) * 1000).rounded()) },
            ok: error == nil,
            error: error.map { String(ConnectionTimeline.summary(of: $0).prefix(48)) },
            close: close,
            path: path,
            lowPower: lowPower
        )
        queue.async { [self] in
            defer { completion?() }
            var ring = loadLocked()
            ring.append(event)
            if ring.count > Self.capacity { ring.removeFirst(ring.count - Self.capacity) }
            events = ring
            guard let data = try? JSONEncoder().encode(ring) else { return }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    /// The ring as stored, oldest first.
    func snapshot() -> [ConnectionDiagnosticsEvent] {
        queue.sync { loadLocked() }
    }

    /// The upload body for `POST /v1/device-reports` (`metrics-ws-ring-v1.json`).
    func uploadBody() -> Data? {
        let rows = snapshot()
        guard !rows.isEmpty, let encoded = try? JSONEncoder().encode(rows),
              let objects = try? JSONSerialization.jsonObject(with: encoded) else { return nil }
        return try? JSONSerialization.data(withJSONObject: ["schema": 1, "events": objects], options: [.sortedKeys])
    }

    private func loadLocked() -> [ConnectionDiagnosticsEvent] {
        if let events { return events }
        let loaded = (try? Data(contentsOf: file))
            .flatMap { try? JSONDecoder().decode([ConnectionDiagnosticsEvent].self, from: $0) } ?? []
        let bounded = Array(loaded.suffix(Self.capacity))
        events = bounded
        return bounded
    }
}
