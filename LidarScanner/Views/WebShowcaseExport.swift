import SwiftUI

struct WebShowcaseButton: View {
    let url: URL
    @Binding var source: URL?
    @EnvironmentObject private var featureStore: FeatureStore

    var body: some View {
        if featureStore.isEnabled(.webShowcase) {
            Button {
                source = url
            } label: {
                Label("Export 3D Web Showcase", systemImage: "globe")
            }
            .accessibilityIdentifier("exportWebShowcaseButton")
        }
    }
}

extension View {
    func webShowcaseExport(_ source: Binding<URL?>) -> some View {
        modifier(WebShowcaseExport(source: source))
    }
}

private struct WebShowcaseExport: ViewModifier {
    @Binding var source: URL?
    @State private var archive: WebShowcaseArchive?
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .disabled(source != nil)
            .overlay {
                if source != nil {
                    ProgressView("Preparing 3D Web Showcase…")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .task(id: source) {
                guard let source else { return }
                defer { self.source = nil }
                do {
                    let result = try await WebShowcaseExporter.export(source)
                    try Task.checkCancellation()
                    archive = result
                } catch {
                    if !Task.isCancelled {
                        failure = error.localizedDescription
                    }
                }
            }
            .sheet(item: $archive) { archive in
                ActivityView(items: [archive.url]) { self.archive = nil }
            }
            .alert("Couldn’t Export 3D Web Showcase",
                   isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }
}
