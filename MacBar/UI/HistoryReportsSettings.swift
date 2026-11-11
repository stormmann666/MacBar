import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var store: POSStore

    private var openDaySales: [Order] {
        guard let dayID = store.openDay?.id else { return [] }
        return paidOrders(for: dayID).sorted { paymentDate($0) < paymentDate($1) }
    }

    private var openRows: [OpenHistoryRow] {
        var accumulated: Decimal = 0
        return openDaySales.map { sale in
            accumulated += sale.total
            return OpenHistoryRow(order: sale, accumulated: accumulated)
        }
    }

    private var openTotal: Decimal { openDaySales.reduce(0) { $0 + $1.total } }

    private var closedMonths: [ClosedHistoryMonth] {
        let calendar = Calendar.current
        let days = store.businessDays.filter { !$0.isOpen }
        let grouped = Dictionary(grouping: days) { day in
            let components = calendar.dateComponents([.year, .month], from: day.businessDate)
            return HistoryMonthKey(year: components.year ?? 0, month: components.month ?? 0)
        }
        return grouped.map { key, days in
            let sortedDays = days.sorted { $0.businessDate > $1.businessDate }
            return ClosedHistoryMonth(
                key: key,
                days: sortedDays.map { day in
                    ClosedHistoryDay(day: day, orders: paidOrders(for: day.id))
                }
            )
        }
        .sorted { $0.key > $1.key }
    }

    var body: some View {
        List {
            Section {
                if store.openDay == nil {
                    HistoryEmptyRow(title: "No hay una jornada abierta", icon: "lock")
                } else if openRows.isEmpty {
                    HistoryEmptyRow(title: "Todavía no hay comandas cobradas", icon: "receipt")
                } else {
                    ForEach(openRows) { row in
                        HistoryOrderDisclosure(order: row.order, positionName: positionName(for: row.order)) {
                            Text("Acumulado \(row.accumulated.currencyText)")
                        }
                    }
                }
            } header: {
                HistorySectionHeader(title: "Jornada abierta", total: openTotal, count: openDaySales.count)
            } footer: {
                if let day = store.openDay {
                    Text("Jornada del \(day.businessDate.formatted(date: .long, time: .omitted)). Las comandas pasarán al histórico cerrado al cerrar la jornada.")
                }
            }

            Section {
                if closedMonths.isEmpty {
                    HistoryEmptyRow(title: "No hay jornadas cerradas", icon: "archivebox")
                } else {
                    ForEach(closedMonths) { month in
                        DisclosureGroup {
                            ForEach(month.days) { day in
                                DisclosureGroup {
                                    if day.orders.isEmpty {
                                        Text("Sin comandas cobradas")
                                            .foregroundStyle(.secondary)
                                    } else {
                                        ForEach(day.orders) { order in
                                            HistoryOrderDisclosure(order: order, positionName: positionName(for: order))
                                        }
                                    }
                                } label: {
                                    HistoryGroupLabel(
                                        title: day.day.businessDate.formatted(.dateTime.weekday(.wide).day().month(.wide)),
                                        subtitle: "\(day.orders.count) \(day.orders.count == 1 ? "comanda" : "comandas")",
                                        total: day.total
                                    )
                                }
                            }
                        } label: {
                            HistoryGroupLabel(
                                title: month.title,
                                subtitle: "\(month.days.count) \(month.days.count == 1 ? "jornada" : "jornadas")",
                                total: month.total
                            )
                        }
                    }
                }
            } header: {
                Text("Histórico cerrado")
            }
        }
        .listStyle(.inset)
        .navigationTitle("Histórico")
    }

    private func paidOrders(for dayID: UUID) -> [Order] {
        store.orders
            .filter { $0.businessDayID == dayID && $0.status == .paid }
            .sorted { paymentDate($0) > paymentDate($1) }
    }

    private func paymentDate(_ order: Order) -> Date { order.paidAt ?? order.updatedAt }

    private func positionName(for order: Order) -> String {
        store.position(for: order)?.name ?? "Posición"
    }
}

private struct OpenHistoryRow: Identifiable {
    let order: Order
    let accumulated: Decimal
    var id: UUID { order.id }
}

private struct HistoryMonthKey: Hashable, Comparable {
    let year: Int
    let month: Int

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.year == rhs.year ? lhs.month < rhs.month : lhs.year < rhs.year
    }
}

private struct ClosedHistoryDay: Identifiable {
    let day: BusinessDay
    let orders: [Order]
    var id: UUID { day.id }
    var total: Decimal { orders.reduce(0) { $0 + $1.total } }
}

private struct ClosedHistoryMonth: Identifiable {
    let key: HistoryMonthKey
    let days: [ClosedHistoryDay]
    var id: String { "\(key.year)-\(key.month)" }
    var total: Decimal { days.reduce(0) { $0 + $1.total } }
    var title: String {
        var components = DateComponents()
        components.year = key.year
        components.month = key.month
        components.day = 1
        return Calendar.current.date(from: components)?
            .formatted(.dateTime.month(.wide).year())
            .capitalized ?? id
    }
}

private struct HistorySectionHeader: View {
    let title: String
    let total: Decimal
    let count: Int

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(count) · \(total.currencyText)")
                .monospacedDigit()
        }
    }
}

