import SwiftUI

struct ProviderView: View {
    @ObservedObject var runtime: MagpieAppModel
    @State private var showingAdd = false

    var body: some View {
        MagpieNavigation {
            List {
                Section {
                    ForEach(runtime.providers) { provider in
                        NavigationLink {
                            ProviderEditorView(runtime: runtime, provider: provider)
                        } label: {
                            providerRow(provider)
                        }
                        .listRowBackground(Color.clear)
                    }
                    .onDelete { offsets in
                        offsets.map { runtime.providers[$0] }.forEach(runtime.removeProvider)
                    }
                } header: {
                    Text("Configured providers")
                }
            }
            .magpieListBackgroundHidden()
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Providers")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showingAdd = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add provider")
                }
            }
            .sheet(isPresented: $showingAdd) {
                ProviderEditorView(runtime: runtime)
            }
        }
    }

    private func providerRow(_ provider: Provider) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "server.rack")
                .foregroundStyle(provider.enabled ? Color.accentColor : Color.secondary)
                .frame(width: 36, height: 36)
                .background((provider.enabled ? Color.accentColor : Color.secondary).opacity(0.13), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(provider.name)
                    .font(.headline)
                Text(provider.baseURL)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Text(provider.enabled ? "On" : "Off")
                .font(.caption.weight(.semibold))
                .foregroundStyle(provider.enabled ? Color.green : Color.secondary)
        }
        .padding(.vertical, 7)
    }
}

struct ProviderEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var runtime: MagpieAppModel
    private let provider: Provider?
    @State private var name: String
    @State private var baseURL: String
    @State private var model: String
    @State private var enabled: Bool

    init(runtime: MagpieAppModel, provider: Provider? = nil) {
        self.runtime = runtime
        self.provider = provider
        _name = State(initialValue: provider?.name ?? "")
        _baseURL = State(initialValue: provider?.baseURL ?? "https://")
        _model = State(initialValue: provider?.model ?? "")
        _enabled = State(initialValue: provider?.enabled ?? true)
    }

    var body: some View {
        MagpieNavigation {
            Form {
                Section("Connection") {
                    TextField("Name", text: $name)
                    TextField("Base URL", text: $baseURL)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    TextField("Model", text: $model)
                        .textInputAutocapitalization(.never)
                    Toggle("Enabled", isOn: $enabled)
                }
            }
            .navigationTitle(provider == nil ? "Add provider" : "Edit provider")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || baseURL.isEmpty)
                }
            }
        }
    }

    private func save() {
        if var provider {
            provider.name = name
            provider.baseURL = baseURL
            provider.model = model
            provider.enabled = enabled
            runtime.updateProvider(provider)
        } else {
            runtime.addProvider(name: name, baseURL: baseURL, protocolType: .openAIChat, apiKey: nil, model: model)
        }
        dismiss()
    }
}
