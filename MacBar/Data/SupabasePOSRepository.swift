import Foundation
import Supabase

struct SupabaseConfiguration: Sendable {
    let url: URL
    let key: String

    static var current: SupabaseConfiguration? {
        let environment = ProcessInfo.processInfo.environment
        let rawURL = environment["SUPABASE_URL"] ?? Bundle.main.object(forInfoDictionaryKey: "SUPABASE_URL") as? String
        let rawKey = environment["SUPABASE_ANON_KEY"] ?? Bundle.main.object(forInfoDictionaryKey: "SUPABASE_ANON_KEY") as? String
        guard let rawURL, let url = URL(string: rawURL), let rawKey,
              !rawURL.contains("YOUR_PROJECT"), !rawKey.isEmpty, !rawKey.contains("YOUR_") else { return nil }
        return SupabaseConfiguration(url: url, key: rawKey)
    }
}

final class SupabasePOSRepository: POSRepository, @unchecked Sendable {
    let authenticationRequired = true
    private let client: SupabaseClient
    private let decoder = DatabaseDate.decoder
    private let encoder = DatabaseDate.encoder
    private let lock = NSLock()
    private var channel: RealtimeChannelV2?

    init(configuration: SupabaseConfiguration) {
        client = SupabaseClient(supabaseURL: configuration.url, supabaseKey: configuration.key)
    }

    func restoredStaff() async -> StaffMember? {
        guard let session = try? await client.auth.session else { return nil }
        return try? await profile(for: session.user.id)
    }

    func signIn(email: String, password: String) async throws -> StaffMember {
        let session = try await client.auth.signIn(email: email, password: password)
        return try await profile(for: session.user.id)
    }

    func signOut() async throws { try await client.auth.signOut() }

    private func profile(for id: UUID) async throws -> StaffMember {
        let row: ProfileRow = try await client.from("profiles").select().eq("id", value: id).single().execute().value
        return row.model
    }

    func load() async throws -> POSSnapshot {
        async let familyRows: [FamilyRow] = client.from("families").select().order("sort_order").execute().value
        async let productRows: [ProductRow] = client.from("products").select().eq("is_active", value: true).execute().value
        async let positionRows: [PositionRow] = client.from("service_positions").select().eq("is_active", value: true).order("sort_order").execute().value
        async let orderRows: [OrderRow] = client.from("orders").select("*, order_lines(*)").order("updated_at", ascending: false).execute().value
        async let dayRows: [BusinessDayRow] = client.from("business_days").select().order("opened_at", ascending: false).limit(60).execute().value
        async let auditRows: [AuditRow] = client.from("audit_events").select().order("created_at", ascending: false).limit(200).execute().value

        let (families, products, positions, orders, days, audits) = try await (familyRows, productRows, positionRows, orderRows, dayRows, auditRows)
        return POSSnapshot(
            families: families.map(\.model), products: products.map(\.model), positions: positions.map(\.model),
            orders: try orders.map { try $0.model(using: decoder) },
            businessDays: try days.map { try $0.model(using: decoder) },
            audits: try audits.map { try $0.model(using: decoder) }
        )
    }

    func save(order: Order) async throws {
        let payload = try encoder.encode(order)
        let json = try JSONSerialization.jsonObject(with: payload)
        let encodable = try AnyJSON(json)
        try await client.rpc("save_order", params: ["payload": encodable]).execute()
    }

    func save(day: BusinessDay) async throws {
        try await client.from("business_days").upsert(BusinessDayRow(day, encoder: encoder)).execute()
    }

    func save(audit: AuditEvent) async throws {
        try await client.from("audit_events").insert(AuditRow(audit, encoder: encoder)).execute()
    }

    func events() async -> AsyncStream<RepositoryEvent> {
        AsyncStream { continuation in
            Task { [weak self] in await self?.subscribe(continuation) }
        }
    }

