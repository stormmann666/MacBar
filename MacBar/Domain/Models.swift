import Foundation

enum ServiceArea: String, Codable, CaseIterable, Identifiable, Sendable {
    case tables = "Mesas"
    case bar = "Barra"
    case other = "Otras"
    var id: String { rawValue }
}
enum PriceTier: String, Codable, Sendable {
    case bar
    case table
}
enum OrderStatus: String, Codable, CaseIterable, Sendable {
    case open
    case billRequested = "bill_requested"
    case pendingPayment = "pending_payment"
    case paid
    case voided

    var title: String {
        switch self {
        case .open: "Abierta"
        case .billRequested: "Cuenta solicitada"
        case .pendingPayment: "Pendiente de cobro"
        case .paid: "Pagada"
        case .voided: "Anulada"
        }
    }
}
enum PaymentMethod: String, Codable, CaseIterable, Identifiable, Sendable {
    case cash
    case card
    var id: String { rawValue }
    var title: String { self == .cash ? "Efectivo" : "Tarjeta" }
    var symbol: String { self == .cash ? "banknote" : "creditcard" }
}
enum StaffRole: String, Codable, Sendable {
    case service
    case manager
    var title: String { self == .service ? "Servicio" : "Responsable" }
}
struct StaffMember: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var role: StaffRole
}

struct ProductFamily: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var sortOrder: Int
    var colorHex: String
}

struct Product: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var code: String
    var name: String
    var familyID: UUID
    var barPrice: Decimal
    var tablePrice: Decimal
    var preparationGroups: [String]
    var isActive: Bool = true

    func price(for tier: PriceTier) -> Decimal {
        tier == .table ? tablePrice : barPrice
    }
}

struct ServicePosition: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var area: ServiceArea
    var priceTier: PriceTier
    var sortOrder: Int
    var isActive: Bool = true
}

struct OrderLine: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let productID: UUID?
    var productCode: String
    var name: String
    var quantity: Int
    var unitPrice: Decimal
    var preparationGroups: [String]
    var addedAt: Date

    var amount: Decimal { unitPrice * Decimal(quantity) }
}

struct Order: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var positionID: UUID
    var openedAt: Date
    var updatedAt: Date
    var priceTier: PriceTier
    var status: OrderStatus
    var lines: [OrderLine]
    var paymentMethod: PaymentMethod?
    var paidAt: Date?
    var businessDayID: UUID
    var version: Int

    var total: Decimal { lines.reduce(0) { $0 + $1.amount } }
    var itemCount: Int { lines.reduce(0) { $0 + $1.quantity } }
}

struct BusinessDay: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var businessDate: Date
    var openedAt: Date
    var closedAt: Date?
    var operationCount: Int
    var isOpen: Bool { closedAt == nil }
}

enum AuditAction: String, Codable, Sendable {
    case itemRemoved = "item_removed"
    case lineRemoved = "line_removed"
    case orderVoided = "order_voided"
    case saleExcluded = "sale_excluded"
    case saleRestored = "sale_restored"
    case orderMoved = "order_moved"
    case itemAdded = "item_added"
    case paymentMethodChanged = "payment_method_changed"
    case salePositionChanged = "sale_position_changed"
}

struct AuditEvent: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let orderID: UUID
    let action: AuditAction
    let actorID: UUID
    let actorName: String
    let reason: String
    let createdAt: Date
    let details: String
}

extension Decimal {
    static func * (lhs: Decimal, rhs: Decimal) -> Decimal {
        var lhs = lhs, rhs = rhs, result = Decimal()
        NSDecimalMultiply(&result, &lhs, &rhs, .bankers)
        return result
    }

    var currencyText: String {
        formatted(.currency(code: "EUR").locale(Locale(identifier: "es_ES")))
    }
}
