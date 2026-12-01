import Foundation

/// Añade una copia local duradera y una cola de salida al repositorio remoto.
/// Las mutaciones se escriben primero en disco y conservan sus UUID/versiones al
/// reintentarse, de modo que un cobro confirmado dos veces no crea otra venta.
actor OfflinePOSRepository: POSRepository {
    nonisolated let authenticationRequired: Bool

    private let remote: any POSRepository
    private let storageURL: URL
    private var state: OfflineRepositoryState
    private var isFlushing = false
    private var needsConnectivityProbe: Bool

    init(remote: any POSRepository, storageURL: URL? = nil) {
        self.remote = remote
        authenticationRequired = remote.authenticationRequired
        self.storageURL = storageURL ?? Self.defaultStorageURL()
        let restored = Self.restore(from: self.storageURL)
        state = restored
        needsConnectivityProbe = !restored.pending.isEmpty
        DebugLog.message(
            "Offline",
            "Estado restaurado (cache=\(restored.snapshot != nil), pendientes=\(restored.pending.count))"
        )
    }

    func restoredStaff() async -> StaffMember? {
        if let staff = await remote.restoredStaff() {
            state.staff = staff
            try? persistState()
            return staff
        }
        guard let cached = state.staff else { return nil }
        needsConnectivityProbe = true
        DebugLog.message("Offline", "Usando perfil local para arrancar sin conexión")
        return cached
    }

    func signIn(email: String, password: String) async throws -> StaffMember {
        let staff = try await remote.signIn(email: email, password: password)
        state.staff = staff
        try persistState()
        return staff
    }

    func signOut() async throws {
        // No se borra la única copia de ventas todavía no enviadas.
        try await flushPending()
        try await remote.signOut()
        state = OfflineRepositoryState()
        needsConnectivityProbe = false
        try persistState()
    }

    func load() async throws -> POSSnapshot {
        // Una notificación Realtime puede llegar mientras su propia mutación sigue
        // confirmándose. En ese instante la copia local es la fuente más reciente.
        if isFlushing, let snapshot = state.snapshot { return snapshot }
        do {
            try await flushPending()
            let snapshot = try await remote.load()
            state.snapshot = snapshot
            needsConnectivityProbe = false
            try persistState()
            return snapshot
        } catch {
            guard isConnectivityError(error), let snapshot = state.snapshot else { throw error }
            needsConnectivityProbe = true
            DebugLog.message("Offline", "Sin red; usando la copia local")
            return snapshot
        }
    }

    func openDay(for businessDate: Date, preferredID: UUID) async throws -> BusinessDay {
        if let existing = state.snapshot?.businessDays.first(where: {
            Calendar.current.isDate($0.businessDate, inSameDayAs: businessDate)
        }) {
            guard existing.isOpen else { throw POSFailure.businessDayAlreadyExists }
            return existing
        }

        let day = BusinessDay(
            id: preferredID,
            businessDate: businessDate,
            openedAt: .now,
            closedAt: nil,
            operationCount: 0
        )
        ensureSnapshotExists()
        upsert(day: day)
        try enqueue(.openDay(businessDate: businessDate, preferredID: preferredID))
        try await attemptImmediateSync()
        return state.snapshot?.businessDays.first(where: {
            Calendar.current.isDate($0.businessDate, inSameDayAs: businessDate)
        }) ?? day
    }

    func close(day: BusinessDay) async throws -> BusinessDay {
        var closed = day
        closed.closedAt = .now
        ensureSnapshotExists()
        upsert(day: closed)
        try enqueue(.closeDay(closed))
        try await attemptImmediateSync()
        return state.snapshot?.businessDays.first(where: { $0.id == closed.id }) ?? closed
    }

    func save(order: Order) async throws {
        ensureSnapshotExists()
        upsert(order: order)
        try enqueue(.saveOrder(order))
        try await attemptImmediateSync()
    }

    func save(day: BusinessDay) async throws {
        ensureSnapshotExists()
        upsert(day: day)
        try enqueue(.saveDay(day))
        try await attemptImmediateSync()
    }

    func save(audit: AuditEvent) async throws {
        ensureSnapshotExists()
        upsert(audit: audit)
        try enqueue(.saveAudit(audit))
        try await attemptImmediateSync()
    }

    func pendingMutationCount() async -> Int { state.pending.count }

    func events() async -> AsyncStream<RepositoryEvent> {
        let upstream = await remote.events()
        return AsyncStream { continuation in
            let upstreamTask = Task { [weak self] in
                for await event in upstream {
                    guard let self, !Task.isCancelled else { return }
                    await self.handleRemoteEvent(event, continuation: continuation)
                }
            }
            let retryTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard let self, !Task.isCancelled else { return }
                    await self.retrySynchronizationIfNeeded(continuation: continuation)
                }
            }
            continuation.onTermination = { _ in
                upstreamTask.cancel()
                retryTask.cancel()
            }
        }
    }

    private func handleRemoteEvent(
        _ event: RepositoryEvent,
        continuation: AsyncStream<RepositoryEvent>.Continuation
    ) async {
        switch event {
        case .connection(false):
            needsConnectivityProbe = true
            continuation.yield(.connection(false))
        case .connection(true):
            do {
                try await synchronizeFromRemote()
                continuation.yield(.connection(true))
                continuation.yield(.changed)
            } catch {
                needsConnectivityProbe = true
                continuation.yield(.connection(false))
            }
        case .changed:
            do {
                try await synchronizeFromRemote()
                continuation.yield(.changed)
            } catch {
                if isConnectivityError(error) {
                    needsConnectivityProbe = true
                    continuation.yield(.connection(false))
                } else {
                    DebugLog.error("Offline", error, context: "No se pudo reconciliar el cambio remoto")
                }
            }
        }
    }

    private func retrySynchronizationIfNeeded(
        continuation: AsyncStream<RepositoryEvent>.Continuation
    ) async {
        guard needsConnectivityProbe || !state.pending.isEmpty else { return }
        do {
            try await synchronizeFromRemote()
            continuation.yield(.connection(true))
            continuation.yield(.changed)
        } catch {
            if !isConnectivityError(error) {
                DebugLog.error("Offline", error, context: "La cola contiene una operación rechazada")
            }
        }
    }

    private func synchronizeFromRemote() async throws {
        guard !isFlushing else { return }
        try await flushPending()
        let snapshot = try await remote.load()
        state.snapshot = snapshot
        needsConnectivityProbe = false
        try persistState()
    }

    private func attemptImmediateSync() async throws {
        guard !needsConnectivityProbe else { return }
        do {
            try await flushPending()
        } catch {
            if isConnectivityError(error) {
                needsConnectivityProbe = true
                DebugLog.message("Offline", "Operación guardada en la cola local")
                return
            }
            throw error
        }
    }

    private func flushPending() async throws {
        guard !isFlushing else { return }
        isFlushing = true
        defer { isFlushing = false }

        while let operation = state.pending.first {
            do {
                try await execute(operation.mutation)
                state.pending.removeAll { $0.id == operation.id }
                try persistState()
            } catch {
                if isConnectivityError(error) { needsConnectivityProbe = true }
                throw error
            }
        }
    }

    private func execute(_ mutation: PendingMutation) async throws {
        switch mutation {
        case .saveOrder(let order):
            try await remote.save(order: order)
        case .saveDay(let day):
            try await remote.save(day: day)
        case .saveAudit(let audit):
            try await remote.save(audit: audit)
        case .openDay(let businessDate, let preferredID):
            let remoteDay = try await remote.openDay(for: businessDate, preferredID: preferredID)
            if remoteDay.id != preferredID {
                remapBusinessDay(from: preferredID, to: remoteDay.id)
            }
            upsert(day: remoteDay)
        case .closeDay(let day):
            upsert(day: try await remote.close(day: day))
        }
    }

    private func enqueue(_ mutation: PendingMutation) throws {
        let operation = PendingOperation(id: UUID(), createdAt: .now, mutation: mutation)
        state.pending.append(operation)
        try persistState()
    }

    private func ensureSnapshotExists() {
        guard state.snapshot == nil else { return }
        state.snapshot = POSSnapshot(
            families: [], products: [], positions: [], orders: [], businessDays: [], audits: []
        )
    }

    private func upsert(order: Order) {
        state.snapshot?.orders.removeAll { $0.id == order.id }
        state.snapshot?.orders.append(order)
    }

    private func upsert(day: BusinessDay) {
        state.snapshot?.businessDays.removeAll { $0.id == day.id }
        state.snapshot?.businessDays.append(day)
    }

    private func upsert(audit: AuditEvent) {
        state.snapshot?.audits.removeAll { $0.id == audit.id }
        state.snapshot?.audits.append(audit)
    }

    private func remapBusinessDay(from localID: UUID, to remoteID: UUID) {
        guard localID != remoteID else { return }

        if let day = state.snapshot?.businessDays.first(where: { $0.id == localID }) {
            let replacement = BusinessDay(
                id: remoteID,
                businessDate: day.businessDate,
                openedAt: day.openedAt,
                closedAt: day.closedAt,
                operationCount: day.operationCount
            )
            state.snapshot?.businessDays.removeAll { $0.id == localID }
            state.snapshot?.businessDays.append(replacement)
        }
        state.snapshot?.orders = state.snapshot?.orders.map { value in
            var order = value
            if order.businessDayID == localID { order.businessDayID = remoteID }
            return order
        } ?? []
        state.pending = state.pending.map { $0.remappingBusinessDay(from: localID, to: remoteID) }
    }

    private func persistState() throws {
        do {
            let directory = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(state)
            try data.write(to: storageURL, options: [.atomic])
        } catch {
            throw POSFailure.sync("No se ha podido guardar la copia local: \(error.localizedDescription)")
        }
    }

    private static func restore(from url: URL) -> OfflineRepositoryState {
        guard let data = try? Data(contentsOf: url) else { return OfflineRepositoryState() }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(OfflineRepositoryState.self, from: data)
        } catch {
            DebugLog.error("Offline", error, context: "La copia local no se pudo leer")
            return OfflineRepositoryState()
        }
    }

    private static func defaultStorageURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("MacBar", isDirectory: true)
            .appendingPathComponent("offline-state.json")
    }
}

