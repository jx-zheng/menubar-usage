import AppKit
import SwiftUI

struct UsagePanelView: View {
    var content: PanelContent
    var actions: PanelActions

    @State private var pastedToken = ""
    @State private var pasteNote: String?
    @AppStorage("aiGrokExpanded") private var grokExpanded = false
    @AppStorage("aiAntigravityExpanded") private var antigravityExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                macMetrics
                Divider().opacity(0.6).padding(.top, 4)
                aiSection
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 12)

            Divider().opacity(0.6)
            footer
        }
        .frame(width: 332)
        .background(panelBackground)
    }

    private var panelBackground: Color {
        Color(nsColor: .windowBackgroundColor)
    }

    private var macMetrics: some View {
        VStack(alignment: .leading, spacing: 0) {
            cpuRow
            metricDivider
            memoryRow
            metricDivider
            networkRow
            if content.disk != nil || content.battery != nil {
                metricDivider
                storageRow
            }
        }
    }

    private var metricDivider: some View {
        Divider().opacity(0.45)
    }

    private var cpuRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                metricIcon("cpu")
                Text("CPU")
                    .font(.callout.weight(.medium))
                Spacer(minLength: 8)
                Text(cpuText)
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
            }
            legendCaption("All cores", swatch: cpuTemperatureCaption == nil ? nil : .line(.accentColor, width: 1.5))
            if let cpuTemperatureCaption {
                legendCaption(cpuTemperatureCaption, swatch: .line(SeriesStyle.temperature, width: SeriesStyle.temperatureWidth))
            }
            if content.cpuHistory.count >= 2 {
                LevelSparkline(values: content.cpuHistory)
                    .overlay {
                        if cpuTemperatureCaption != nil {
                            TemperatureLine(levels: content.cpuTemperatureHistory.map(ChartScale.temperatureLevel))
                        }
                    }
                    .help(cpuChartHelp)
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(cpuAccessibility)
    }

    private var cpuTemperatureCaption: String? {
        DieTemperature.caption(content.cpuTemperature)
    }

    private var cpuChartHelp: String {
        guard cpuTemperatureCaption != nil else { return "CPU, all cores, 0–100%." }
        let range = ChartScale.temperatureRange
        return "Blue: CPU 0–100%. Orange: average die temperature, scaled \(Int(range.lowerBound))–\(Int(range.upperBound)) °C."
    }

    private var cpuAccessibility: String {
        var label = content.cpuPercent == nil ? "CPU, unavailable, All cores" : "CPU, \(cpuText), All cores"
        if let cpuTemperatureCaption {
            label += ", \(cpuTemperatureCaption)"
        }
        return label
    }

    private var cpuText: String {
        content.cpuPercent.map(UsageFormatting.menuPercent) ?? "—"
    }

    private var memoryRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                metricIcon("memorychip")
                Text("Memory")
                    .font(.callout.weight(.medium))
                Spacer(minLength: 8)
                Text(memoryPercentText)
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
            }
            if let memoryDetail {
                legendCaption(memoryDetail, swatch: swapCaption == nil ? nil : .line(.accentColor, width: 1.5))
            }
            if let swapCaption {
                legendCaption(swapCaption, swatch: .hatched(SeriesStyle.swap))
            }
            if content.memoryHistory.count >= 2 {
                LevelSparkline(values: content.memoryHistory)
                    .overlay {
                        if swapCaption != nil {
                            SwapBand(fractions: content.swapHistory)
                        }
                    }
                    .help(memoryChartHelp)
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(memoryAccessibility)
    }

    private var memoryPercentText: String {
        guard content.memoryUsed != nil, let percent = content.memoryPercent else { return "—" }
        return UsageFormatting.menuPercent(percent)
    }

    private var memoryDetail: String? {
        guard let used = content.memoryUsed, let total = content.memoryTotal, total > 0 else { return nil }
        return "\(ByteText.string(used)) of \(ByteText.string(total))"
    }

    private var swapCaption: String? {
        content.swap?.caption
    }

    private var memoryChartHelp: String {
        guard swapCaption != nil else { return "Memory in use, 0–100% of RAM." }
        return "Blue: memory in use, 0–100% of RAM. Purple: swap in use, on its own 0–swap-total scale along the bottom."
    }

    private var memoryAccessibility: String {
        guard content.memoryUsed != nil, content.memoryPercent != nil else {
            return "Memory, unavailable"
        }
        var parts = ["Memory", memoryPercentText]
        if let memoryDetail {
            parts.append(memoryDetail)
        }
        if let swapCaption {
            parts.append(swapCaption)
        }
        return parts.joined(separator: ", ")
    }

    private var networkRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                metricIcon("arrow.up.arrow.down")
                Text("Network")
                    .font(.callout.weight(.medium))
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    if showsNetworkChart {
                        LegendSwatch(style: .line(SeriesStyle.download, width: 1.25))
                    }
                    Text(downLabel)
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                }
                HStack(spacing: 4) {
                    if showsNetworkChart {
                        LegendSwatch(style: .line(SeriesStyle.upload, width: 1.25))
                    }
                    Text(upLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            if showsNetworkChart {
                DualSparkline(down: content.networkDownHistory, up: content.networkUpHistory)
                    .help("Green: download. Grey: upload. Both on one scale, up to the recent peak.")
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Network, down \(downLabel), up \(upLabel)")
    }

    private var showsNetworkChart: Bool {
        content.networkDownHistory.count >= 2 && content.networkUpHistory.count >= 2
    }

    /// A caption with an optional line swatch in front, so the caption names its chart line.
    /// Without a swatch it is the plain caption.
    @ViewBuilder
    private func legendCaption(_ text: String, swatch: LegendSwatch.Style?) -> some View {
        if let swatch {
            HStack(spacing: 6) {
                LegendSwatch(style: swatch, width: 18)
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var downLabel: String {
        content.networkDown.map { "↓ \(Throughput.rate($0))" } ?? "↓ —"
    }

    private var upLabel: String {
        content.networkUp.map { "↑ \(Throughput.rate($0))" } ?? "↑ —"
    }

    /// Disk and battery share the slot the battery row used to fill. No graphs.
    /// A desktop with no battery gives the width to disk. A missing disk reading
    /// leaves battery alone so the row does not show an empty half.
    private var storageRow: some View {
        HStack(alignment: .top, spacing: 16) {
            if let disk = content.disk {
                diskColumn(disk)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let battery = content.battery {
                batteryColumn(battery)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 8)
    }

    private func diskColumn(_ disk: DiskStatus) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            metricHalfHeader(
                symbol: "internaldrive",
                title: "Disk",
                value: UsageFormatting.menuPercent(disk.usedPercent)
            )
            metricCaption(disk.freeCaption)
            metricCaption(disk.usedCaption, fine: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(diskAccessibility(disk))
    }

    private func batteryColumn(_ battery: BatteryStatus) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            metricHalfHeader(
                symbol: batterySymbol(battery.source),
                title: "Battery",
                value: UsageFormatting.menuPercent(battery.percent)
            )
            metricCaption(battery.sourceCaption)
            if let caption = battery.timeCaption {
                metricCaption(caption, fine: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(batteryAccessibility(battery))
    }

    private func metricCaption(_ text: String, fine: Bool = false) -> some View {
        Text(text)
            .font(fine ? .caption2 : .caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private func metricHalfHeader(symbol: String, title: String, value: String) -> some View {
        HStack(spacing: 8) {
            metricIcon(symbol)
            Text(title)
                .font(.callout.weight(.medium))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(value)
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .layoutPriority(1)
        }
    }

    private func diskAccessibility(_ disk: DiskStatus) -> String {
        ["Disk", UsageFormatting.menuPercent(disk.usedPercent), disk.freeCaption, disk.usedCaption]
            .joined(separator: ", ")
    }

    private func batteryAccessibility(_ battery: BatteryStatus) -> String {
        var parts = ["Battery", UsageFormatting.menuPercent(battery.percent), battery.sourceCaption]
        if let caption = battery.timeCaption {
            parts.append(caption)
        }
        return parts.joined(separator: ", ")
    }

    private func batterySymbol(_ source: BatterySource) -> String {
        switch source {
        case .charging: return "bolt.fill"
        case .powerAdapter: return "powerplug"
        case .battery: return "battery.100"
        }
    }

    private func metricIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 16)
    }

    private var aiSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                sectionTitle("AI usage")
                Spacer(minLength: 8)
                if let plan = content.planName, content.authMessage == nil {
                    Text(plan)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let note = content.note, content.authMessage == nil {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let authMessage = content.authMessage {
                signIn(message: authMessage)
            } else if content.rows.isEmpty && content.isRefreshing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking Cursor…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if !content.rows.isEmpty {
                grokGroup
            }
            antigravitySection
            tokenControls
        }
        .padding(.top, 12)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if content.isRefreshing {
                    ProgressView().controlSize(.small)
                }
                Text(updatedLine)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                if let session = content.sessionLabel, content.authMessage == nil {
                    Text(session)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            if let status = content.statusMessage, !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button(action: actions.refresh) {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(content.isRefreshing)
                Spacer(minLength: 0)
                Button("Activity Monitor", action: actions.openActivityMonitor)
                Button("Quit", action: actions.quit)
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var updatedLine: String {
        guard let updated = content.updatedAt else { return "AI usage not loaded yet" }
        return "AI updated \(updated.formatted(date: .omitted, time: .shortened))"
    }

    private var tokenControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup(content.hasPastedToken ? "Pasted session token" : "Paste a session token") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Saved only in this Mac's login Keychain. It is not written into the app or the repo.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    SecureField("WorkosCursorSessionToken", text: $pastedToken)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Save in Keychain") {
                            let result = actions.saveToken(pastedToken)
                            if let result {
                                pasteNote = result
                            } else {
                                pastedToken = ""
                                pasteNote = "Saved in the Keychain."
                            }
                        }
                        .disabled(pastedToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if content.hasPastedToken {
                            Button("Forget", action: actions.forgetToken)
                        }
                    }
                    .controlSize(.small)
                    if let pasteNote {
                        Text(pasteNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 6)
            }
            .font(.caption)
        }
    }

    private func signIn(message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sign in to Cursor")
                .font(.callout.weight(.medium))
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Usage percentages stay blank until a real session answers. Nothing is filled in as a guess.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Open Cursor", action: actions.openCursor)
                    .buttonStyle(.borderedProminent)
                Button("Usage dashboard", action: actions.openDashboard)
                    .buttonStyle(.bordered)
            }
            .controlSize(.small)
        }
    }

    // MARK: Grok and Antigravity groups

    private static let chevronGutter: CGFloat = 14

    private func groupHeader(
        title: String,
        hint: String?,
        percentText: String,
        tint: Color,
        expanded: Binding<Bool>
    ) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { expanded.wrappedValue.toggle() }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded.wrappedValue ? 90 : 0))
                    .frame(width: Self.chevronGutter, alignment: .leading)
                Text(title)
                    .font(.callout)
                if let hint {
                    Text(hint)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 6)
                }
                Spacer(minLength: 8)
                Text(percentText)
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(tint)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(percentText)")
        .accessibilityHint(expanded.wrappedValue ? "Collapse" : "Expand")
    }

    private func groupBox<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            content()
        }
        .padding(.top, 8)
        .padding(.horizontal, 10)
        .padding(.bottom, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(0.05), lineWidth: 0.5)
        )
        .padding(.leading, Self.chevronGutter)
        .padding(.top, 3)
    }

    private var grokGroup: some View {
        let rows = GrokGroup.ordered(content.rows)
        let top = GrokGroup.pressure(rows)
        let tint = top?.percent.map { UsageBar.tint(for: $0) } ?? Color.primary
        return VStack(alignment: .leading, spacing: 4) {
            groupHeader(
                title: "Grok",
                hint: GrokGroup.hint(count: rows.count),
                percentText: top?.percentText ?? "—",
                tint: tint,
                expanded: $grokExpanded
            )
            if grokExpanded {
                groupBox {
                    ForEach(rows) { row in
                        grokChild(row)
                    }
                }
            } else if let top {
                VStack(alignment: .leading, spacing: 4) {
                    if let percent = top.percent, !top.unlimited {
                        UsageBar(percent: percent)
                    }
                    Text(GrokGroup.collapsedLine(top))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.leading, Self.chevronGutter)
            }
        }
    }

    private func grokChild(_ row: UsageRow) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.title)
                    .font(.system(size: 11))
                Spacer(minLength: 8)
                Text(row.percentText)
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(row.percent.map { UsageBar.tint(for: $0) } ?? Color.primary)
            }
            if !row.detail.isEmpty {
                Text(row.detail)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let percent = row.percent, !row.unlimited {
                UsageBar(percent: percent, height: 4)
            }
            if let reset = row.resetsAt {
                Text(ResetText.line(for: reset))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var antigravitySection: some View {
        switch content.antigravity {
        case .none, .notInstalled?:
            EmptyView()
        case .pools(let pools)? where !pools.isEmpty:
            antigravityGroup(pools)
        case let reading?:
            antigravityMissing(AntigravityPresenter.statusText(reading) ?? "Antigravity usage didn't load.")
        }
    }

    private func antigravityMissing(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Color.clear.frame(width: Self.chevronGutter, height: 1)
                Text("Antigravity")
                    .font(.callout)
                Spacer(minLength: 8)
                Text("—")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Text(message)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.leading, Self.chevronGutter)
        }
        .accessibilityElement(children: .combine)
    }

    private func antigravityGroup(_ pools: [AntigravityPool]) -> some View {
        let top = AntigravityPresenter.pressure(pools)
        let percent = top?.bucket.percentUsed
        return VStack(alignment: .leading, spacing: 4) {
            groupHeader(
                title: "Antigravity",
                hint: GrokGroup.hint(count: pools.count),
                percentText: AntigravityPresenter.percentText(percent),
                tint: percent.map { UsageBar.tint(for: $0) } ?? Color.primary,
                expanded: $antigravityExpanded
            )
            if antigravityExpanded {
                groupBox {
                    antigravityLegend
                    ForEach(pools) { pool in
                        antigravityPool(pool)
                    }
                }
            } else if let top {
                VStack(alignment: .leading, spacing: 4) {
                    UsageBar(percent: top.bucket.percentUsed ?? 0)
                    Text(AntigravityPresenter.collapsedLine(top))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                .padding(.leading, Self.chevronGutter)
            }
        }
    }

    private var antigravityLegend: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2.5).fill(Color.green).frame(width: 14, height: 5)
                    Text("5-hour limit")
                }
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 1.5).fill(Color.green.opacity(0.55)).frame(width: 14, height: 3)
                    Text("Weekly limit")
                }
            }
            .font(.system(size: 9.5))
            .foregroundStyle(.secondary)
            Divider().opacity(0.5)
        }
        .accessibilityHidden(true)
    }

    private func antigravityPool(_ pool: AntigravityPool) -> some View {
        let fiveHour = pool.fiveHour?.percentUsed
        let weekly = pool.weekly?.percentUsed
        let resetLine = AntigravityPresenter.resetLine(pool)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(pool.name)
                    .font(.system(size: 11.5, weight: .medium))
                Spacer(minLength: 8)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(AntigravityPresenter.percentText(fiveHour))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(fiveHour.map { UsageBar.tint(for: $0) } ?? Color.secondary)
                    Text("5h").font(.system(size: 9.5)).foregroundStyle(.tertiary)
                    Text("·").font(.system(size: 9.5)).foregroundStyle(.tertiary)
                    Text(AntigravityPresenter.percentText(weekly))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Self.weeklyText(weekly))
                    Text("wk").font(.system(size: 9.5)).foregroundStyle(.tertiary)
                }
                .monospacedDigit()
            }
            UsageBar(percent: fiveHour ?? 0, height: 6)
                .padding(.top, 5)
            UsageBar(percent: weekly ?? 0, height: 3, fill: Self.weeklyFill(weekly))
                .padding(.top, 2)
            if !resetLine.isEmpty {
                Text(resetLine)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .padding(.top, 4)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private static func weeklyText(_ percent: Double?) -> Color {
        guard let percent else { return .secondary }
        if percent >= 90 { return .red }
        if percent >= 75 { return .orange }
        return Color(red: 0xb8 / 255, green: 0xb8 / 255, blue: 0xbd / 255)
    }

    private static func weeklyFill(_ percent: Double?) -> Color {
        let percent = percent ?? 0
        if percent >= 90 { return Color.red.opacity(0.7) }
        if percent >= 75 { return Color.orange.opacity(0.7) }
        return Color.green.opacity(0.55)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .tracking(0.4)
    }
}

