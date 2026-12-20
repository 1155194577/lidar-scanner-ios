import SwiftUI
import UIKit

struct OnlineShareButton: View {
    let files: [URL]
    var optionalSTL: URL? = nil
    @EnvironmentObject private var featureStore: FeatureStore
    @AppStorage(ScanShareService.baseURLKey) private var baseURL = ScanShareService.defaultBaseURL
    @State private var uploading = false
    @State private var link: Link?
    @State private var error: String?

    var body: some View {
        if featureStore.isEnabled(.cloudShare) {
            shareButton
        }
    }

    private var shareButton: some View {
        Button {
            uploading = true
        } label: {
            if uploading {
                ProgressView("Uploading model…")
            } else {
                Label("Share Online", systemImage: "link")
            }
        }
        .disabled(uploading)
        .accessibilityIdentifier("shareOnlineButton")
        .task(id: uploading) {
            guard uploading else { return }
            defer { uploading = false }
            do {
                let server = baseURL
                let token = ScanShareService.tokenAccount(for: server).flatMap(KeychainStore.read)
                let service = try ScanShareService(baseURL: server, token: token)
                let url = try await service.upload(files, optionalSTL: optionalSTL)
                try Task.checkCancellation()
                link = Link(url: url)
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
        .sheet(item: $link) { link in
            NavigationStack {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Anyone with this link can view and download the model.")
                    Text(link.url.absoluteString)
                        .font(.footnote)
                        .textSelection(.enabled)
                    Button {
                        UIPasteboard.general.url = link.url
                    } label: {
                        Label("Copy Link", systemImage: "doc.on.doc")
                    }
                    ShareLink(item: link.url) {
                        Label("Share Link", systemImage: "square.and.arrow.up")
                    }
                    Spacer(minLength: 0)
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .navigationTitle("Viewer Link")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { self.link = nil }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .alert("Couldn't Share Online", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private struct Link: Identifiable {
        let url: URL
        var id: URL { url }
    }
}
