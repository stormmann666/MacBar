import Foundation

struct POSSnapshot: Sendable {
    var families: [ProductFamily]
    var products: [Product]
    var positions: [ServicePosition]
    var orders: [Order]
    var businessDays: [BusinessDay]
    var audits: [AuditEvent]
}
enum RepositoryEvent: Sendable {
    case changed
    case connection(Bool)
}
protocol POSRepository: Sendable {
    var authenticationRequired: Bool { get }
    func restoredStaff() async -> StaffMember?
    func signIn(email: String, password: String) async throws -> StaffMember
    func signOut() async throws
    func load() async throws -> POSSnapshot
    func openDay(for businessDate: Date) async throws -> BusinessDay
    func close(day: BusinessDay) async throws -> BusinessDay
    func save(order: Order) async throws
    func save(day: BusinessDay) async throws
    func save(audit: AuditEvent) async throws
    func events() async -> AsyncStream<RepositoryEvent>
}
enum RepositoryFactory {
    static func make() -> any POSRepository {
        if let configuration = SupabaseConfiguration.current {
            DebugLog.message("Repository", "Usando Supabase (host=\(configuration.url.host ?? "desconocido"))")
            return SupabasePOSRepository(configuration: configuration)
        }
        DebugLog.message("Repository", "Configuración de Supabase ausente o inválida; usando modo demo")
        return DemoPOSRepository()
    }
}