private extension PanelContent {
    var memoryPercent: Double? {
        guard let used = memoryUsed, let total = memoryTotal, total > 0 else { return nil }
        return Double(used) / Double(total) * 100
    }
}

enum ByteText {
    /// Shared by the panel. Byte count formatting happens on the main thread.
    private static let formatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        formatter.allowedUnits = [.useGB, .useMB]
        formatter.includesUnit = true
        return formatter
    }()

    /// Finder-style decimal units for the startup volume.
    private static let fileFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.includesUnit = true
        return formatter
    }()

    static func string(_ bytes: UInt64) -> String {
        formatter.string(fromByteCount: Int64(clamping: bytes))
    }

    static func fileString(_ bytes: UInt64) -> String {
        fileFormatter.string(fromByteCount: Int64(clamping: bytes))
    }
}

enum ResetText {
    /// Shared by the panel. Relative formatting happens on the main thread.
    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    static func line(for date: Date, now: Date = Date()) -> String {
        let day = date.formatted(.dateTime.month(.abbreviated).day().year())
        guard date > now else { return "Reset \(day)" }
        return "Resets \(day) · \(relative.localizedString(for: date, relativeTo: now))"
    }
}

struct UsageBar: View {
    var percent: Double
    var height: CGFloat = 7
    /// Overrides the green/orange/red tint.
    var fill: Color?