private struct OfflineRepositoryState: Codable, Sendable {
    var snapshot: POSSnapshot? = nil
    var staff: StaffMember? = nil
    var pending: [PendingOperation] = []
}

private struct PendingOperation: Codable, Sendable, Identifiable {
    let id: UUID
    let createdAt: Date
    var mutation: PendingMutation

    func remappingBusinessDay(from localID: UUID, to remoteID: UUID) -> PendingOperation {
        var copy = self
        copy.mutation = mutation.remappingBusinessDay(from: localID, to: remoteID)
        return copy
    }
}

private enum PendingMutation: Codable, Sendable {
    case saveOrder(Order)
    case saveDay(BusinessDay)
    case saveAudit(AuditEvent)
    case openDay(businessDate: Date, preferredID: UUID)
    case closeDay(BusinessDay)

    func remappingBusinessDay(from localID: UUID, to remoteID: UUID) -> PendingMutation {
        switch self {
        case .saveOrder(let value):
            var order = value
            if order.businessDayID == localID { order.businessDayID = remoteID }
            return .saveOrder(order)
        case .saveDay(let value):
            guard value.id == localID else { return self }
            return .saveDay(BusinessDay(
                id: remoteID,
                businessDate: value.businessDate,
                openedAt: value.openedAt,
                closedAt: value.closedAt,
                operationCount: value.operationCount
            ))
        case .openDay(let date, let id):
            return .openDay(businessDate: date, preferredID: id == localID ? remoteID : id)
        case .closeDay(let value):
            guard value.id == localID else { return self }
            return .closeDay(BusinessDay(
                id: remoteID,
                businessDate: value.businessDate,
                openedAt: value.openedAt,
                closedAt: value.closedAt,
                operationCount: value.operationCount
            ))
        case .saveAudit:
            return self
        }
    }
}

private func isConnectivityError(_ error: Error) -> Bool {
    var current: NSError? = error as NSError
    var visited = Set<ObjectIdentifier>()
    while let candidate = current, visited.insert(ObjectIdentifier(candidate)).inserted {
        if candidate.domain == NSURLErrorDomain { return true }
        current = candidate.userInfo[NSUnderlyingErrorKey] as? NSError
    }

    let message = error.localizedDescription.lowercased()
    return [
        "offline", "internet connection", "network connection", "not connected",
        "could not connect", "connection was lost", "timed out", "dns", "host"
    ].contains { message.contains($0) }
}