    private func subscribe(_ continuation: AsyncStream<RepositoryEvent>.Continuation) async {
        let channel = client.channel("macbar-live")
        lock.withLock { self.channel = channel }
        let tables = ["orders", "order_lines", "business_days", "products", "service_positions", "audit_events"]
        let streams = tables.map { channel.postgresChange(AnyAction.self, schema: "public", table: $0) }
        for stream in streams {
            Task {
                for await _ in stream { continuation.yield(.changed) }
            }
        }
        do {
            try await channel.subscribeWithError()
            continuation.yield(.connection(true))
        } catch {
            continuation.yield(.connection(false))
        }
        continuation.onTermination = { [weak self] _ in
            Task {
                if let channel = self?.lock.withLock({ self?.channel }) { await channel.unsubscribe() }
            }
        }
    }
}

private enum DatabaseDate {
    private static func formatter() -> ISO8601DateFormatter {
        let value = ISO8601DateFormatter()
        value.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return value
    }
    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            if let date = formatter().date(from: value) ?? ISO8601DateFormatter().date(from: value) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Fecha ISO-8601 inválida")
        }
        return decoder
    }
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(formatter().string(from: date))
        }
        return encoder
    }
}

private struct FamilyRow: Codable {
    let id: UUID, name: String, colorHex: String
    let sortOrder: Int
    enum CodingKeys: String, CodingKey { case id, name; case colorHex = "color_hex"; case sortOrder = "sort_order" }
    var model: ProductFamily { ProductFamily(id: id, name: name, sortOrder: sortOrder, colorHex: colorHex) }
}

private struct ProfileRow: Codable {
    let id: UUID
    let displayName: String
    let role: StaffRole
    enum CodingKeys: String, CodingKey { case id, role; case displayName = "display_name" }
    var model: StaffMember { StaffMember(id: id, name: displayName, role: role) }
}

private struct ProductRow: Codable {
    let id: UUID, code: String, name: String, familyId: UUID
    let barPrice: Decimal, tablePrice: Decimal
    let preparationGroups: [String]
    let isActive: Bool
    enum CodingKeys: String, CodingKey {
        case id, code, name; case familyId = "family_id"; case barPrice = "bar_price"; case tablePrice = "table_price"
        case preparationGroups = "preparation_groups"; case isActive = "is_active"
    }
    var model: Product { Product(id: id, code: code, name: name, familyID: familyId, barPrice: barPrice, tablePrice: tablePrice, preparationGroups: preparationGroups, isActive: isActive) }
}

private struct PositionRow: Codable {
    let id: UUID, name: String, area: ServiceArea, priceTier: PriceTier
    let sortOrder: Int, isActive: Bool
    enum CodingKeys: String, CodingKey { case id, name, area; case priceTier = "price_tier"; case sortOrder = "sort_order"; case isActive = "is_active" }
    var model: ServicePosition { ServicePosition(id: id, name: name, area: area, priceTier: priceTier, sortOrder: sortOrder, isActive: isActive) }
}

private struct OrderRow: Codable {
    let id: UUID, positionId: UUID, businessDayId: UUID
    let openedAt: String, updatedAt: String
    let priceTier: PriceTier, status: OrderStatus
    let paymentMethod: PaymentMethod?, paidAt: String?
    let version: Int
    let orderLines: [OrderLineRow]
    enum CodingKeys: String, CodingKey {
        case id, status, version; case positionId = "position_id"; case businessDayId = "business_day_id"
        case openedAt = "opened_at"; case updatedAt = "updated_at"; case priceTier = "price_tier"
        case paymentMethod = "payment_method"; case paidAt = "paid_at"; case orderLines = "order_lines"
    }
    func model(using decoder: JSONDecoder) throws -> Order {
        Order(id: id, positionID: positionId, openedAt: try decoder.date(openedAt), updatedAt: try decoder.date(updatedAt),
              priceTier: priceTier, status: status, lines: try orderLines.map { try $0.model(using: decoder) },
              paymentMethod: paymentMethod, paidAt: try paidAt.map(decoder.date), businessDayID: businessDayId, version: version)
    }
}

