#if os(macOS)
import SwiftUI

struct FileOperationProgressCard: View {
    @ObservedObject var operation: FileOperationProgressViewModel
    @Environment(\.design) private var design
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(operation.state == .running ? operation.kind.title : operation.state.title)
                        .font(design.fonts.swiftUIFont(for: .statusLine, weight: .semibold))
                    if !operation.currentFileName.isEmpty {
                        Text(operation.currentFileName)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(theme.secondaryForeground)
                    }
                }
                if !operation.state.isFinished {
                    ProgressView(value: max(0, min(1, operation.fractionCompleted)))
                        .progressViewStyle(.linear)
                }
                if let source = operation.sourceURLs.first {
                    Text(source.path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(operation.sourceURLs.map(\.path).joined(separator: "\n"))
                }
                if let destination = operation.destinationURLs.first {
                    Text(destination.path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(operation.destinationURLs.map(\.path).joined(separator: "\n"))
                }
                ForEach(Array(operation.errorMessages.enumerated()), id: \.offset) { _, message in
                    Text(message)
                        .font(design.fonts.swiftUIFont(for: .caption))
                        .foregroundStyle(theme.secondaryForeground)
                        .textSelection(.enabled)
                }
                if !operation.localizedDescription.isEmpty {
                    Text(operation.localizedDescription)
                        .font(design.fonts.swiftUIFont(for: .caption))
                        .foregroundStyle(theme.secondaryForeground)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !operation.state.isFinished {
                Button {
                    operation.cancel()
                } label: {
                    Text(operation.cancellationRequested ? "Cancelling…" : "Cancel")
                }
                .buttonStyle(.bordered)
                .disabled(operation.cancellationRequested)
            }
        }
        .font(design.fonts.swiftUIFont(for: .statusLine))
        .padding(10)
        .background(theme.statusLineBackground.opacity(design.opacity.background))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(theme.paneBorderActive, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

#endif
