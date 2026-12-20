import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var model = SubtitleViewModel()
    @State private var showingImporter = false
    @State private var showingExporter = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                Spacer(minLength: 24)
                Image(systemName: "captions.bubble.fill")
                    .font(.system(size: 54, weight: .medium))
                    .foregroundStyle(.cyan)
                Text("SubForge")
                    .font(.largeTitle.bold())
                Text("Turn video speech into English subtitles. All processing stays on your iPhone.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                Button {
                    showingImporter = true
                } label: {
                    Label("Choose video from Files", systemImage: "folder")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(.cyan, in: RoundedRectangle(cornerRadius: 14))
                        .foregroundStyle(.black)
                }
                .disabled(model.isWorking)
                .padding(.horizontal)
                .fileImporter(
                    isPresented: $showingImporter,
                    // Use the broad file-system type so Files doesn't disable video
                    // providers whose advertised UTI is not public.movie.
                    // The selected item is validated as a real video in the view model.
                    allowedContentTypes: [.item],
                    allowsMultipleSelection: false,
                    onCompletion: { result in
                        model.handleImport(result)
                    },
                    onCancellation: {
                        model.status = "No video selected."
                    }
                }

                if let name = model.videoName {
                    Label(name, systemImage: "video")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.horizontal)
                }

                if model.isWorking {
                    VStack(spacing: 10) {
                        ProgressView()
                            .tint(.cyan)
                        Text(model.status)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 28)
                } else if !model.status.isEmpty {
                    Text(model.status)
                        .font(.footnote)
                        .foregroundStyle(model.errorMessage == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.red))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                if model.canExport {
                    Button {
                        showingExporter = true
                    } label: {
                        Label("Export English subtitles (.srt)", systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(.white, in: RoundedRectangle(cornerRadius: 14))
                            .foregroundStyle(.black)
                    }
                    .padding(.horizontal)
                }

                Spacer()
                Text("First use downloads the speech model. After that, transcription works offline.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)
                    .padding(.bottom, 16)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if model.isWorking {
                        Button("Cancel") { model.cancel() }
                    }
                }
            }
            .fileExporter(
                isPresented: $showingExporter,
                document: SRTDocument(text: model.srtText),
                contentType: UTType(filenameExtension: "srt") ?? .plainText,
                defaultFilename: model.outputFilename
            ) { result in
                if case .success = result { model.status = "SRT exported successfully." }
                if case let .failure(error) = result { model.status = error.localizedDescription }
            }
            .alert("Something went wrong", isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { model.errorMessage = nil }
            } message: {
                Text(model.errorMessage ?? "")
            }
        }
    }
}