    var body: some View {
        GeometryReader { geo in
            let fraction = min(max(percent, 0), 100) / 100
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.10))
                if fraction > 0 {
                    Capsule()
                        .fill(fill ?? Self.tint(for: percent))
                        .frame(width: max(min(6, height), geo.size.width * fraction))
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    static func tint(for percent: Double) -> Color {
        if percent >= 90 { return .red }
        if percent >= 75 { return .orange }
        return .green
    }
}

private struct DualSparkline: View {
    var down: [Double]
    var up: [Double]

    var body: some View {
        Canvas { context, size in
            let count = min(down.count, up.count)
            guard count >= 2 else { return }
            let peak = max(down.suffix(count).max() ?? 0, up.suffix(count).max() ?? 0, 1)
            stroke(down.suffix(count), peak: peak, color: Color.green, in: context, size: size)
            stroke(up.suffix(count), peak: peak, color: Color.secondary.opacity(0.9), in: context, size: size)
        }
        .frame(height: 22)
        .accessibilityHidden(true)
    }

    private func stroke(
        _ values: ArraySlice<Double>,
        peak: Double,
        color: Color,
        in context: GraphicsContext,
        size: CGSize
    ) {
        var path = Path()
        let last = CGFloat(values.count - 1)
        for (index, value) in values.enumerated() {
            let x = size.width * CGFloat(index) / last
            let y = size.height * (1 - CGFloat(max(0, value) / peak))
            let point = CGPoint(x: x, y: min(max(y, 0), size.height))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
    }
}

/// Colours and widths shared by the chart lines and their legend swatches.
private enum SeriesStyle {
    static let temperature = Color.orange
    static let temperatureWidth: CGFloat = 1.2
    static let swap = Color.purple
    static let download = Color.green
    static let upload = Color.secondary.opacity(0.9)
}

/// A short sample of a chart line, drawn the way the line is drawn.
private struct LegendSwatch: View {
    enum Style {
        case line(Color, width: CGFloat)
        case hatched(Color)
    }

