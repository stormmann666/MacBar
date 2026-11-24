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
                        selectedOrderPanel
                            .frame(maxHeight: .infinity)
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
        .onChange(of: area) { _, newArea in
            if store.selectedPosition?.area != newArea {
                store.selectedPositionID = nil
            }
        }
    }

    private var positionsGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 16) {
                ForEach(filtered) { position in
                    positionCard(position)
                }
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .simultaneousGesture(
            DragGesture(minimumDistance: 30)
                .onEnded(changeAreaWithSwipe)
        )
    }

    private func changeAreaWithSwipe(_ value: DragGesture.Value) {
        let horizontalDistance = value.translation.width
        let verticalDistance = value.translation.height
        guard abs(horizontalDistance) >= 60, abs(horizontalDistance) > abs(verticalDistance) else { return }

        let areas = ServiceArea.allCases
        guard let currentIndex = areas.firstIndex(of: area) else { return }
        let targetIndex = horizontalDistance < 0 ? currentIndex + 1 : currentIndex - 1
        guard areas.indices.contains(targetIndex) else { return }

        withAnimation(.easeInOut(duration: 0.2)) {
            area = areas[targetIndex]
        }
    }

    @ViewBuilder
    private func positionCard(_ position: ServicePosition) -> some View {
        let card = PositionCard(
            position: position,
            order: store.order(at: position.id),
            isSelected: store.selectedPositionID == position.id
        )

        if showsRecentAdditions {
            card.gesture(
                TapGesture(count: 2)
                    .exclusively(before: TapGesture(count: 1))
                    .onEnded { gesture in
                        switch gesture {
                        case .first:
                            openEditor(for: position)
                        case .second:
                            select(position)
                        }
                    }
            )
        } else {
            card.onTapGesture { openEditor(for: position) }
        }
    }

    private func select(_ position: ServicePosition) {
        DebugLog.message("UI", "Mesa/puesto seleccionado (name=\(position.name), area=\(position.area.rawValue), jornadaAbierta=\(store.openDay != nil))")
        store.selectedPositionID = position.id
    }

    private func openEditor(for position: ServicePosition) {
        select(position)
        editingPosition = position
    }

    private var selectedOrderPanel: some View {
        VStack(spacing: 0) {
            if let position = store.selectedPosition {
                selectedOrderHeader(position)
                Divider()
                if let order = store.order(at: position.id), !order.lines.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(order.lines) { line in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text("\(line.quantity)×")
                                        .font(.headline)
                                        .frame(minWidth: 28, alignment: .leading)
                                    Text(line.name)
                                        .lineLimit(2)
                                    Spacer(minLength: 4)
                                    Text(line.amount.currencyText)
                                        .fontWeight(.semibold)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                if line.id != order.lines.last?.id { Divider() }
                            }
                        }
                    }
                    Divider()
                    HStack {
                        Text("TOTAL").font(.headline)
                        Spacer()
                        Text(order.total.currencyText).font(.title2.bold())
                    }
                    .padding(16)
                } else {
                    ContentUnavailableView(
                        "Mesa libre",
                        systemImage: "fork.knife",
                        description: Text("Haz doble toque o doble clic para añadir productos.")
                    )
                    .frame(maxHeight: .infinity)
                }
            } else {
                ContentUnavailableView(
                    "Selecciona una mesa",
                    systemImage: "hand.tap",
                    description: Text("Su comanda aparecerá aquí. Usa doble toque o doble clic para editarla.")
                )
                .frame(maxHeight: .infinity)
            }
        }
        .background(.background)
    }

    private func selectedOrderHeader(_ position: ServicePosition) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(position.name).font(.title3.bold())
                Text(store.order(at: position.id)?.status.title ?? "Libre")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.tint)
        }
        .padding(16)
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
    let isSelected: Bool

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
        .background(isSelected ? Color.accentColor.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 16))
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(isSelected ? Color.accentColor : (order == nil ? Color.secondary.opacity(0.2) : statusColor.opacity(0.45)), lineWidth: isSelected ? 3 : 2)
        )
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
