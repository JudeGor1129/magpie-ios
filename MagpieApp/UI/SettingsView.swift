import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var runtime: MagpieAppModel
    @State private var showingExport = false
    @State private var exportData: Data?
    @State private var importError = false
    @State private var sharedExport: Data?

    var body: some View {
        MagpieNavigation {
            Form {
                Section("Runtime") {
                    HStack {
                        Label("Status", systemImage: runtime.isRunning ? "bolt.fill" : "pause.fill")
                        Spacer()
                        Text(runtime.isRunning ? "Running" : "Stopped")
                            .foregroundStyle(.secondary)
                    }
                    Button(runtime.isRunning ? "Stop runtime" : "Start runtime") {
                        runtime.toggle()
                    }
                }
                Section("Configuration") {
                    Button {
                        exportData = runtime.exportConfiguration()
                        showingExport = exportData != nil
                    } label: {
                        Label("Export configuration", systemImage: "square.and.arrow.up")
                    }
                    shareLastExport
                        .disabled(exportData == nil)
                    Button {
                        importError = true
                    } label: {
                        Label("Import via deep link", systemImage: "arrow.down.doc")
                    }
                }
                Section("App Group") {
                    MagpieLabeledRow("Shared inbox", value: "\(runtime.inboxCount) files")
                    Text("magpie://import?payload=...")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Section("About") {
                    MagpieLabeledRow("Version", value: "1.0")
                    MagpieLabeledRow("Minimum iOS", value: Bundle.main.object(forInfoDictionaryKey: "MinimumOSVersion") as? String ?? "15.0")
                }
            }
            .navigationTitle("Settings")
            .fileExporter(isPresented: $showingExport, document: MagpieExportDocument(data: exportData ?? Data()), contentType: .json, defaultFilename: "magpie-config.json") { _ in }
            .alert("Import configuration", isPresented: $importError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Open a magpie://import deep link with a base64 encoded JSON payload.")
            }
            .sheet(isPresented: Binding(get: { sharedExport != nil }, set: { if !$0 { sharedExport = nil } })) {
                if let sharedExport { ConfigurationActivitySheet(data: sharedExport) }
            }
        }
    }

    @ViewBuilder
    private var shareLastExport: some View {
        if #available(iOS 16.0, *) {
            ShareLink(item: exportData ?? Data(), preview: SharePreview("Magpie configuration", image: Image(systemName: "gearshape"))) {
                Label("Share last export", systemImage: "arrow.up.forward.square")
            }
        } else {
            Button {
                sharedExport = exportData
            } label: {
                Label("Share last export", systemImage: "arrow.up.forward.square")
            }
        }
    }
}

private struct ConfigurationActivitySheet: UIViewControllerRepresentable {
    let data: Data

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let item = NSItemProvider()
        item.suggestedName = "magpie-config.json"
        item.registerDataRepresentation(forTypeIdentifier: UTType.json.identifier, visibility: .all) { completion in
            completion(data, nil)
            return nil
        }
        return UIActivityViewController(activityItemsConfiguration: UIActivityItemsConfiguration(itemProviders: [item]))
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct MagpieExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
