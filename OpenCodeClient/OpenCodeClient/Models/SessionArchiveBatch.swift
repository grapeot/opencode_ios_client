import Foundation

struct SessionArchivePlan {
    let ids: [String]
    let additionalCount: Int
    let parentByID: [String: String]

    init(sessions: [Session], selected: Set<String>) {
        let children = Dictionary(grouping: sessions, by: \.parentID)
        var parents: [String: String] = [:]
        for session in sessions { parents[session.id] = session.parentID }
        var visited = Set<String>()
        var ordered: [String] = []
        func visit(_ session: Session) {
            guard visited.insert(session.id).inserted else { return }
            for child in children[session.id] ?? [] { visit(child) }
            if !session.isArchived { ordered.append(session.id) }
        }
        for session in sessions where selected.contains(session.id) && !session.isArchived {
            visit(session)
        }
        ids = ordered
        additionalCount = ordered.count { !selected.contains($0) }
        parentByID = parents
    }

    /// `ids` grouped so every row comes after all of its planned descendants;
    /// rows within a group are independent. `ids` is already children-first.
    var waves: [[String]] {
        let planned = Set(ids)
        var height: [String: Int] = [:]
        var groups: [[String]] = []
        for id in ids {
            let own = height[id, default: 0]
            if groups.count <= own { groups.append(contentsOf: Array(repeating: [], count: own + 1 - groups.count)) }
            groups[own].append(id)
            // The next planned ancestor may sit above an already archived row.
            var visited: Set<String> = [id]
            var ancestor = parentByID[id]
            while let parent = ancestor, visited.insert(parent).inserted {
                if planned.contains(parent) {
                    height[parent] = max(height[parent, default: 0], own + 1)
                    break
                }
                ancestor = parentByID[parent]
            }
        }
        return groups.filter { !$0.isEmpty }
    }
}

struct SessionArchiveScope: Equatable {
    let host: HostRequestSnapshot
    let directory: String?
}

struct SessionArchiveOutcome {
    var archived = Set<String>()
    var missing = Set<String>()
    var remaining = 0
    var foundMoreChildren = false
    var firstError: Error?
}

extension AppState {
    var sessionArchiveScope: SessionArchiveScope {
        .init(host: captureHostRequestSnapshot(), directory: effectiveProjectDirectory)
    }

    /// Archives children before parents. Rows at the same depth run a few at a
    /// time; list updates (these responses and the server's matching events)
    /// are buffered and applied together, so a large batch redraws the UI a few
    /// times a second instead of once per row.
    func archiveSessions(
        _ plan: SessionArchivePlan,
        in scope: SessionArchiveScope,
        onProgress: ((Int) -> Void)? = nil
    ) async -> SessionArchiveOutcome {
        let run = SessionArchiveRun(state: self, plan: plan, scope: scope)
        beginBufferingSessionUpdates(in: scope)
        let ticker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: Self.sessionUpdateFlushInterval) } catch { return }
                self?.flushBufferedSessionUpdates()
                onProgress?(run.finishedCount)
            }
        }
        for wave in plan.waves {
            guard run.canContinue else { break }
            await withTaskGroup(of: Void.self) { group in
                var pending = wave.makeIterator()
                for _ in 0..<Self.archiveConcurrency {
                    guard let id = pending.next() else { break }
                    group.addTask { await run.archive(id) }
                }
                while await group.next() != nil {
                    guard run.canContinue, let id = pending.next() else { continue }
                    group.addTask { await run.archive(id) }
                }
            }
        }
        ticker.cancel()
        endBufferingSessionUpdates(in: scope)
        onProgress?(run.finishedCount)
        var result = run.result
        result.remaining = plan.ids.count - result.archived.count - result.missing.count
        if sessionArchiveScope == scope { noteArchivedInPlace(result.archived) }
        return result
    }
}

