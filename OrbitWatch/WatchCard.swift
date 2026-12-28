import SwiftUI

extension Presence {
    var watchTint: Color {
        switch self {
        case .online: .green
        case .stale: .orange
        case .offline: .red
        case .unknown: .gray
        }
    }
}

struct WatchCard: View {
    let device: WatchDevice
    let open: () -> Void

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 10)) { _ in
            let now = Date()
            let state = device.reading?.presence(at: now) ?? .unknown
            let metrics = device.reading?.current(at: now)
            Button(action: open) {
                VStack(spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: device.symbol).font(.callout.weight(.medium)).foregroundStyle(.cyan)
                        Text(device.name).font(.system(.headline, design: .rounded).weight(.bold))
                            .lineLimit(1).minimumScaleFactor(0.65)
                    }
                    HStack(spacing: 5) {
                        Circle().fill(state.watchTint).frame(width: 6, height: 6)
                        Text(state.rawValue)
                        if let time = metrics == nil ? device.reading?.checked : device.reading?.sampled {
                            Text("·").foregroundStyle(.secondary)
                            Text(time, style: .time).foregroundStyle(.secondary)
                        }
                    }.font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.76)
                    HStack(spacing: 10) {
                        dial("CPU", metrics?.cpu, .cyan)
                        dial("RAM", metrics?.ramPercent, .purple)
                        dial("Disk", metrics?.diskPercent, .mint)
                    }.padding(.vertical, 3)
                    HStack(spacing: 4) {
                        if let job = device.job, job.valid(for: device.id) {
                            Label(job.phase.title, systemImage: job.phase.symbol).foregroundStyle(.cyan)
                        } else if let metrics, metrics.power != "Unavailable" {
                            Image(systemName: "bolt.fill").foregroundStyle(.yellow)
                            Text(metrics.power)
                        } else {
                            Text("Details")
                        }
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    }.font(.caption2).lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(.secondary)
                }.padding(.horizontal, 8).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("watchDevice." + device.name)
            .accessibilityHint("Show device details")
            .dynamicTypeSize(...DynamicTypeSize.large)
        }
    }

    private func dial(_ label: String, _ value: Double?, _ tint: Color) -> some View {
        VStack(spacing: 3) {
            ZStack {
                Circle().stroke(tint.opacity(0.23), lineWidth: 5)
                Circle().trim(from: 0, to: (value ?? 0) / 100)
                    .stroke(tint.gradient, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(value.map { "\(Int($0.rounded()))%" } ?? "—")
                    .font(.system(.footnote, design: .rounded).weight(.semibold))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55).padding(3)
            }.aspectRatio(1, contentMode: .fit).frame(maxHeight: 58)
            Text(label).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
    }
}

struct WatchDetails: View {
    let device: WatchDevice
    let store: WatchStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: Date(), by: 10)) { _ in
                let state = device.reading?.presence(at: Date()) ?? .unknown
                let values = device.reading?.current(at: Date())
                List {
                    NavigationLink {
                        WatchComposer(host: device.id, name: device.name)
                    } label: {
                        Label("Задание OMP", systemImage: "mic.fill").foregroundStyle(.cyan)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Label(state.rawValue, systemImage: "circle.fill").foregroundStyle(state.watchTint)
                        if let date = values == nil ? device.reading?.checked : device.reading?.sampled {
                            Text(date, style: .relative).foregroundStyle(.secondary).font(.caption2)
                        }
                        if let folder = device.folder { Text(folder).font(.caption2) }
                    }
                    if let job = device.job, job.valid(for: device.id) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(job.phase.title, systemImage: job.phase.symbol).foregroundStyle(.cyan)
                            Text(job.date, style: .relative).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    if let values {
                        if let cpu = values.cpu { stat("CPU", "\(Int(cpu.rounded()))%") }
                        if let used = values.ram, let total = values.memory {
                            stat("Memory", usage(used, total, .memory))
                        }
                        if let used = values.disk, let total = values.capacity {
                            stat("Disk", usage(used, total, .file))
                        }
                        stat("Power", values.power)
                        if let duration = values.uptime { stat("Uptime", MachineMetrics.duration(duration)) }
                    } else {
                        Text("Use Live activity over SSH on iPhone or connect a private collector for fresh readings.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    if let notice = store.notice { Text(notice).font(.caption2).foregroundStyle(.orange) }
                    Button(store.loading ? "Syncing…" : "Refresh", systemImage: "arrow.clockwise") {
                        store.refresh(force: true)
                    }.disabled(store.loading)
                }
            }
            .navigationTitle(device.name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back to devices", systemImage: "chevron.backward") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
        }
    }

    private func usage(_ used: Int64, _ total: Int64, _ style: ByteCountFormatter.CountStyle) -> String {
        ByteCountFormatter.string(fromByteCount: used, countStyle: style) + " / " +
        ByteCountFormatter.string(fromByteCount: total, countStyle: style)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.body.weight(.medium)).monospacedDigit()
        }
    }
}