    var style: Style
    var width: CGFloat = 14

    var body: some View {
        Canvas { context, size in
            switch style {
            case let .line(color, lineWidth):
                var line = Path()
                line.move(to: CGPoint(x: 0, y: size.height / 2))
                line.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            case let .hatched(color):
                let rect = CGRect(x: 0, y: size.height * 0.2, width: size.width, height: size.height * 0.8)
                context.fill(Path(rect), with: .color(color.opacity(0.12)))
                context.drawLayer { layer in
                    layer.clip(to: Path(rect))
                    layer.stroke(hatchLines(in: rect), with: .color(color.opacity(0.5)), style: StrokeStyle(lineWidth: 0.9))
                }
                var edge = Path()
                edge.move(to: CGPoint(x: 0, y: rect.minY))
                edge.addLine(to: CGPoint(x: size.width, y: rect.minY))
                context.stroke(edge, with: .color(color), style: StrokeStyle(lineWidth: 1.1))
            }
        }
        .frame(width: width, height: 8)
        .accessibilityHidden(true)
    }
}

private func hatchLines(in rect: CGRect, step: CGFloat = 3) -> Path {
    var lines = Path()
    var x = rect.minX - rect.height
    while x < rect.maxX + rect.height {
        lines.move(to: CGPoint(x: x, y: rect.maxY))
        lines.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
        x += step
    }
    return lines
}

/// Temperature drawn over the CPU chart. `levels` are on the chart's 0...100 axis; nil leaves a gap.
private struct TemperatureLine: View {
    var levels: [Double?]

