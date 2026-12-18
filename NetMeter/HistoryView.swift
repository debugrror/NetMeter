import Charts
import SwiftUI

/// History: a chart (current billing cycle by day, or the last 12 cycles), the day table, export
/// and Clear History. Data is loaded only while this pane is shown.
struct HistoryPane: View {
    @Bindable var model: SettingsModel
    @State private var confirmClear = false

    var body: some View {
        let chart = HistoryChart(model: model)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Network", selection: $model.historyNetwork) {
                    Text("All Networks").tag(String?.none)
                    ForEach(model.networks) { Text($0.name).tag(String?.some($0.id)) }
                }
                .fixedSize()
                Spacer()
                Picker("Show", selection: $model.byCycle) {
                    Text("Daily").tag(false)
                    Text("Billing Cycles").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .onChange(of: model.historyNetwork) { model.reloadHistory() }

            HStack {
                Text(chart.title).font(.headline)
                Spacer()
                Text(chart.summary).monospacedDigit().foregroundStyle(.secondary)
            }
            Chart {
                ForEach(chart.bars) { bar in
                    BarMark(x: .value("Date", bar.start, unit: model.byCycle ? .month : .day), y: .value("Bytes", bar.bytes))
                        .foregroundStyle(by: .value("Direction", bar.direction))
                }
                if let cap = chart.cap {
                    RuleMark(y: .value("Data cap", cap))
                        .foregroundStyle(.red)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .annotation(position: .top, alignment: .leading) { Text("Cap").font(.caption2).foregroundStyle(.red) }
                }
            }
            .chartForegroundStyleScale([String(localized: "Download"): Color.accentColor, String(localized: "Upload"): Color.orange])
            .chartYAxis {
                AxisMarks { v in
                    AxisGridLine()
                    AxisValueLabel { Text(Units.bytes(UInt64(max(0, v.as(Double.self) ?? 0))).trimmed) }
                }
            }
            .frame(height: 150)

            Table(model.rows) {
                TableColumn(model.byCycle ? "Cycle Start" : "Date", value: \.day)
                TableColumn("Network", value: \.network)
                TableColumn("Download") { Text(Units.bytes($0.rx)).monospacedDigit() }
                TableColumn("Upload") { Text(Units.bytes($0.tx)).monospacedDigit() }
                TableColumn("Total") { Text(Units.bytes($0.rx + $0.tx)).monospacedDigit() }
            }

            HStack {
                Button("Clear History…", role: .destructive) { confirmClear = true }
                Spacer()
                Button("Export CSV…") { model.exportCSV() }
            }
        }
        .padding()
        .onAppear { model.reload(); model.reloadHistory() }
        .alert("Clear all usage history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { model.clearHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently removes recorded usage and splits for every network and every date, whatever this pane is showing. Networks and their settings are kept.")
        }
    }
}

/// Chart data from the loaded day rows. One network: its own billing cycles, with its cap on the
/// cycle view (a monthly cap against daily bars would flatten them). All networks: calendar days
/// and months, Mac networks only, since their billing cycles differ and household usage would
/// count the Mac twice.
struct HistoryChart {
    struct Bar: Identifiable { var id: String { "\(start.timeIntervalSince1970)\(direction)" }; let start: Date, direction: String, bytes: Double }

    private(set) var bars: [Bar] = []
    private(set) var title = ""
    private(set) var summary = ""
    private(set) var cap: Double?

    init(model: SettingsModel) {
        let store = model.store, today = Day.today()
        let network = model.historyNetwork.flatMap { store.networks[$0] }
        var byDay: [String: (rx: UInt64, tx: UInt64)] = [:]
        for r in model.dayRows where network != nil || store.networks[r.networkID]?.isRouter == false {
            byDay[r.day] = ((byDay[r.day]?.rx ?? 0) + r.rx, (byDay[r.day]?.tx ?? 0) + r.tx)
        }

        // Periods (first day of each), oldest first, and which period a day belongs to.
        var starts: [Day] = []
        let periodOf: (Day) -> Day
        if !model.byCycle {
            let first = network.map { Cycle.start(of: today, resetDay: $0.resetDay) } ?? today.adding(days: -29)
            let last = network.map { Cycle.next(first, resetDay: $0.resetDay).adding(days: -1) } ?? today
            var d = first
            while d <= last { starts.append(d); d = d.adding(days: 1) }
            periodOf = { $0 }
            title = "\(first.date.formatted(date: .abbreviated, time: .omitted)) – \(last.date.formatted(date: .abbreviated, time: .omitted))"
        } else if let n = network {
            var s = Cycle.start(of: today, resetDay: n.resetDay)
            for _ in 0..<12 { starts.insert(s, at: 0); s = Cycle.previous(s, resetDay: n.resetDay) }
            periodOf = { Cycle.start(of: $0, resetDay: n.resetDay) }
            title = String(localized: "Last 12 billing cycles")
            cap = n.capBytes > 0 ? Double(n.capBytes) : nil
        } else {
            var s = Day(y: today.y, m: today.m, d: 1)
            for _ in 0..<12 { starts.insert(s, at: 0); s = Cycle.previous(s, resetDay: 1) }
            periodOf = { Day(y: $0.y, m: $0.m, d: 1) }
            title = String(localized: "Last 12 months")
        }

        var sums: [Day: (rx: UInt64, tx: UInt64)] = [:]
        for (day, u) in byDay {
            guard let d = Day(day) else { continue }
            let p = periodOf(d)
            sums[p] = ((sums[p]?.rx ?? 0) + u.rx, (sums[p]?.tx ?? 0) + u.tx)
        }
        var total: UInt64 = 0
        for s in starts {
            let u = sums[s] ?? (0, 0) // empty periods still get a slot
            total += u.rx + u.tx
            bars.append(Bar(start: s.date, direction: String(localized: "Download"), bytes: Double(u.rx)))
            bars.append(Bar(start: s.date, direction: String(localized: "Upload"), bytes: Double(u.tx)))
        }
        if !model.byCycle, let n = network, n.capBytes > 0 {
            summary = String(localized: "\(Units.bytes(total).trimmed) of \(Units.bytes(UInt64(n.capBytes)).trimmed)")
        } else {
            summary = String(localized: "\(Units.bytes(total).trimmed) in total")
        }
    }
}