/// Shared state of one batch. Main-actor work interleaves only at awaits.
@MainActor
private final class SessionArchiveRun {
    private let state: AppState
    private let plan: SessionArchivePlan
    private let scope: SessionArchiveScope
    private let approvedIDs: Set<String>
    private let timestamp = Int(Date().timeIntervalSince1970 * 1000)
    private var blockedAncestors = Set<String>()
    private(set) var result = SessionArchiveOutcome()
    private(set) var finishedCount = 0

    init(state: AppState, plan: SessionArchivePlan, scope: SessionArchiveScope) {
        self.state = state
        self.plan = plan
        self.scope = scope
        approvedIDs = Set(plan.ids)
    }

    private var scopeIsCurrent: Bool { state.sessionArchiveScope == scope && !Task.isCancelled }
    private var stopped = false
    /// Once false it stays false: a connection that returns mid-batch must not
    /// resume with some rows skipped.
    var canContinue: Bool {
        if !scopeIsCurrent || !state.isConnected { stopped = true }
        return !stopped
    }

    private func blockAncestors(of id: String) {
        var ancestor = plan.parentByID[id]
        while let parent = ancestor, blockedAncestors.insert(parent).inserted {
            ancestor = plan.parentByID[parent]
        }
    }

    private func isMissing(_ id: String) -> Bool {
        state.sessionScope.confirmedMissingSessionIDs.contains(id)
    }

    private func noteMissing(_ id: String) {
        state.noteConfirmedMissingSession(id, hostProfileID: scope.host.hostProfileID,
                                          clearSelection: state.currentSessionID == id)
        result.missing.insert(id)
    }

    func archive(_ id: String) async {
        guard canContinue else { return }
        defer { finishedCount += 1 }
        if isMissing(id) {
            result.missing.insert(id)
            return
        }
        guard !blockedAncestors.contains(id) else { return }
        do {
            if !state.sessions.contains(where: { $0.id == id && $0.isArchived }) {
                guard try await archiveOnServer(id) else { return }
            }
            result.archived.insert(id)
        } catch {
            // Keep the parent visible if a descendant failed. Unrelated branches can continue.
            if result.firstError == nil { result.firstError = error }
            blockAncestors(of: id)
        }
    }

    /// False when the row was not archived for a reason other than an error.
    private func archiveOnServer(_ id: String) async throws -> Bool {
        let api = state.apiClient
        let children: [Session]
        do {
            children = try await api.sessionChildren(sessionID: id)
        } catch where state.isSessionNotFoundError(error) {
            // Some compatible servers don't implement /children. Only
            // treat the row as gone if the session endpoint agrees.
            guard scopeIsCurrent else { return false }
            do {
                _ = try await api.session(sessionID: id)
            } catch let lookup where state.isSessionNotFoundError(lookup) {
                guard scopeIsCurrent else { return false }
                noteMissing(id)
                return false
            }
            throw error
        }
        guard canContinue else { return false }
        // An archived intermediary can still have a reactivated child.
        var frontier = children.filter { $0.parentID == id }
        var seen: Set<String> = [id]
        var discovered: [Session] = []
        var hasActiveDescendants = false
        while let child = frontier.popLast() {
            guard seen.insert(child.id).inserted, !isMissing(child.id) else { continue }
            discovered.append(child)
            if child.isArchived, !result.archived.contains(child.id) {
                let nested = try await api.sessionChildren(sessionID: child.id)
                guard canContinue else { return false }
                frontier.append(contentsOf: nested.filter { $0.parentID == child.id })
            } else if !child.isArchived {
                hasActiveDescendants = true
            }
        }
        // Rows still in the buffer count: an event may have just reported a new child.
        let isNewlyVisibleChild = { (row: Session) in
            row.parentID.map(seen.contains) == true && !row.isArchived && !self.approvedIDs.contains(row.id)
        }
        if hasActiveDescendants || state.sessions.contains(where: isNewlyVisibleChild)
            || state.bufferedSessionUpdates.contains(where: isNewlyVisibleChild) {
            for child in discovered where !child.isArchived || !state.sessions.contains(where: { $0.id == child.id }) {
                state.applySessionUpdate(child)
            }
            result.foundMoreChildren = true
            blockAncestors(of: id)
            return false
        }
        let updated: Session
        do {
            updated = try await api.updateSessionArchived(sessionID: id, archived: timestamp)
        } catch where state.isSessionNotFoundError(error) {
            guard scopeIsCurrent else { return false }
            noteMissing(id)
            return false
        }
        guard scopeIsCurrent else { return false }
        guard updated.id == id, updated.isArchived, !isMissing(id) else {
            throw SessionArchiveError.unconfirmed
        }
        state.applySessionUpdate(updated)
        return true
    }
}