    var body: some View {
        Canvas { context, size in
            var line = Path()
            for run in ChartScale.runs(levels) {
                for index in run {
                    let point = CGPoint(
                        x: ChartScale.x(index: index, count: levels.count, width: size.width),
                        y: ChartScale.y(level: levels[index] ?? 0, height: size.height)
                    )
                    if index == run.lowerBound { line.move(to: point) } else { line.addLine(to: point) }
                }
            }
            guard !line.isEmpty else { return }
            let width = SeriesStyle.temperatureWidth
            // A halo in the panel colour keeps the thin line readable where it crosses the CPU line.
            context.stroke(
                line,
                with: .color(Color(nsColor: .windowBackgroundColor).opacity(0.85)),
                style: StrokeStyle(lineWidth: width + 2.2, lineCap: .round, lineJoin: .round)
            )
            context.stroke(
                line,
                with: .color(SeriesStyle.temperature),
                style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(height: 26)
        .accessibilityHidden(true)
    }
}

/// Swap in use as a hatched band along the bottom of the memory chart, from zero to the swap total.
private struct SwapBand: View {
    var fractions: [Double?]

    var body: some View {
        Canvas { context, size in
            let color = SeriesStyle.swap
            let band = CGFloat(ChartScale.swapBandHeight)
            for run in ChartScale.runs(fractions) {
                var top = Path()
                for index in run {
                    let point = CGPoint(
                        x: ChartScale.x(index: index, count: fractions.count, width: size.width),
                        y: ChartScale.swapBandTop(fraction: fractions[index] ?? 0, height: size.height)
                    )
                    if index == run.lowerBound { top.move(to: point) } else { top.addLine(to: point) }
                }
                let startX = ChartScale.x(index: run.lowerBound, count: fractions.count, width: size.width)
                let endX = ChartScale.x(index: run.upperBound - 1, count: fractions.count, width: size.width)
                var area = top
                area.addLine(to: CGPoint(x: endX, y: size.height))
                area.addLine(to: CGPoint(x: startX, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .color(color.opacity(0.12)))
                context.drawLayer { layer in
                    layer.clip(to: area)
                    layer.stroke(
                        hatchLines(in: CGRect(x: 0, y: size.height - band, width: size.width, height: band)),
                        with: .color(color.opacity(0.45)),
                        style: StrokeStyle(lineWidth: 0.9)
                    )
                }
                context.stroke(top, with: .color(color), style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(height: 26)
        .accessibilityHidden(true)
    }
}

private struct LevelSparkline: View {
    var values: [Double]

    var body: some View {
        Canvas { context, size in
            guard values.count >= 2 else { return }
            var line = Path()
            let last = CGFloat(values.count - 1)
            for (index, value) in values.enumerated() {
                let x = size.width * CGFloat(index) / last
                let y = size.height * (1 - CGFloat(min(max(value, 0), 100) / 100))
                let point = CGPoint(x: x, y: y)
                if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .color(Color.accentColor.opacity(0.18)))
            context.stroke(
                line,
                with: .color(Color.accentColor),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(height: 26)
        .accessibilityHidden(true)
    }
}

#Preview("Signed in") {
    UsagePanelView(
        content: PanelContent(
            cpuPercent: 12,
            cpuHistory: [22, 28, 18, 14, 16, 12, 19, 11, 9, 13, 12],
            memoryUsed: 18_400_000_000,
            memoryTotal: 36_000_000_000,
            memoryHistory: [44, 45, 47, 46, 48, 49, 50, 51, 50, 51, 51],
            networkDown: 1_250_000,
            networkUp: 84_000,
            networkDownHistory: [400_000, 900_000, 1_250_000, 700_000],
            networkUpHistory: [40_000, 80_000, 84_000, 50_000],
            disk: DiskStatus(freeBytes: 148_000_000_000, totalBytes: 460_000_000_000),
            battery: BatteryStatus(percent: 86, source: .charging, minutesRemaining: 75, chargeWatts: 45),
            planName: "Pro+",
            rows: [
                UsageRow(id: "grok", title: "Grok Bot", detail: "", percent: 12.7, resetsAt: Date().addingTimeInterval(3 * 86_400)),
                UsageRow(id: "cursor", title: "Grok Build models", detail: "", percent: 34.4, resetsAt: Date().addingTimeInterval(8 * 86_400)),
                UsageRow(id: "other", title: "Other models", detail: "", percent: 0, resetsAt: Date().addingTimeInterval(8 * 86_400))
            ],
            isRefreshing: false,
            sessionLabel: "Grok Build",
            hasPastedToken: false,
            antigravity: .pools([
                AntigravityPool(
                    id: "gemini", name: "Gemini models", shortName: "Gemini",
                    fiveHour: AntigravityBucket(window: .fiveHour, percentUsed: 78, resetsAt: Date().addingTimeInterval(12_000)),
                    weekly: AntigravityBucket(window: .weekly, percentUsed: 46, resetsAt: Date().addingTimeInterval(4 * 86_400))
                ),
                AntigravityPool(
                    id: "third-party", name: "Claude & GPT models", shortName: "Claude & GPT",
                    fiveHour: AntigravityBucket(window: .fiveHour, percentUsed: 0, resetsAt: nil),
                    weekly: AntigravityBucket(window: .weekly, percentUsed: 0, resetsAt: nil)
                )
            ])
        ),
        actions: PanelActions(refresh: {}, quit: {}, openCursor: {}, openDashboard: {}, openActivityMonitor: {}, saveToken: { _ in nil }, forgetToken: {})
    )
}

#Preview("Desktop") {
    UsagePanelView(
        content: PanelContent(
            cpuPercent: 8,
            cpuHistory: [4, 6, 5, 8],
            memoryUsed: 6_080_000_000,
            memoryTotal: 8_000_000_000,
            memoryHistory: [70, 72, 74, 76],
            networkDown: 1_300,
            networkUp: 984,
            networkDownHistory: [100, 1_300, 400, 200],
            networkUpHistory: [80, 984, 100, 90],
            disk: DiskStatus(freeBytes: 148_000_000_000, totalBytes: 460_000_000_000),
            rows: [],
            isRefreshing: false,
            hasPastedToken: false
        ),
        actions: PanelActions(refresh: {}, quit: {}, openCursor: {}, openDashboard: {}, openActivityMonitor: {}, saveToken: { _ in nil }, forgetToken: {})
    )
}

#Preview("Sign in") {
    UsagePanelView(
        content: PanelContent(
            cpuPercent: 8,
            cpuHistory: [4, 6, 5, 8],
            memoryUsed: 20_000_000_000,
            memoryTotal: 36_000_000_000,
            memoryHistory: [52, 53, 55, 56],
            rows: [],
            authMessage: "Cursor is not signed in on this Mac.",
            isRefreshing: false,
            hasPastedToken: false,
            antigravity: .notRunning
        ),
        actions: PanelActions(refresh: {}, quit: {}, openCursor: {}, openDashboard: {}, openActivityMonitor: {}, saveToken: { _ in nil }, forgetToken: {})
    )
}
