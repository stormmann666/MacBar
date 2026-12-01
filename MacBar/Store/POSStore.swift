import Foundation

@MainActor
final class POSStore: ObservableObject {
    @Published private(set) var families: [ProductFamily] = []
    @Published private(set) var products: [Product] = []
    @Published private(set) var positions: [ServicePosition] = []
    @Published private(set) var orders: [Order] = []
    @Published private(set) var businessDays: [BusinessDay] = []
    @Published private(set) var audits: [AuditEvent] = []
    @Published var selectedPositionID: UUID?
    @Published var lastError: String?
    @Published private(set) var isConnected = false
    @Published private(set) var pendingSyncCount = 0
    @Published private(set) var isLoading = true
    @Published private(set) var activePaymentOrderID: UUID?
    @Published private(set) var isOpeningDay = false
    @Published var currentStaff = StaffMember(id: UUID(), name: "Responsable demo", role: .manager)
    @Published private(set) var isAuthenticated = false
    @Published private(set) var authenticationRequired: Bool

    private let repository: any POSRepository
    private var eventTask: Task<Void, Never>?
    private var knownPositions: [ServicePosition] = []

    init(repository: any POSRepository) {
        self.repository = repository
        authenticationRequired = repository.authenticationRequired
        DebugLog.message("Store", "Inicializado (authenticationRequired=\(authenticationRequired))")
    }

    deinit { eventTask?.cancel() }

    var openDay: BusinessDay? {
        businessDays.filter(\.isOpen).max { $0.openedAt < $1.openedAt }
    }

    var selectedPosition: ServicePosition? {
        positions.first { $0.id == selectedPositionID }
    }

    func start() async {
        DebugLog.message("Store", "Arranque de la aplicación")
        if let staff = await repository.restoredStaff() {
            currentStaff = staff
            isAuthenticated = true
            DebugLog.message("Store", "Sesión restaurada para rol=\(staff.role.rawValue)")
        } else if authenticationRequired {
            DebugLog.message("Store", "Se requiere inicio de sesión")
            isLoading = false
            return
        } else {
            isAuthenticated = true
            DebugLog.message("Store", "Modo demo autenticado automáticamente")
        }
        await reload()
        listenForEvents()
    }

    func refreshAfterActivation() async {
        guard isAuthenticated, !isLoading else { return }
        DebugLog.message("Store", "Aplicación activa; comprobando cambios remotos")
        await reload(showLoader: false)
    }

    func signIn(email: String, password: String) async {
        DebugLog.message("Store", "Petición de inicio de sesión")
        isLoading = true
        defer { isLoading = false }
        do {
            currentStaff = try await repository.signIn(email: email, password: password)
            isAuthenticated = true
            DebugLog.message("Store", "Inicio de sesión completado; cargando datos")
            await reload(showLoader: false)
            listenForEvents()
        } catch {
            DebugLog.error("Store", error, context: "No se pudo completar el inicio de sesión")
            report(error)
        }
    }

    func signOut() async {
        do {
            try await repository.signOut()
            eventTask?.cancel()
            isAuthenticated = false
            isConnected = false
            families = []; products = []; positions = []; knownPositions = []; orders = []; businessDays = []; audits = []
        } catch { report(error) }
    }

    private func listenForEvents() {
        eventTask?.cancel()
        eventTask = Task { [weak self, repository] in
            let stream = await repository.events()
            for await event in stream {
                guard !Task.isCancelled else { return }
                switch event {
                case .changed:
                    DebugLog.message("Realtime", "Cambio recibido; recargando")
                    await self?.reload(showLoader: false)
                case .connection(let connected):
                    DebugLog.message("Realtime", "Estado de conexión=\(connected)")
                    self?.isConnected = connected
                    await self?.refreshPendingSyncCount()
                }
            }
        }
    }

    func reload(showLoader: Bool = true) async {
        DebugLog.message("Store", "Recarga iniciada (loader=\(showLoader))")
        if showLoader { isLoading = true }
        defer { isLoading = false }
        do {
            let value = try await repository.load()
            families = value.families.sorted { $0.sortOrder < $1.sortOrder }
            products = value.products.filter(\.isActive).sorted { $0.name < $1.name }
            knownPositions = value.positions
            positions = value.positions.filter(\.isActive).sorted { $0.sortOrder < $1.sortOrder }
            orders = value.orders
            businessDays = value.businessDays
            audits = value.audits.sorted { $0.createdAt > $1.createdAt }
            DebugLog.message("Store", "Recarga correcta: productos=\(products.count), mesas/puestos=\(positions.count), comandas=\(orders.count), jornadaAbierta=\(openDay != nil)")
        } catch {
            DebugLog.error("Store", error, context: "La recarga falló")
            report(error)
        }
        await refreshPendingSyncCount()
    }

