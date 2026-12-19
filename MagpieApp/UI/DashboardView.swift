import SwiftUI

struct DashboardView: View {
    @ObservedObject var runtime: MagpieAppModel

    private var recentLogs: ArraySlice<RequestLog> {
        runtime.logs.prefix(5)
    }

    var body: some View {
        MagpieNavigation {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    runtimeCard
                    metrics
                    recentActivity
                }
                .padding(20)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Magpie")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    StatusPill(title: runtime.isRunning ? "Running" : "Stopped", color: runtime.isRunning ? .green : .secondary)
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Gateway dashboard")
                .font(.largeTitle.bold())
            Text("Route requests across your configured providers.")
                .foregroundStyle(.secondary)
        }
    }

    private var runtimeCard: some View {
        LiquidGlassCard {
            HStack(spacing: 16) {
                Image(systemName: runtime.isRunning ? "bolt.fill" : "pause.fill")
                    .font(.title2)
                    .foregroundStyle(runtime.isRunning ? Color.green : Color.secondary)
                    .frame(width: 48, height: 48)
                    .background((runtime.isRunning ? Color.green : Color.secondary).opacity(0.15), in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(runtime.isRunning ? "Runtime is active" : "Runtime is paused")
                        .font(.headline)
                    Text(runtime.isRunning ? "Requests can flow through Magpie." : "Start the local gateway when ready.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(runtime.isRunning ? "Stop" : "Start") {
                    runtime.toggle()
                }
                .buttonStyle(LiquidGlassButtonStyle())
            }
        }
    }

    private var metrics: some View {
        HStack(spacing: 12) {
            metric(title: "Providers", value: "\(runtime.enabledProviderCount)", symbol: "server.rack")
            metric(title: "Routes", value: "\(runtime.enabledRouteCount)", symbol: "arrow.triangle.branch")
            metric(title: "Inbox", value: "\(runtime.inboxCount)", symbol: "tray")
        }
    }

    private func metric(title: String, value: String, symbol: String) -> some View {
        LiquidGlassCard {
            VStack(alignment: .leading, spacing: 9) {
                Image(systemName: symbol)
                    .foregroundStyle(.tint)
                Text(value)
                    .font(.title.bold())
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var recentActivity: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recent activity")
                .font(.title2.bold())
            LiquidGlassCard {
                if recentLogs.isEmpty {
                    EmptyStateView(systemImage: "clock", title: "No requests yet", message: "Activity will appear here when the runtime receives traffic.")
                        .frame(maxWidth: .infinity)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(recentLogs)) { log in
                            LogRow(log: log)
                            if log.id != recentLogs.last?.id {
                                Divider().padding(.vertical, 10)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct LogRow: View {
    let log: RequestLog

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: log.level == .error ? "xmark.octagon.fill" : "checkmark.circle.fill")
                .foregroundStyle(log.level == .error ? Color.red : Color.green)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(log.method) \(log.path)")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(log.provider)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(log.durationMilliseconds) ms")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}
