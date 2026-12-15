//
//  SessionStore.swift
//  OpenCodeClient
//

import Foundation
import Observation

@Observable
final class SessionStore {
    var sessions: [Session] = [] {
        didSet { refreshCurrentSession() }
    }
    /// The selected row, written only when it changes, so views that need just
    /// this session are not invalidated by updates to other rows.
    private(set) var currentSession: Session?
    var sessionStatuses: [String: SessionStatus] = [:]

    private static let currentSessionIDKey = "currentSessionID"
    let defaults: UserDefaults

    var currentSessionID: String? {
        didSet {
            if let id = currentSessionID {
                defaults.set(id, forKey: Self.currentSessionIDKey)
            } else {
                defaults.removeObject(forKey: Self.currentSessionIDKey)
            }
            refreshCurrentSession()
        }
    }

    private func refreshCurrentSession() {
        let next = currentSessionID.flatMap { id in sessions.first { $0.id == id } }
        if next != currentSession { currentSession = next }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        currentSessionID = defaults.string(forKey: Self.currentSessionIDKey)
    }
}