private struct OrderLineRow: Codable {
    let id: UUID, productId: UUID?
    let productCode: String, name: String, quantity: Int, unitPrice: Decimal
    let preparationGroups: [String], addedAt: String
    enum CodingKeys: String, CodingKey {
        case id, name, quantity; case productId = "product_id"; case productCode = "product_code"; case unitPrice = "unit_price"
        case preparationGroups = "preparation_groups"; case addedAt = "added_at"
    }
    func model(using decoder: JSONDecoder) throws -> OrderLine {
        OrderLine(id: id, productID: productId, productCode: productCode, name: name, quantity: quantity,
                  unitPrice: unitPrice, preparationGroups: preparationGroups, addedAt: try decoder.date(addedAt))
    }
}

private struct BusinessDayRow: Codable {
    let id: UUID, businessDate: String, openedAt: String, closedAt: String?
    let operationCount: Int
    enum CodingKeys: String, CodingKey { case id; case businessDate = "business_date"; case openedAt = "opened_at"; case closedAt = "closed_at"; case operationCount = "operation_count" }
    init(_ value: BusinessDay, encoder: JSONEncoder) {
        id = value.id
        businessDate = value.businessDate.formatted(.iso8601.year().month().day())
        openedAt = encoder.string(value.openedAt)
        closedAt = value.closedAt.map(encoder.string)
        operationCount = value.operationCount
    }
    func model(using decoder: JSONDecoder) throws -> BusinessDay {
        let pieces = businessDate.split(separator: "-").compactMap { Int($0) }
        let date: Date
        if pieces.count == 3,
           let parsed = Calendar(identifier: .gregorian).date(from: DateComponents(year: pieces[0], month: pieces[1], day: pieces[2])) {
            date = parsed
        } else {
            date = try decoder.date(openedAt)
        }
        return BusinessDay(id: id, businessDate: date, openedAt: try decoder.date(openedAt), closedAt: try closedAt.map(decoder.date), operationCount: operationCount)
    }
}

private struct AuditRow: Codable {
    let id: UUID, orderId: UUID, action: AuditAction, actorId: UUID, actorName: String, reason: String, createdAt: String, details: String
    enum CodingKeys: String, CodingKey { case id, action, reason, details; case orderId = "order_id"; case actorId = "actor_id"; case actorName = "actor_name"; case createdAt = "created_at" }
    init(_ value: AuditEvent, encoder: JSONEncoder) {
        id = value.id; orderId = value.orderID; action = value.action; actorId = value.actorID; actorName = value.actorName
        reason = value.reason; createdAt = encoder.string(value.createdAt); details = value.details
    }
    func model(using decoder: JSONDecoder) throws -> AuditEvent {
        AuditEvent(id: id, orderID: orderId, action: action, actorID: actorId, actorName: actorName, reason: reason, createdAt: try decoder.date(createdAt), details: details)
    }
}

private extension JSONDecoder {
    func date(_ string: String) throws -> Date { try decode(Date.self, from: JSONEncoder().encode(string)) }
}

private extension JSONEncoder {
    func string(_ date: Date) -> String {
        let data = try! encode(date)
        return try! JSONDecoder().decode(String.self, from: data)
    }
}

private extension AnyJSON {
    init(_ value: Any) throws {
        switch value {
        case let value as String: self = .string(value)
        case let value as Bool: self = .bool(value)
        case let value as NSNumber: self = .double(value.doubleValue)
        case is NSNull: self = .null
        case let value as [Any]: self = .array(try value.map(AnyJSON.init))
        case let value as [String: Any]: self = .object(try value.mapValues(AnyJSON.init))
        default: throw POSFailure.sync("No se pudo codificar la comanda para Supabase.")
        }
    }
}
