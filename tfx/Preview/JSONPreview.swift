#if os(macOS)
import AppKit
import Foundation
import SwiftUI

/// Rendered JSON preview.
///
/// Loads the file off the main thread, parses it with `JSONSerialization`,
/// and pretty-prints it (sorted keys, no escaped slashes) into the same
/// monospaced `NSTextView` used by `RawTextPreview`. When parsing fails the
/// raw file contents are shown so the user can still inspect the file.
struct JSONPreview: NSViewRepresentable {
    let url: URL
    var isRendered: Binding<Bool> = .constant(false)
    @Environment(\.design) private var design
    @Environment(\.theme) private var theme

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        MonospacedTextPreviewView.makeScrollView(
            fonts: design.fonts,
            textColor: NSColor(theme.fileForeground)
        )
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        nsView.drawsBackground = false
        nsView.backgroundColor = .clear

        if let textView = nsView.documentView as? NSTextView {
            textView.font = design.fonts.nsFont(for: .previewCode)
            textView.drawsBackground = false
            textView.backgroundColor = .clear
            textView.textColor = NSColor(theme.fileForeground)
        }

        guard context.coordinator.currentURL != url else { return }

        context.coordinator.cancellation?.cancel()
        let cancellation = PreviewLoadCancellation()
        context.coordinator.cancellation = cancellation
        context.coordinator.currentURL = url
        context.coordinator.generation += 1
        let generation = context.coordinator.generation
        let targetURL = url

        guard let textView = nsView.documentView as? NSTextView else { return }
        textView.string = ""

        DispatchQueue.global(qos: .userInitiated).async {
            guard !cancellation.isCancelled else { return }
            let outcome = PreviewTextLoader.load(at: targetURL)
            guard !cancellation.isCancelled else { return }
            let displayed: String
            let didRender: Bool
            switch outcome {
            case let .success(text):
                // The shared loader returns a UTF-8 string; convert
                // back to bytes for the JSON parser so the existing
                // pretty-printer path stays untouched.
                let formatted = Self.prettyPrint(data: Data(text.utf8))
                displayed = formatted ?? text
                didRender = formatted != nil
            case let .tooLarge(actualBytes):
                displayed = PreviewTextLoader.tooLargeMessage(actualBytes: actualBytes)
                didRender = false
            case .unreadable:
                displayed = String(localized: "Unable to read file")
                didRender = false
            }

            DispatchQueue.main.async {
                guard
                    context.coordinator.generation == generation,
                    !cancellation.isCancelled
                else {
                    return
                }
                textView.string = displayed
                textView.scroll(.zero)
                isRendered.wrappedValue = didRender
            }
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.generation += 1
        coordinator.cancellation?.cancel()
        coordinator.cancellation = nil
    }

    private static func prettyPrint(data: Data) -> String? {
        guard
            let object = try? JSONSerialization.jsonObject(with: data, options: [.allowFragments]),
            let prettyData = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
            ),
            let prettyString = String(data: prettyData, encoding: .utf8)
        else {
            return nil
        }
        return prettyString
    }

    final class Coordinator {
        var currentURL: URL?
        var generation = 0
        var cancellation: PreviewLoadCancellation?
    }
}

#endif
