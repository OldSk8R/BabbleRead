
import SwiftUI
import UIKit

struct ComicReaderView: View {

    let pages: [URL]

    @State private var currentPage = 0
    @State private var recognizedLines: [OCRTextLine] = []
    @State private var recognizedBlocks: [OCRTextBlock] = []
    @State private var selectedBlock: OCRTextBlock?
    @State private var showingOCR = false
    @State private var isRecognizing = false
    @State private var errorMessage: String?

    var body: some View {

        TabView(selection: $currentPage) {

            ForEach(Array(pages.enumerated()), id: \.offset) { index, url in

                VStack(spacing: 0) {

                    GeometryReader { geometry in

                        if let image = UIImage(contentsOfFile: url.path) {

                            let imageRect = aspectFitRect(
                                imageSize: image.size,
                                in: geometry.size
                            )

                            ZStack(alignment: .topLeading) {

                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(
                                        width: geometry.size.width,
                                        height: geometry.size.height
                                    )

                                ForEach(recognizedLines) { line in

                                    let box = CGRect(
                                        x: imageRect.minX +
                                            line.boundingBox.minX * imageRect.width,

                                        y: imageRect.minY +
                                            (1 - line.boundingBox.maxY) *
                                            imageRect.height,

                                        width: line.boundingBox.width *
                                            imageRect.width,

                                        height: line.boundingBox.height *
                                            imageRect.height
                                    )

                                    Rectangle()
                                        .stroke(.yellow, lineWidth: 2)
                                        .frame(
                                            width: box.width,
                                            height: box.height
                                        )
                                        .position(
                                            x: box.midX,
                                            y: box.midY
                                        )
                                }
                                
                                
                                ForEach(recognizedBlocks) { block in

                                    let box = CGRect(
                                        x: imageRect.minX +
                                            block.boundingBox.minX * imageRect.width,

                                        y: imageRect.minY +
                                            (1 - block.boundingBox.maxY) *
                                            imageRect.height,

                                        width: block.boundingBox.width *
                                            imageRect.width,

                                        height: block.boundingBox.height *
                                            imageRect.height
                                    )

                                    Button {

                                        selectedBlock = block
                                        showingOCR = true

                                    } label: {

                                        Rectangle()
                                            .fill(Color.blue.opacity(0.12))
                                            .overlay {
                                                Rectangle()
                                                    .stroke(Color.cyan, lineWidth: 1)
                                            }
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .frame(
                                        width: max(box.width, 24),
                                        height: max(box.height, 24)
                                    )
                                    .position(
                                        x: box.midX,
                                        y: box.midY
                                    )
                                }
 
                            }

                        } else {
                            Text("Bild nicht lesbar")
                        }
                    }

                    Text("Seite \(index + 1) von \(pages.count)")
                        .font(.caption)
                        .padding()
                }
                .tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .automatic))
        .background(.black)
        .navigationTitle("Comic Reader")
        .navigationBarTitleDisplayMode(.inline)

        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {

                Button {
                    recognizeCurrentPage()
                } label: {

                    if isRecognizing {
                        ProgressView()
                    } else {
                        Label(
                            "Text erkennen",
                            systemImage: "text.viewfinder"
                        )
                    }
                }
                .disabled(isRecognizing)
            }
        }

        .onChange(of: currentPage) { _, _ in
            recognizedLines = []
            recognizedBlocks = []
            selectedBlock = nil
            showingOCR = false
        }


        .sheet(isPresented: $showingOCR) {

            NavigationStack {

                Group {

                    if let selectedBlock {

                        TranslationDetailView(block: selectedBlock)

//                        VStack(alignment: .leading, spacing: 16) {
//
//                            Text("Originaltext")
//                                .font(.headline)
//
//                            Text(selectedBlock.text)
//                                .font(.title3)
//                                .frame(
//                                    maxWidth: .infinity,
//                                    alignment: .leading
//                                )
//
//                            Divider()
//
//                            Text("Übersetzung")
//                                .font(.headline)
//
//                            Text("Die Übersetzung folgt in einer späteren Lektion.")
//                                .foregroundStyle(.secondary)
//
//                            Spacer()
//                        }
//                        .padding()

                    } else {
                        
                        List(recognizedBlocks) { block in

                            Button {
                                selectedBlock = block
                            } label: {

                                VStack(alignment: .leading, spacing: 6) {

                                    Text(block.text)
                                        .foregroundStyle(.primary)

                                    Text(
                                        "\(block.lines.count) erkannte Textzeilen"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                     
                }
                .navigationTitle(
                    selectedBlock == nil
                        ? "Erkannter Text"
                        : "Textblock"
                )
                .toolbar {

                    ToolbarItem(placement: .topBarLeading) {

                        if selectedBlock != nil {

                            Button("Zurück") {
                                selectedBlock = nil
                            }
                        }
                    }

                    ToolbarItem(placement: .topBarTrailing) {

                        Button("Fertig") {
                            showingOCR = false
                            selectedBlock = nil
                        }
                    }
                }
            }
        }


        .alert(
            "Texterkennung fehlgeschlagen",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                errorMessage = nil
            }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func recognizeCurrentPage() {

        guard pages.indices.contains(currentPage) else {
            return
        }

        isRecognizing = true
        recognizedLines = []

        let imageURL = pages[currentPage]

        Task {
            do {

                let lines = try await Task.detached(
                    priority: .userInitiated
                ) {
                    try OCRService.recognizeText(in: imageURL)
                }.value

                recognizedLines = lines
                recognizedBlocks = OCRService.groupIntoBlocks(lines)
                showingOCR = true

            } catch {
                errorMessage = error.localizedDescription
            }

            isRecognizing = false
        }
    }

    private func aspectFitRect(
        imageSize: CGSize,
        in containerSize: CGSize
    ) -> CGRect {

        guard imageSize.width > 0,
              imageSize.height > 0 else {
            return .zero
        }

        let scale = min(
            containerSize.width / imageSize.width,
            containerSize.height / imageSize.height
        )

        let width = imageSize.width * scale
        let height = imageSize.height * scale

        return CGRect(
            x: (containerSize.width - width) / 2,
            y: (containerSize.height - height) / 2,
            width: width,
            height: height
        )
    }
}