    func order(at positionID: UUID) -> Order? {
        orders.first { $0.positionID == positionID && [.open, .billRequested, .pendingPayment].contains($0.status) }
    }

    func position(for order: Order) -> ServicePosition? {
        knownPositions.first { $0.id == order.positionID }
    }

    func add(_ product: Product, to position: ServicePosition) async {
        DebugLog.message("Order", "Añadir producto solicitado (product=\(product.code), position=\(position.name))")
        guard let day = openDay else {
            DebugLog.message("Order", "Operación bloqueada: no hay jornada abierta")
            report(POSFailure.noOpenDay)
            return
        }
        var order = order(at: position.id) ?? Order(
            id: UUID(), positionID: position.id, openedAt: .now, updatedAt: .now,
            priceTier: position.priceTier, status: .open, lines: [], paymentMethod: nil,
            paidAt: nil, businessDayID: day.id, version: 0
        )
        let price = product.price(for: order.priceTier)
        if let index = order.lines.firstIndex(where: { $0.productID == product.id && $0.unitPrice == price }) {
            order.lines[index].quantity += 1
            order.lines[index].addedAt = .now
        } else {
            order.lines.append(OrderLine(
                id: UUID(), productID: product.id, productCode: product.code, name: product.name,
                quantity: 1, unitPrice: price, preparationGroups: product.preparationGroups, addedAt: .now
            ))
        }
        order.updatedAt = .now
        order.version += 1
        DebugLog.message("Order", "Comanda preparada (order=\(DebugLog.shortID(order.id)), líneas=\(order.lines.count), versión=\(order.version), day=\(DebugLog.shortID(day.id)))")
        await persist(order)
    }

    func addCustom(name: String = "Varios", price: Decimal, to position: ServicePosition) async {
        guard price > 0, let day = openDay else {
            report(openDay == nil ? POSFailure.noOpenDay : POSFailure.emptyOrder)
            return
        }
        var order = order(at: position.id) ?? Order(
            id: UUID(), positionID: position.id, openedAt: .now, updatedAt: .now,
            priceTier: position.priceTier, status: .open, lines: [], paymentMethod: nil,
            paidAt: nil, businessDayID: day.id, version: 0
        )
        order.lines.append(OrderLine(id: UUID(), productID: nil, productCode: "VARIOS", name: name,
                                     quantity: 1, unitPrice: price, preparationGroups: [], addedAt: .now))
        order.updatedAt = .now
        order.version += 1
        await persist(order)
    }

    func removeOne(lineID: UUID, from orderID: UUID, reason: String) async {
        guard var order = orders.first(where: { $0.id == orderID }),
              let index = order.lines.firstIndex(where: { $0.id == lineID }) else { return }
        guard canCorrect(order: order, reason: reason) else { return }
        let removedName = order.lines[index].name
        if order.lines[index].quantity > 1 { order.lines[index].quantity -= 1 }
        else { order.lines.remove(at: index) }
        order.updatedAt = .now
        order.version += 1
        await audit(order: order, action: .itemRemoved, reason: normalizedReason(reason), details: removedName)
        await persist(order)
    }

    func removeLine(lineID: UUID, from orderID: UUID, reason: String) async {
        guard var order = orders.first(where: { $0.id == orderID }),
              let line = order.lines.first(where: { $0.id == lineID }) else { return }
        guard canCorrect(order: order, reason: reason) else { return }
        order.lines.removeAll { $0.id == lineID }
        order.updatedAt = .now
        order.version += 1
        await audit(order: order, action: .lineRemoved, reason: normalizedReason(reason), details: "\(line.quantity) × \(line.name)")
        await persist(order)
    }

    func setStatus(_ status: OrderStatus, orderID: UUID) async {
        guard var order = orders.first(where: { $0.id == orderID }) else { return }
        order.status = status
        order.updatedAt = .now
        order.version += 1
        await persist(order)
    }

    func void(orderID: UUID, reason: String) async {
        guard currentStaff.role == .manager else { report(POSFailure.managerRequired); return }
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { report(POSFailure.reasonRequired); return }
        guard var order = orders.first(where: { $0.id == orderID }) else { return }
        order.status = .voided
        order.updatedAt = .now
        order.version += 1
        await audit(order: order, action: .orderVoided, reason: reason, details: order.total.currencyText)
        await persist(order)
    }

