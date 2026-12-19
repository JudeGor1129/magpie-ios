import SwiftUI

struct RoutesView: View {
    @ObservedObject var runtime: MagpieAppModel
    @State private var showingAdd = false

    var body: some View {
        MagpieNavigation {
            List {
                Section {
                    ForEach(runtime.routeGroups) { route in
                        RouteRow(route: route, providerName: providerName(for: route))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                showingAdd = false
                            }
                            .listRowBackground(Color.clear)
                    }
                    .onDelete { offsets in
                        runtime.removeRoute(at: offsets)
                    }
                } header: {
                    Text("Request routing")
                } footer: {
                    Text("Routes are evaluated from top to bottom by the runtime.")
                }
            }
            .magpieListBackgroundHidden()
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Routes")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        addRoute()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add route")
                }
            }
        }
    }

    private func providerName(for route: RouteGroup) -> String {
        runtime.providers.first(where: { $0.id == route.targetProviderID })?.name ?? "Unassigned"
    }

    private func addRoute() {
        runtime.addRoute()
    }
}

struct RouteRow: View {
    let route: RouteGroup
    let providerName: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "arrow.triangle.branch")
                .foregroundStyle(route.enabled ? Color.accentColor : Color.secondary)
                .frame(width: 36, height: 36)
                .background((route.enabled ? Color.accentColor : Color.secondary).opacity(0.13), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(route.name)
                    .font(.headline)
                Text(route.match)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Text(providerName)
                    .font(.caption2)
                    .foregroundStyle(.tint)
            }
            Spacer()
            Image(systemName: route.enabled ? "checkmark.circle.fill" : "pause.circle")
                .foregroundStyle(route.enabled ? Color.green : Color.secondary)
        }
        .padding(.vertical, 7)
    }
}
