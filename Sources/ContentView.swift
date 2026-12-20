import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var model = SubtitleViewModel()
    @State private var showingImporter = false
    @State private var showingExporter = false
    @State private var isDropTargeted = false

    private let videoTypes: [UTType] = [.movie, .video, .mpeg4Movie, .quickTimeMovie]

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

                VStack(spacing: 12) {
                    Image(systemName: isDropTargeted ? "arrow.down.to.line" : "hand.draw")
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(.cyan)
                    Text(isDropTargeted ? "Release to import video" : "Drag a video here")
                        .font(.headline)
                    Text("In Files, touch and hold the video, drag it into SubForge, then release.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 150)
                .padding(16)
                .background(isDropTargeted ? Color.cyan.opacity(0.16) : Color.cyan.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 18))
                .overlay {
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                        .foregroundStyle(isDropTargeted ? Color.cyan : Color.secondary.opacity(0.45))
                }
                .padding(.horizontal)
                .contentShape(RoundedRectangle(cornerRadius: 18))
                .onDrop(of: videoTypes, isTargeted: $isDropTargeted) { providers in
                    model.handleDrop(providers: providers)
                }
                .disabled(model.isWorking)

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

                if let name = model.videoName {
                    Label(name, systemImage: "video")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.horizontal)
                }

                if model.isWorking {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Live transcription")
                                    .font(.headline)
                                Text(model.status)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(Int(model.progress * 100))%")
                                .font(.headline.monospacedDigit())
                                .foregroundStyle(.cyan)
                        }

                        ProgressView(value: model.progress)
                            .tint(.cyan)

                        if model.totalAudioSeconds > 0 {
                            Text("Last confirmed subtitle: \(SRTFormatter.timestamp(model.reachedAudioSeconds)) / \(SRTFormatter.timestamp(model.totalAudioSeconds))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if let remaining = model.estimatedRemainingSeconds, remaining > 0.5 {
                            Text("Approximate time remaining: \(SRTFormatter.timestamp(Float(remaining)))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        if !model.liveTranscriptText.isEmpty || !model.livePartialText.isEmpty {
                            Text("Latest recognized text")
                                .font(.subheadline.bold())

                            ScrollViewReader { proxy in
                                ScrollView {
                                    VStack(alignment: .leading, spacing: 8) {
                                        if !model.liveTranscriptText.isEmpty {
                                            Text(model.liveTranscriptText)
                                                .font(.system(.footnote, design: .monospaced))
                                                .foregroundStyle(.primary)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        if !model.livePartialText.isEmpty {
                                            Text(model.livePartialText)
                                                .font(.system(.footnote, design: .monospaced))
                                                .foregroundStyle(.cyan)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .id("live-transcript-tail")
                                }
                                .onChange(of: model.liveTranscriptText) { _, _ in
                                    withAnimation(.easeOut(duration: 0.15)) {
                                        proxy.scrollTo("live-transcript-tail", anchor: .bottom)
                                    }
                                }
                            }
                            .frame(height: 205)
                            .background(.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                        }

                        Text("Confirmed lines appear above; the blue line is the text currently being decoded.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 22)
                } else if !model.status.isEmpty {
                    Text(model.status)
                        .font(.footnote)
                        .foregroundStyle(model.errorMessage == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.red))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                if !model.srtText.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Transcript and subtitles")
                            .font(.headline)
                        Text("You can correct the text before exporting.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $model.srtText)
                            .font(.system(.footnote, design: .monospaced))
                            .frame(minHeight: 180)
                            .padding(6)
                            .overlay {
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                            }
                    }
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
            .fileImporter(
                isPresented: $showingImporter,
                // Accept Files-provider video formats broadly; validate the actual video track after selection.
                allowedContentTypes: [.item],
                allowsMultipleSelection: false,
                onCompletion: { result in
                    model.handleImport(result)
                },
                onCancellation: {
                    model.status = "No video selected."
                }
            )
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
