import Foundation

actor DemoPOSRepository: POSRepository {
    private var snapshot = DemoData.snapshot()
    nonisolated let authenticationRequired = false

    func restoredStaff() async -> StaffMember? { StaffMember(id: UUID(), name: "Responsable demo", role: .manager) }
    func signIn(email: String, password: String) async throws -> StaffMember { StaffMember(id: UUID(), name: "Responsable demo", role: .manager) }
    func signOut() async throws {}

    func load() async throws -> POSSnapshot { snapshot }

    func openDay(for businessDate: Date, preferredID: UUID) async throws -> BusinessDay {
        if let index = snapshot.businessDays.firstIndex(where: {
            Calendar.current.isDate($0.businessDate, inSameDayAs: businessDate)
        }) {
            guard snapshot.businessDays[index].isOpen else {
                throw POSFailure.businessDayAlreadyExists
            }
            return snapshot.businessDays[index]
        }
        let day = BusinessDay(id: preferredID, businessDate: businessDate, openedAt: .now, closedAt: nil, operationCount: 0)
        snapshot.businessDays.append(day)
        return day
    }

    func close(day: BusinessDay) async throws -> BusinessDay {
        guard let index = snapshot.businessDays.firstIndex(where: { $0.id == day.id }) else {
            throw POSFailure.sync("No se ha encontrado la jornada que se quiere cerrar.")
        }
        let hasPending = snapshot.orders.contains {
            $0.businessDayID == day.id && [.open, .billRequested, .pendingPayment].contains($0.status)
        }
        guard !hasPending else { throw POSFailure.openOrdersRemain }
        snapshot.businessDays[index].closedAt = .now
        return snapshot.businessDays[index]
    }

    func save(order: Order) async throws {
        snapshot.orders.removeAll { $0.id == order.id }
        snapshot.orders.append(order)
    }

    func save(day: BusinessDay) async throws {
        snapshot.businessDays.removeAll { $0.id == day.id }
        snapshot.businessDays.append(day)
    }

    func save(audit: AuditEvent) async throws { snapshot.audits.append(audit) }
    func events() async -> AsyncStream<RepositoryEvent> { AsyncStream { _ in } }
}

enum DemoData {
    static let drinks = UUID(uuidString: "00000000-0000-0000-0000-000000000101")!
    static let tapas = UUID(uuidString: "00000000-0000-0000-0000-000000000102")!
    static let wines = UUID(uuidString: "00000000-0000-0000-0000-000000000103")!

    static func snapshot(now: Date = .now) -> POSSnapshot {
        let families = [
            ProductFamily(id: drinks, name: "Refrescos", sortOrder: 0, colorHex: "4F8EF7"),
            ProductFamily(id: tapas, name: "Tapas", sortOrder: 1, colorHex: "F59E52"),
            ProductFamily(id: wines, name: "Vinos", sortOrder: 2, colorHex: "A45A72")
        ]
        let products = [
            Product(id: UUID(), code: "REF-001", name: "Coca-Cola", familyID: drinks, barPrice: 2.20, tablePrice: 2.50, preparationGroups: ["Bebidas"]),
            Product(id: UUID(), code: "REF-002", name: "Agua mineral", familyID: drinks, barPrice: 1.50, tablePrice: 1.80, preparationGroups: ["Bebidas"]),
            Product(id: UUID(), code: "TAP-001", name: "Tortilla", familyID: tapas, barPrice: 3.20, tablePrice: 3.60, preparationGroups: ["Zona fría"]),
            Product(id: UUID(), code: "TAP-002", name: "Croquetas", familyID: tapas, barPrice: 5.50, tablePrice: 6.00, preparationGroups: ["Freidora"]),
            Product(id: UUID(), code: "VIN-001", name: "Copa de Rioja", familyID: wines, barPrice: 2.80, tablePrice: 3.20, preparationGroups: ["Bebidas"]),
            Product(id: UUID(), code: "VIN-002", name: "Botella Albariño", familyID: wines, barPrice: 16.00, tablePrice: 18.00, preparationGroups: ["Bebidas"])
        ]
        var positions: [ServicePosition] = (1...8).map {
            ServicePosition(id: UUID(), name: "Mesa \($0)", area: .tables, priceTier: .table, sortOrder: $0)
        }
        positions += (1...5).map {
            ServicePosition(id: UUID(), name: "Barra \($0)", area: .bar, priceTier: .bar, sortOrder: 100 + $0)
        }
        let day = BusinessDay(id: UUID(), businessDate: BusinessRules.businessDate(for: now), openedAt: now, closedAt: nil, operationCount: 0)
        return POSSnapshot(families: families, products: products, positions: positions, orders: [], businessDays: [day], audits: [])
    }
}
