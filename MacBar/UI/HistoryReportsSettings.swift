import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var store: POSStore
    @State private var editingOrder: Order?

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
                        HistoryOrderDisclosure(
                            order: row.order,
                            positionName: positionName(for: row.order),
                            onEdit: { editingOrder = row.order }
                        ) {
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
        .sheet(item: $editingOrder) { order in
            PaidOrderEditorView(orderID: order.id)
                .environmentObject(store)
        }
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
    let onEdit: (() -> Void)?
    @ViewBuilder let trailing: () -> Trailing

    init(
        order: Order,
        positionName: String,
        onEdit: (() -> Void)? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.order = order
        self.positionName = positionName
        self.onEdit = onEdit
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
            if let onEdit {
                Button(action: onEdit) {
                    Label("Editar venta", systemImage: "pencil")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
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
        self.init(order: order, positionName: positionName, onEdit: nil) { EmptyView() }
    }
}

private struct PaidOrderEditorView: View {
    @EnvironmentObject private var store: POSStore
    @Environment(\.dismiss) private var dismiss
    let orderID: UUID
    @State private var showProductCatalog = false

    private var order: Order? { store.orders.first { $0.id == orderID } }

    var body: some View {
        NavigationStack {
            Group {
                if let order {
                    Form {
                        Section("Venta") {
                            Picker("Mesa o puesto", selection: positionBinding(for: order)) {
                                ForEach(store.positions) { position in
                                    Text(position.name).tag(position.id)
                                }
                            }
                            LabeledContent("Forma de pago") {
                                HStack(spacing: 8) {
                                    ForEach(PaymentMethod.allCases) { method in
                                        Button {
                                            Task { await store.changePaidOrderPayment(orderID: order.id, to: method) }
                                        } label: {
                                            Label(method.title, systemImage: method.symbol)
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(order.paymentMethod == method ? .accentColor : .secondary.opacity(0.45))
                                    }
                                }
                            }
                        }

                        Section("Productos cobrados") {
                            if order.lines.isEmpty {
                                Text("Venta sin productos")
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(order.lines) { line in
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(line.quantity) × \(line.name)")
                                        Text("\(line.unitPrice.currencyText) / ud.")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(line.amount.currencyText).monospacedDigit()
                                    Button {
                                        Task { await store.removeOneFromPaidOrder(lineID: line.id, orderID: order.id) }
                                    } label: {
                                        Image(systemName: "minus.circle")
                                    }
                                    .buttonStyle(.borderless)
                                    .tint(.red)
                                    .help("Quitar una unidad")
                                }
                            }
                            LabeledContent("Total corregido") {
                                Text(order.total.currencyText)
                                    .font(.headline)
                                    .monospacedDigit()
                            }
                            Button {
                                showProductCatalog = true
                            } label: {
                                Label("Añadir producto", systemImage: "plus.circle.fill")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4)
                                }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                } else {
                    ContentUnavailableView("Venta no disponible", systemImage: "exclamationmark.triangle")
                }
            }
            .navigationTitle("Editar venta cobrada")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Hecho") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 650)
        #endif
        .sheet(isPresented: $showProductCatalog) {
            PaidOrderProductCatalog(orderID: orderID)
                .environmentObject(store)
        }
    }

    private func positionBinding(for order: Order) -> Binding<UUID> {
        Binding(
            get: { order.positionID },
            set: { positionID in
                Task { await store.changePaidOrderPosition(orderID: order.id, to: positionID) }
            }
        )
    }

}

private struct PaidOrderProductCatalog: View {
    @EnvironmentObject private var store: POSStore
    @Environment(\.dismiss) private var dismiss
    let orderID: UUID
    @State private var selectedFamilyID: UUID?
    @State private var search = ""
    @State private var didChooseInitialFamily = false

    private var order: Order? { store.orders.first { $0.id == orderID } }
    private var visibleProducts: [Product] {
        store.products.filter { product in
            (selectedFamilyID == nil || product.familyID == selectedFamilyID) &&
            (search.isEmpty ||
             product.name.localizedCaseInsensitiveContains(search) ||
             product.code.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(store.families) { family in
                            familyButton(family.name, id: family.id)
                        }
                        familyButton("Todo", id: nil)
                    }
                    .padding(.horizontal)
                }

                TextField("Buscar producto o código", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal)

                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(visibleProducts) { product in
                            Button {
                                Task { await store.addToPaidOrder(product, orderID: orderID) }
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(product.name).font(.headline).lineLimit(1)
                                        Text(product.code).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(product.price(for: order?.priceTier ?? .bar).currencyText)
                                        .font(.headline)
                                    Image(systemName: "plus.circle.fill")
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding()
                }
            }
            .padding(.top)
            .navigationTitle("Añadir producto")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Hecho") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 620, minHeight: 620)
        #endif
        .onAppear { chooseInitialFamilyIfNeeded() }
        .onChange(of: store.families) { _, _ in chooseInitialFamilyIfNeeded() }
    }

    private func familyButton(_ title: String, id: UUID?) -> some View {
        Button(title) { selectedFamilyID = id }
            .buttonStyle(.borderedProminent)
            .tint(selectedFamilyID == id ? .accentColor : .secondary.opacity(0.5))
    }

    private func chooseInitialFamilyIfNeeded() {
        guard !didChooseInitialFamily, !store.families.isEmpty else { return }
        let beverageFamilyIDs = Set(store.products.filter {
            $0.preparationGroups.contains { $0.localizedCaseInsensitiveCompare("Bebidas") == .orderedSame }
        }.map(\.familyID))
        selectedFamilyID = store.families.first {
            $0.name.localizedCaseInsensitiveCompare("Bebidas") == .orderedSame
        }?.id
            ?? store.families.first {
                $0.name.localizedCaseInsensitiveCompare("Refrescos") == .orderedSame
            }?.id
            ?? store.families.first { beverageFamilyIDs.contains($0.id) }?.id
            ?? store.families.first?.id
        didChooseInitialFamily = true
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
    @EnvironmentObject private var printerManager: ESCPosPrinterManager
    @State private var printerDiscovery: PrinterDiscoveryKind?
    @State private var showManualPrinter = false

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
                LabeledContent("Estado", value: synchronizationStatus)
                if store.pendingSyncCount > 0 {
                    Label(
                        "Los cambios están guardados en este dispositivo y se enviarán automáticamente al recuperar Internet.",
                        systemImage: "externaldrive.badge.checkmark"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
                Button("Recargar") { Task { await store.reload() } }
            }
            Section {
                if let printer = printerManager.selectedPrinter {
                    LabeledContent("Nombre", value: printer.name)
                    LabeledContent("Dirección", value: printer.address)
                    LabeledContent("Configuración", value: printer.discoveryMethod.title)
                    if let mac = printer.macAddress {
                        LabeledContent("MAC", value: mac)
                    }
                    Button {
                        Task { await printerManager.reconnect() }
                    } label: {
                        Label(printerManager.isLocating ? "Localizando…" : (printer.usbIdentity == nil ? "Actualizar IP automáticamente" : "Comprobar conexión USB"), systemImage: "arrow.triangle.2.circlepath")
                    }

                    Button {
                        Task {
                            do {
                                try await printerManager.printTest()
                            } catch {
                                printerManager.statusMessage = error.localizedDescription
                            }
                        }
                    } label: {
                        Label(
                            printerManager.isPrinting ? "Enviando prueba…" : "Imprimir ticket de prueba",
                            systemImage: "printer"
                        )
                    }
                    .disabled(printerManager.isPrinting)

                    Button("Olvidar impresora", role: .destructive) {
                        printerManager.removeSelection()
                    }
                } else {
                    ContentUnavailableView(
                        "Sin impresora",
                        systemImage: "printer",
                        description: Text("Selecciona una impresora ESC/POS de red o, en el Mac, una impresora USB.")
                    )
                }

                #if os(macOS)
                Button {
                    printerDiscovery = .usb
                } label: {
                    Label("Buscar impresoras USB", systemImage: "cable.connector")
                }
                #endif

                Button {
                    printerDiscovery = .network
                } label: {
                    Label("Buscar en la red local (Wi-Fi / Ethernet)", systemImage: "magnifyingglass")
                }

                Button {
                    showManualPrinter = true
                } label: {
                    Label("Configurar IP / MAC manualmente", systemImage: "network")
                }

                DisclosureGroup("Ayuda para impresoras de red") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("En el Mac puedes guardar la MAC del ticket en Configurar manualmente y dejar la IP vacía. MacBar buscará su dirección actual antes de imprimir.")
                            .fontWeight(.semibold)
                        Text("1. Reinicia normalmente la impresora y comprueba si imprime otro ticket titulado “WiFi Printer”; utiliza la IPADDR de ese ticket.")
                        Text("2. Si Windows todavía imprime, abre Propiedades de impresora → Puertos y consulta la IP del puerto TCP/IP seleccionado.")
                        Text("3. Si aparece la red “WiFi Printer”, conéctate a ella con 012345678 y abre 10.10.100.254 (admin/admin) para seleccionar tu Wi-Fi en STA Settings.")
                        Text("4. El Mac y la impresora deben poder comunicarse en la red local. No hace falta reservar una dirección en el router.")
                        Divider()
                        Link(
                            "Abrir configuración 10.10.100.254",
                            destination: URL(string: "http://10.10.100.254")!
                        )
                        Link(
                            "Guía oficial de MUNBYN",
                            destination: URL(string: "https://support.munbyn.com/hc/en-us/articles/4601967860627-How-to-Install-a-MacBook-Wi-Fi-Printer")!
                        )
                    }
                    .font(.callout)
                    .padding(.vertical, 4)
                }

                if let message = printerManager.statusMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Impresora de comandas")
            } footer: {
                Text("USB en el Mac: conecta y enciende la impresora; se guarda su número de serie cuando está disponible. Wi-Fi/Ethernet: debe estar accesible en la red local. Confirma la selección con un ticket de prueba.")
            }
            .disabled(printerManager.isPrinting || printerManager.isLocating || printerManager.isDiscovering)
            Section("Auditoría reciente") {
                ForEach(store.audits.prefix(10)) { event in
                    VStack(alignment: .leading) {
                        Text(event.action.rawValue).font(.headline)
                        Text("\(event.actorName) · \(event.reason)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Ajustes")
        .sheet(item: $printerDiscovery) { kind in
            PrinterDiscoveryView(kind: kind)
                .environmentObject(printerManager)
        }
        .sheet(isPresented: $showManualPrinter) {
            PrinterConfigurationView(printer: printerManager.selectedPrinter?.usbIdentity == nil ? printerManager.selectedPrinter : nil) { name, host, port, mac in
                try printerManager.selectManual(name: name, host: host, port: port, macAddress: mac)
            }
        }
    }

    private var synchronizationStatus: String {
        if store.pendingSyncCount > 0 {
            return "Sin conexión · \(store.pendingSyncCount) pendientes"
        }
        return store.isConnected ? "Sincronizado con Supabase" : "Conectando…"
    }
}

private struct PrinterConfigurationView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var host: String
    @State private var port: String
    @State private var mac: String
    @State private var validationError: String?
    let save: (String, String, UInt16, String) throws -> Void

    init(printer: ESCPosPrinter?, save: @escaping (String, String, UInt16, String) throws -> Void) {
        _name = State(initialValue: printer?.name ?? "Impresora de comandas")
        _host = State(initialValue: printer?.host ?? "")
        _port = State(initialValue: String(printer?.port ?? 9100))
        _mac = State(initialValue: printer?.macAddress ?? "")
        self.save = save
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Nombre", text: $name)
                    TextField("Dirección IP", text: $host)
                    TextField("Puerto", text: $port)
                    TextField("MAC (opcional)", text: $mac)
                } footer: {
                    Text("En el Mac puedes guardar la MAC y dejar la IP vacía para buscar su dirección actual. El puerto habitual es 9100.")
                }
                if let validationError {
                    Section {
                        Label(validationError, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Configurar impresora")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        do {
                            guard let number = UInt16(port.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                                throw ESCPosPrinterError.invalidAddress
                            }
                            try save(name, host, number, mac)
                            dismiss()
                        } catch {
                            validationError = error.localizedDescription
                        }
                    }
                }
            }
        }
        #if os(macOS)
        .frame(width: 520, height: 380)
        #endif
    }
}

private enum PrinterDiscoveryKind: String, Identifiable {
    case usb, network
    var id: String { rawValue }
}

private struct PrinterDiscoveryView: View {
    @EnvironmentObject private var printerManager: ESCPosPrinterManager
    @Environment(\.dismiss) private var dismiss
    let kind: PrinterDiscoveryKind

    private var printers: [ESCPosPrinter] {
        printerManager.discoveredPrinters.filter { ($0.usbIdentity != nil) == (kind == .usb) }
    }

    private func discover() async {
        #if os(macOS)
        if kind == .usb {
            await printerManager.discoverUSB()
            return
        }
        #endif
        await printerManager.discover()
    }

    var body: some View {
        NavigationStack {
            List {
                if printerManager.isDiscovering {
                    HStack(spacing: 12) {
                        ProgressView()
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Buscando impresoras…")
                                .font(.headline)
                            Text(kind == .usb ? "Dispositivos USB conectados al Mac" : "Bonjour y conexiones TCP de impresión")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                ForEach(printers) { printer in
                    Button {
                        printerManager.select(printer)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "printer.fill")
                                .font(.title2)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(printer.name)
                                    .font(.headline)
                                Text(printer.address)
                                    .font(.subheadline.monospaced())
                                    .foregroundStyle(.secondary)
                                Text(printer.discoveryMethod.title)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let mac = printer.macAddress {
                                    Text("MAC \(mac)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                } else if printer.usbIdentity == nil {
                                    Text("MAC no disponible").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if !printerManager.isDiscovering && printers.isEmpty {
                    ContentUnavailableView(
                        "No se encontraron impresoras",
                        systemImage: "printer.slash",
                        description: Text(kind == .usb ? "Conecta la impresora al Mac por USB y enciéndela." : "Enciende la impresora y comprueba que esté accesible en la red local.")
                    )
                }
            }
            .navigationTitle(kind == .usb ? "Impresoras USB" : "Impresoras de red")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await discover() }
                    } label: {
                        Label("Volver a buscar", systemImage: "arrow.clockwise")
                    }
                    .disabled(printerManager.isDiscovering)
                }
            }
            .task {
                await discover()
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 480)
        #endif
    }
}
