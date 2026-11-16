import SwiftUI
#if os(iOS)
import UIKit
#endif

struct ServiceMapView: View {
    @EnvironmentObject private var store: POSStore
    @State private var area: ServiceArea = .tables
    @State private var editingPosition: ServicePosition?
    @State private var selectedPreparationGroup: String?

    private var filtered: [ServicePosition] { store.positions.filter { $0.area == area } }
    private var showsRecentAdditions: Bool {
        #if os(macOS)
        true
        #elseif os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }

    private var preparationGroups: [String] {
        Array(Set(store.products.flatMap(\.preparationGroups) + recentAdditions.flatMap(\.preparationGroups))).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    private var recentAdditions: [RecentAddition] {
        let activeDayID = store.openDay?.id
        return store.orders
            .filter { order in
                order.status != .voided && (activeDayID == nil || order.businessDayID == activeDayID)
            }
            .flatMap { order in
                order.lines.map { line in
                    RecentAddition(
                        line: line,
                        positionName: store.position(for: order)?.name ?? "Puesto",
                        orderStatus: order.status
                    )
                }
            }
            .sorted { $0.addedAt > $1.addedAt }
    }

    private var visibleRecentAdditions: [RecentAddition] {
        recentAdditions
            .filter { addition in
                guard let selectedPreparationGroup else { return true }
                return addition.preparationGroups.contains(selectedPreparationGroup)
            }
            .prefix(12)
            .map { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if store.openDay == nil { closedDayBanner }
            if showsRecentAdditions {
                HStack(spacing: 0) {
                    positionsGrid
                    Divider()
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        recentAdditionsPanel
                    }
                    .frame(width: 320)
                    .background(.background)
                }
            } else {
                positionsGrid
            }
        }
        .navigationTitle("Servicio")
        .sheet(item: $editingPosition) { position in OrderEditorView(positionID: position.id) }
        .overlay { if store.isLoading { ProgressView().controlSize(.large) } }
    }

    private var positionsGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 16) {
                ForEach(filtered) { position in
                    PositionCard(position: position, order: store.order(at: position.id))
                        .onTapGesture {
                            DebugLog.message("UI", "Mesa/puesto seleccionado (name=\(position.name), area=\(position.area.rawValue), jornadaAbierta=\(store.openDay != nil))")
                            editingPosition = position
                        }
                }
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var recentAdditionsPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label("Últimos añadidos", systemImage: "clock.badge.plus")
                    .font(.headline)
                Spacer(minLength: 8)
                Picker("Tipo", selection: $selectedPreparationGroup) {
                    Text("Todos").tag(String?.none)
                    ForEach(preparationGroups, id: \.self) { group in
                        Text(group).tag(Optional(group))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            .padding(16)

            Divider()

            if visibleRecentAdditions.isEmpty {
                ContentUnavailableView(
                    selectedPreparationGroup == nil ? "Sin productos recientes" : "Sin productos de este tipo",
                    systemImage: "clock",
                    description: Text("Los productos añadidos a las comandas aparecerán aquí.")
                )
                .frame(minHeight: 180)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleRecentAdditions) { addition in
                            RecentAdditionRow(addition: addition)
                            if addition.id != visibleRecentAdditions.last?.id { Divider() }
                        }
                    }
                }
                .frame(maxHeight: 310)
            }
        }
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    private var closedDayBanner: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                closedDayLabel
                Spacer()
                openDayButton
            }
            VStack(alignment: .leading, spacing: 10) {
                closedDayLabel
                openDayButton
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.orange.opacity(0.12))
    }

    private var closedDayLabel: some View {
        Label("La jornada está cerrada. Ábrela para poder añadir productos a las comandas.", systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
    }

    private var openDayButton: some View {
        Button("Abrir jornada") {
            DebugLog.message("UI", "Abrir jornada solicitado desde Servicio")
            Task { await store.openNewDay() }
        }
        .buttonStyle(.borderedProminent)
        .disabled(store.isOpeningDay)
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack { areaPicker; Spacer(); connectionStatus }
            VStack(spacing: 10) {
                areaPicker
                connectionStatus.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding()
        .background(.bar)
    }

    private var areaPicker: some View {
        Picker("Zona", selection: $area) {
            ForEach(ServiceArea.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 480)
    }

    private var connectionStatus: some View {
        HStack(spacing: 8) {
            if let day = store.openDay {
                Text("\(day.operationCount) operaciones").foregroundStyle(.secondary)
            }
            Circle().fill(store.isConnected ? .green : .orange).frame(width: 9, height: 9)
                .help(store.isConnected ? "Supabase conectado" : "Modo local / conectando")
        }
    }
}

private struct RecentAddition: Identifiable {
    let line: OrderLine
    let positionName: String
    let orderStatus: OrderStatus

    var id: UUID { line.id }
    var name: String { line.name }
    var quantity: Int { line.quantity }
    var addedAt: Date { line.addedAt }
    var preparationGroups: [String] { line.preparationGroups }
}

private struct RecentAdditionRow: View {
    let addition: RecentAddition

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(addition.quantity)×")
                .font(.headline)
                .frame(minWidth: 28, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(addition.name)
                    .fontWeight(.semibold)
                    .lineLimit(2)
                HStack(spacing: 5) {
                    Text(addition.positionName)
                    Text("·")
                    Text(addition.addedAt, style: .time)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if addition.orderStatus == .paid {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .help("Comanda cobrada")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }
}

private struct PositionCard: View {
    let position: ServicePosition
    let order: Order?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(position.name).font(.headline)
                Spacer()
                Circle().fill(order == nil ? Color.green : statusColor).frame(width: 10, height: 10)
            }
            if let order {
                Text(order.status.title).font(.caption).foregroundStyle(statusColor)
                Spacer()
                HStack {
                    Text("\(order.itemCount) uds.").foregroundStyle(.secondary)
                    Spacer()
                    Text(order.total.currencyText).font(.title3.bold())
                }
            } else {
                Spacer()
                Text("Libre").foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(height: 130)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(order == nil ? Color.secondary.opacity(0.2) : statusColor.opacity(0.45), lineWidth: 2))
        .contentShape(Rectangle())
    }

    private var statusColor: Color {
        switch order?.status {
        case .billRequested: .orange
        case .pendingPayment: .red
        default: .blue
        }
    }
}