/// Session rows waiting for one combined list update while a batch runs.
struct SessionUpdateBuffer {
    let scope: SessionArchiveScope
    var users = 1
    private(set) var rows: [String: Session] = [:]
    private var order: [String] = []

    init(scope: SessionArchiveScope) { self.scope = scope }

    var pending: [Session] { order.compactMap { rows[$0] } }

    mutating func add(_ session: Session) {
        if rows.updateValue(session, forKey: session.id) == nil { order.append(session.id) }
    }

    mutating func discard(_ id: String) {
        guard rows.removeValue(forKey: id) != nil else { return }
        order.removeAll { $0 == id }
    }

    mutating func drain() -> [Session] {
        defer { rows = [:]; order = [] }
        return pending
    }
}

extension AppState {
    /// Below URLSession's six connections per host, which the event stream and
    /// the chat's own requests share.
    nonisolated static let archiveConcurrency = 4
    nonisolated static let sessionUpdateFlushInterval = Duration.milliseconds(300)

    var bufferedSessionUpdates: [Session] { sessionUpdateBuffer?.pending ?? [] }

    func beginBufferingSessionUpdates(in scope: SessionArchiveScope) {
        guard sessionUpdateBuffer?.scope == scope else {
            flushBufferedSessionUpdates()
            sessionUpdateBuffer = SessionUpdateBuffer(scope: scope)
            return
        }
        sessionUpdateBuffer?.users += 1
    }

    func endBufferingSessionUpdates(in scope: SessionArchiveScope) {
        // A later batch in another scope may own the buffer by now.
        guard sessionUpdateBuffer?.scope == scope else { return }
        flushBufferedSessionUpdates()
        guard let users = sessionUpdateBuffer?.users else { return }
        if users > 1 { sessionUpdateBuffer?.users -= 1 } else { sessionUpdateBuffer = nil }
    }

    /// Buffered while an archive batch runs in the current scope, else immediate.
    func applySessionUpdate(_ session: Session) {
        if sessionUpdateBuffer?.scope == sessionArchiveScope {
            sessionUpdateBuffer?.add(session)
        } else {
            upsertSession(session)
        }
    }

    func flushBufferedSessionUpdates() {
        guard let scope = sessionUpdateBuffer?.scope,
              let rows = sessionUpdateBuffer?.drain(), !rows.isEmpty,
              isCurrentHostRequest(scope.host) else { return }
        // After a project switch the results still hold for rows on screen,
        // but rows of the old project must not be added to the new list.
        let sameProject = scope == sessionArchiveScope
        var seen = Set<String>()
        var next = sessions.filter { seen.insert($0.id).inserted }
        let indexByID = Dictionary(uniqueKeysWithValues: next.enumerated().map { ($1.id, $0) })
        var added: [Session] = []
        for row in rows where !sessionScope.confirmedMissingSessionIDs.contains(row.id) {
            if let index = indexByID[row.id] {
                next[index] = row
            } else if sameProject {
                added.append(row)
            }
        }
        // New rows go on top, latest first, as single upserts place them.
        next.insert(contentsOf: added.reversed(), at: 0)
        if next != sessions { sessions = next }
    }
}

enum SessionArchiveError: LocalizedError {
    case unconfirmed

    var errorDescription: String? { L10n.t(.sessionsBatchUnconfirmed) }
}