    func move(orderID: UUID, to destinationID: UUID) async {
        guard var source = orders.first(where: { $0.id == orderID }), source.positionID != destinationID else { return }
        let sourcePosition = source.positionID
        if var destination = order(at: destinationID) {
            for line in source.lines {
                if let index = destination.lines.firstIndex(where: { $0.productID == line.productID && $0.unitPrice == line.unitPrice && $0.name == line.name }) {
                    destination.lines[index].quantity += line.quantity
                } else {
                    destination.lines.append(line)
                }
            }
            destination.updatedAt = .now
            destination.version += 1
            source.status = .voided
            source.lines = []
            source.updatedAt = .now
            source.version += 1
            await persist(destination)
            await persist(source)
        } else {
            source.positionID = destinationID
            source.updatedAt = .now
            source.version += 1
            await persist(source)
        }
        await audit(order: source, action: .orderMoved, reason: "Traslado operativo", details: "\(sourcePosition) → \(destinationID)")
        selectedPositionID = destinationID
    }

    func pay(orderID: UUID, method: PaymentMethod) async {
        guard activePaymentOrderID == nil || activePaymentOrderID == orderID else { report(POSFailure.activePayment); return }
        guard var order = orders.first(where: { $0.id == orderID }), !order.lines.isEmpty else { report(POSFailure.emptyOrder); return }
        activePaymentOrderID = orderID
        defer { activePaymentOrderID = nil }
        order.status = .pendingPayment
        order.updatedAt = .now
        await persist(order)
        order.status = .paid
        order.paymentMethod = method
        order.paidAt = .now
        order.updatedAt = .now
        order.version += 1
        await persist(order)
        if var day = businessDays.first(where: { $0.id == order.businessDayID }) {
            day.operationCount += 1
            await persist(day)
        }
    }

    func changePaidOrderPosition(orderID: UUID, to positionID: UUID) async {
        guard var order = editablePaidOrder(id: orderID),
              let position = positions.first(where: { $0.id == positionID }),
              order.positionID != positionID else { return }
        let previousName = self.position(for: order)?.name ?? "Posición"
        order.positionID = positionID
        order.priceTier = position.priceTier
        order.updatedAt = .now
        order.version += 1
        await persist(order)
        await audit(
            order: order,
            action: .salePositionChanged,
            reason: "Corrección desde histórico",
            details: "\(previousName) → \(position.name)"
        )
    }

    func changePaidOrderPayment(orderID: UUID, to method: PaymentMethod) async {
        guard var order = editablePaidOrder(id: orderID), order.paymentMethod != method else { return }
        let previousMethod = order.paymentMethod?.title ?? "Sin indicar"
        order.paymentMethod = method
        order.updatedAt = .now
        order.version += 1
        await persist(order)
        await audit(
            order: order,
            action: .paymentMethodChanged,
            reason: "Corrección desde histórico",
            details: "\(previousMethod) → \(method.title)"
        )
    }

    func addToPaidOrder(_ product: Product, orderID: UUID) async {
        guard var order = editablePaidOrder(id: orderID) else { return }
        let price = product.price(for: order.priceTier)
        if let index = order.lines.firstIndex(where: { $0.productID == product.id && $0.unitPrice == price }) {
            order.lines[index].quantity += 1
            order.lines[index].addedAt = .now
        } else {
            order.lines.append(OrderLine(
                id: UUID(), productID: product.id, productCode: product.code, name: product.name,
                quantity: 1, unitPrice: price, preparationGroups: product.preparationGroups, addedAt: .now
            ))
        }
        order.updatedAt = .now
        order.version += 1
        await persist(order)
        await audit(
            order: order,
            action: .itemAdded,
            reason: "Corrección desde histórico",
            details: "1 × \(product.name)"
        )
    }

    func removeOneFromPaidOrder(lineID: UUID, orderID: UUID) async {
        guard var order = editablePaidOrder(id: orderID),
              let index = order.lines.firstIndex(where: { $0.id == lineID }) else { return }
        let removedName = order.lines[index].name
        if order.lines[index].quantity > 1 {
            order.lines[index].quantity -= 1
        } else {
            order.lines.remove(at: index)
        }
        order.updatedAt = .now
        order.version += 1
        await persist(order)
        await audit(
            order: order,
            action: .itemRemoved,
            reason: "Corrección desde histórico",
            details: "1 × \(removedName)"
        )
    }

    func removeLineFromPaidOrder(lineID: UUID, orderID: UUID) async {
        guard var order = editablePaidOrder(id: orderID),
              let line = order.lines.first(where: { $0.id == lineID }) else { return }
        order.lines.removeAll { $0.id == lineID }
        order.updatedAt = .now
        order.version += 1
        await persist(order)
        await audit(
            order: order,
            action: .lineRemoved,
            reason: "Corrección desde histórico",
            details: "\(line.quantity) × \(line.name)"
        )
    }

