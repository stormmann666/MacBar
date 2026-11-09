import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var store: POSStore
    private var sales: [Order] { store.orders.filter { $0.status == .paid }.sorted { ($0.paidAt ?? .distantPast) > ($1.paidAt ?? .distantPast) } }

    var body: some View {
        List(sales) { sale in
            DisclosureGroup {
                ForEach(sale.lines) { line in HStack { Text("\(line.quantity) × \(line.name)"); Spacer(); Text(line.amount.currencyText) } }
            } label: {
                HStack {
                    VStack(alignment: .leading) {
                        Text(store.position(for: sale)?.name ?? "Posición")
                        Text((sale.paidAt ?? sale.updatedAt).formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label(sale.paymentMethod?.title ?? "", systemImage: sale.paymentMethod?.symbol ?? "questionmark")
                    Text(sale.total.currencyText).font(.headline).frame(width: 100, alignment: .trailing)
                }
            }
        }
        .overlay { if sales.isEmpty { ContentUnavailableView("Sin ventas", systemImage: "clock") } }
        .navigationTitle("Histórico")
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