private struct HistoryGroupLabel: View {
    let title: String
    let subtitle: String
    let total: Decimal

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(total.currencyText).font(.headline).monospacedDigit()
        }
    }
}

private struct HistoryOrderDisclosure<Trailing: View>: View {
    let order: Order
    let positionName: String
    @ViewBuilder let trailing: () -> Trailing

    init(order: Order, positionName: String, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.order = order
        self.positionName = positionName
        self.trailing = trailing
    }

    var body: some View {
        DisclosureGroup {
            ForEach(order.lines) { line in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(line.quantity) × \(line.name)")
                        Text("\(line.unitPrice.currencyText) / ud.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(line.amount.currencyText).monospacedDigit()
                }
            }
            LabeledContent("Forma de pago") {
                Label(order.paymentMethod?.title ?? "Sin indicar", systemImage: order.paymentMethod?.symbol ?? "questionmark")
            }
            LabeledContent("Total") {
                Text(order.total.currencyText).fontWeight(.semibold).monospacedDigit()
            }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(positionName).fontWeight(.medium)
                    Text((order.paidAt ?? order.updatedAt).formatted(date: .omitted, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(order.total.currencyText).font(.headline).monospacedDigit()
                    trailing().font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private extension HistoryOrderDisclosure where Trailing == EmptyView {
    init(order: Order, positionName: String) {
        self.init(order: order, positionName: positionName) { EmptyView() }
    }
}

private struct HistoryEmptyRow: View {
    let title: String
    let icon: String

    var body: some View {
        Label(title, systemImage: icon)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 12)
    }
}

struct ReportsView: View {
    @EnvironmentObject private var store: POSStore
    private var sales: [Order] { store.orders.filter { $0.status == .paid && ($0.businessDayID == store.openDay?.id || store.openDay == nil) } }
    private var total: Decimal { sales.reduce(0) { $0 + $1.total } }
    private func amount(_ method: PaymentMethod) -> Decimal { sales.filter { $0.paymentMethod == method }.reduce(0) { $0 + $1.total } }
    private func areaAmount(_ area: ServiceArea) -> Decimal { sales.filter { sale in store.position(for: sale)?.area == area }.reduce(0) { $0 + $1.total } }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 16)], spacing: 16) {
                ReportCard(title: "Venta total", value: total.currencyText, icon: "eurosign.circle")
                ReportCard(title: "Operaciones", value: "\(sales.count)", icon: "number")
                ReportCard(title: "Mesas", value: areaAmount(.tables).currencyText, icon: "table.furniture")
                ReportCard(title: "Barra", value: areaAmount(.bar).currencyText, icon: "rectangle.split.3x1")
                ReportCard(title: "Efectivo", value: amount(.cash).currencyText, icon: "banknote")
                ReportCard(title: "Tarjeta", value: amount(.card).currencyText, icon: "creditcard")
            }.padding()
            VStack(alignment: .leading) {
                Text("Productos vendidos").font(.title2.bold())
                ForEach(productSummary, id: \.name) { row in
                    HStack { Text(row.name); Spacer(); Text("\(row.units) uds."); Text(row.amount.currencyText).frame(width: 110, alignment: .trailing) }
                    Divider()
                }
            }.padding()
        }.navigationTitle("Informe de jornada")
    }

    private var productSummary: [(name: String, units: Int, amount: Decimal)] {
        var values: [String: (Int, Decimal)] = [:]
        for line in sales.flatMap(\.lines) {
            let current = values[line.name, default: (0, 0)]
            values[line.name] = (current.0 + line.quantity, current.1 + line.amount)
        }
        return values.map { ($0.key, $0.value.0, $0.value.1) }.sorted { $0.2 > $1.2 }
    }
}

private struct ReportCard: View {
    let title: String, value: String, icon: String
    var body: some View {
        HStack { Image(systemName: icon).font(.title).foregroundStyle(.tint); VStack(alignment: .leading) { Text(title).foregroundStyle(.secondary); Text(value).font(.title2.bold()) }; Spacer() }
            .padding().frame(height: 100).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: POSStore
    var body: some View {
        Form {
            Section("Sesión") {
                LabeledContent("Personal", value: store.currentStaff.name)
                LabeledContent("Rol", value: store.currentStaff.role.title)
                if store.authenticationRequired {
                    Button("Cerrar sesión", role: .destructive) { Task { await store.signOut() } }
                }
            }
            Section("Jornada") {
                if let day = store.openDay {
                    LabeledContent("Fecha comercial", value: day.businessDate.formatted(date: .long, time: .omitted))
                    LabeledContent("Operaciones", value: "\(day.operationCount)")
                    Button("Cerrar jornada", role: .destructive) { Task { await store.closeDay() } }
                } else {
                    Button("Abrir jornada") { Task { await store.openNewDay() } }
                        .disabled(store.isOpeningDay)
                }
            }
            Section("Sincronización") {
                LabeledContent("Estado", value: store.isConnected ? "Supabase Realtime" : "Modo local")
                Button("Recargar") { Task { await store.reload() } }
            }
            Section("Auditoría reciente") {
                ForEach(store.audits.prefix(10)) { event in
                    VStack(alignment: .leading) {
                        Text(event.action.rawValue).font(.headline)
                        Text("\(event.actorName) · \(event.reason)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }.formStyle(.grouped).navigationTitle("Ajustes")
    }
}