    func openNewDay() async {
        guard !isOpeningDay else {
            DebugLog.message("Day", "Abrir jornada ignorado: ya hay una apertura en curso")
            return
        }
        guard openDay == nil else {
            DebugLog.message("Day", "Abrir jornada ignorado: ya existe una jornada abierta")
            return
        }
        isOpeningDay = true
        defer { isOpeningDay = false }

        DebugLog.message("Day", "Comprobando jornadas remotas antes de abrir")
        await reload(showLoader: false)
        guard openDay == nil else {
            DebugLog.message("Day", "La recarga encontró una jornada ya abierta")
            return
        }

        let businessDate = BusinessRules.businessDate(for: .now)
        DebugLog.message("Day", "Abriendo o recuperando la jornada de la fecha comercial actual")
        do {
            let day = try await repository.openDay(for: businessDate)
            businessDays.removeAll { $0.id == day.id }
            businessDays.append(day)
            DebugLog.message("Day", "Jornada disponible (day=\(DebugLog.shortID(day.id)))")
            await refreshPendingSyncCount()
        } catch {
            DebugLog.error("Day", error, context: "No se pudo abrir o recuperar la jornada")
            report(error)
        }
    }

    func closeDay() async {
        guard let day = openDay else { return }
        let hasPending = orders.contains { $0.businessDayID == day.id && [.open, .billRequested, .pendingPayment].contains($0.status) }
        guard !hasPending else { report(POSFailure.openOrdersRemain); return }
        guard currentStaff.role == .manager else { report(POSFailure.managerRequired); return }
        do {
            let closedDay = try await repository.close(day: day)
            businessDays.removeAll { $0.id == closedDay.id }
            businessDays.append(closedDay)
            DebugLog.message("Day", "Jornada cerrada y trasladada al histórico (day=\(DebugLog.shortID(closedDay.id)))")
            await refreshPendingSyncCount()
        } catch {
            DebugLog.error("Day", error, context: "No se pudo cerrar la jornada")
            report(error)
        }
    }

    private func canCorrect(order: Order, reason: String) -> Bool {
        if BusinessRules.requiresManager(for: order), currentStaff.role != .manager {
            report(POSFailure.managerRequired); return false
        }
        if BusinessRules.requiresManager(for: order), reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            report(POSFailure.reasonRequired); return false
        }
        return true
    }

    private func editablePaidOrder(id: UUID) -> Order? {
        guard let order = orders.first(where: { $0.id == id }),
              order.status == .paid,
              order.businessDayID == openDay?.id else {
            report(POSFailure.saleNotEditable)
            return nil
        }
        return order
    }

    private func normalizedReason(_ reason: String) -> String {
        reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Corrección durante la toma" : reason
    }

    private func audit(order: Order, action: AuditAction, reason: String, details: String) async {
        let event = AuditEvent(id: UUID(), orderID: order.id, action: action, actorID: currentStaff.id,
                               actorName: currentStaff.name, reason: reason, createdAt: .now, details: details)
        do {
            try await repository.save(audit: event)
            audits.insert(event, at: 0)
            await refreshPendingSyncCount()
        } catch { report(error) }
    }

    private func persist(_ order: Order) async {
        DebugLog.message("Store", "Persistiendo comanda (order=\(DebugLog.shortID(order.id)))")
        do {
            try await repository.save(order: order)
            orders.removeAll { $0.id == order.id }
            orders.append(order)
            DebugLog.message("Store", "Comanda persistida y aplicada al estado local (order=\(DebugLog.shortID(order.id)))")
            await refreshPendingSyncCount()
        } catch {
            DebugLog.error("Store", error, context: "No se pudo persistir la comanda")
            report(error)
        }
    }

    private func persist(_ day: BusinessDay) async {
        DebugLog.message("Store", "Persistiendo jornada (day=\(DebugLog.shortID(day.id)))")
        do {
            try await repository.save(day: day)
            businessDays.removeAll { $0.id == day.id }
            businessDays.append(day)
            DebugLog.message("Store", "Jornada persistida y aplicada al estado local")
            await refreshPendingSyncCount()
        } catch {
            DebugLog.error("Store", error, context: "No se pudo persistir la jornada")
            report(error)
        }
    }

    private func report(_ error: Error) {
        DebugLog.error("UI", error, context: "Mostrando aviso al usuario")
        lastError = error.localizedDescription
    }

    private func refreshPendingSyncCount() async {
        pendingSyncCount = await repository.pendingMutationCount()
        if pendingSyncCount > 0 { isConnected = false }
    }
}
