import SwiftUI

/// Live Mac readings, shared by the menu bar panel and the Overview pane.
struct SummaryCard: View {
    @Environment(SystemStats.self) private var stats
    @Environment(\.cardStyle) private var style

    var body: some View {
        Card(nil) {
            HStack(spacing: style == .panel ? 18 : 24) {
                BigStat("CPU", Format.percent(stats.cpu), Theme.text, dot: Palette.cpu)
                BigStat("RAM", Format.percent(stats.memory.pressure), Theme.text, dot: Palette.ram)
                BigStat("SSD", Format.percent(stats.disk.fraction), Theme.text, dot: Palette.ssd)
                Spacer(minLength: 0)
            }
            CPUBars(history: stats.cpuHistory)
                .frame(height: style == .panel ? 22 : 30)
            HStack(spacing: 14) {
                Legend(Palette.user, "User", Format.percent(stats.cpuUser))
                Legend(Palette.system, "System", Format.percent(stats.cpuSystem))
            }
        }
    }
}

struct MemoryCard: View {
    @Environment(SystemStats.self) private var stats

    var body: some View {
        let m = stats.memory
        let parts: [(String, UInt64, Color)] = [
            ("Wired", m.wired, Palette.wired), ("App", m.used, Palette.app), ("Compressed", m.compressed, Palette.compressed),
            ("Cached", m.cache, Palette.cache), ("Free", m.free, Palette.free),
        ]
        Card("Memory", trailing: Format.memory(m.total)) {
            StackedBar(parts: parts.map { (Double($0.1), $0.2) }, total: Double(m.total))
            LegendGrid {
                ForEach(parts, id: \.0) { Legend($0.2, $0.0, Format.memory($0.1), stacked: true) }
            }
        }
    }
}

struct DiskCard: View {
    @Environment(SystemStats.self) private var stats
    @Environment(JunkModel.self) private var junk
    @Environment(DuplicatesModel.self) private var duplicates

    var body: some View {
        let d = stats.disk
        let cleanable = junk.totalBytes + duplicates.wasted
        Card("Macintosh HD", trailing: "\(d.available.bytes) free of \(d.total.bytes)") {
            StackedBar(parts: [(Double(max(0, d.used - cleanable)), Palette.ssd), (Double(min(cleanable, d.used)), Palette.free)],
                       total: Double(d.total))
            HStack(spacing: 14) {
                Legend(Palette.ssd, "Used", d.used.bytes)
                Legend(Palette.free, "Reclaimable", cleanable > 0 ? cleanable.bytes : "Scan to measure")
            }
        }
    }
}
