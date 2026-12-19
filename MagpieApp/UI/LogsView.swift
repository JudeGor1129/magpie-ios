import SwiftUI

struct LogsView: View {
    @ObservedObject var runtime: MagpieAppModel
    @State private var search = ""

    private var filteredLogs: [RequestLog] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return runtime.logs }
        return runtime.logs.filter {
            $0.path.localizedCaseInsensitiveContains(query) ||
            $0.provider.localizedCaseInsensitiveContains(query) ||
            $0.method.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        MagpieNavigation {
            Group {
                if filteredLogs.isEmpty {
                    EmptyStateView(systemImage: "doc.text.magnifyingglass", title: "No matching logs", message: "Request activity will appear here when Magpie handles traffic.")
                } else {
                    List(filteredLogs) { log in
                        LogRow(log: log)
                            .listRowBackground(Color.clear)
                    }
                    .magpieListBackgroundHidden()
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Logs")
            .searchable(text: $search, prompt: "Path, method, provider")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Text("\(runtime.logs.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
