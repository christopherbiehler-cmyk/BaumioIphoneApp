import SwiftUI

/// Was heute ansteht (gleiche Regeln wie im Web). Reine Logik, ohne Oberfläche – gut testbar.
struct TodayOverview {
    var appointments: [ScheduleItem]
    var tasks: [TaskItem]
    var invoices: [CostItem]
    var severeDefects: [DefectItem]
    var warranties: [CostItem]

    static let invoiceDays = 7
    static let warrantyDays = 60
    static let severeLevels: Set<String> = ["deutlich", "sehr stark"]

    var isEmpty: Bool {
        appointments.isEmpty && tasks.isEmpty && invoices.isEmpty && severeDefects.isEmpty && warranties.isEmpty
    }

    init(schedule: [ScheduleItem], tasks: [TaskItem], costs: [CostItem], defects: [DefectItem],
         now: Date = Date(), calendar: Calendar = .current) {
        let startOfToday = calendar.startOfDay(for: now)
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        let invoiceLimit = calendar.date(byAdding: .day, value: Self.invoiceDays + 1, to: startOfToday) ?? now
        let warrantyLimit = calendar.date(byAdding: .day, value: Self.warrantyDays + 1, to: startOfToday) ?? now
        let closedCostStates: Set<String> = ["bezahlt", "storniert"]

        appointments = schedule
            .filter { calendar.isDate($0.date, inSameDayAs: now) && $0.status != .done }
            .sorted { ($0.startTime ?? $0.date) < ($1.startTime ?? $1.date) }
        self.tasks = tasks
            .filter { !$0.isDone && $0.dueDate < endOfToday }
            .sorted { $0.dueDate < $1.dueDate }
        invoices = costs
            .filter { cost in
                guard let due = cost.dueDate, !closedCostStates.contains(cost.status.lowercased()) else { return false }
                return due < invoiceLimit
            }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
        severeDefects = defects
            .filter { $0.status != "Behoben" && Self.severeLevels.contains($0.severity.lowercased()) }
        warranties = costs
            .filter { cost in
                guard let end = cost.warrantyEnd else { return false }
                return end >= startOfToday && end < warrantyLimit
            }
            .sorted { ($0.warrantyEnd ?? .distantFuture) < ($1.warrantyEnd ?? .distantFuture) }
    }
}

/// Kachel „Heute“ oben im Dashboard.
struct TodayCard: View {
    @Bindable var model: BaumioAppViewModel

    private var overview: TodayOverview {
        TodayOverview(schedule: model.schedule, tasks: model.tasks, costs: model.costs, defects: model.defects)
    }

    var body: some View {
        let today = overview
        BaumioCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("Heute", systemImage: "sun.max.fill")
                    .font(.headline)
                    .foregroundStyle(BaumioTheme.primaryText)
                if today.isEmpty {
                    Text("Heute ist alles im grünen Bereich. Genieß den Tag!")
                        .font(.subheadline)
                        .foregroundStyle(BaumioTheme.secondaryText)
                } else {
                    row("Termine heute", icon: "calendar", count: today.appointments.count,
                        detail: today.appointments.first?.title, section: .schedule)
                    row("Fällige To-dos", icon: "checklist", count: today.tasks.count,
                        detail: today.tasks.first?.title, section: .tasks)
                    row("Rechnungen fällig (7 Tage)", icon: "eurosign.circle", count: today.invoices.count,
                        detail: today.invoices.first?.title, section: .costs)
                    row("Schwere offene Mängel", icon: "exclamationmark.triangle", count: today.severeDefects.count,
                        detail: today.severeDefects.first?.title, section: .defects)
                    row("Gewährleistung läuft aus (60 Tage)", icon: "shield.lefthalf.filled", count: today.warranties.count,
                        detail: today.warranties.first?.title, section: .costs)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ title: String, icon: String, count: Int, detail: String?, section: BaumioSection) -> some View {
        if count > 0 {
            Button {
                model.selectedSection = section
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: icon)
                        .foregroundStyle(BaumioTheme.accent)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.subheadline.bold()).foregroundStyle(BaumioTheme.primaryText)
                        if let detail, !detail.isEmpty {
                            Text(count > 1 ? "\(detail) und \(count - 1) weitere" : detail)
                                .font(.caption)
                                .foregroundStyle(BaumioTheme.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    Text("\(count)").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title): \(count)")
        }
    }
}
