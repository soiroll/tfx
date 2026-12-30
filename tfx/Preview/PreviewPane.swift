#if os(macOS)
import SwiftUI

struct PreviewPane: View {
    enum PreviewDisplay: Equatable {
        case noPreview
        case rawSource
        case rendered
    }

    let urls: [URL]
    var directoryURLs: Set<URL> = []
    var showsFileInfo = true
    @State private var approvedExternalImageSelection: [URL]?
    private var allowsExternalImages: Bool {
        approvedExternalImageSelection == urls.map(\.standardizedFileURL)
    }
    /// Standardized URLs of the markdown files that actually reference a
    /// remote (`http`/`https`) image. Populated asynchronously by
    /// `detectExternalImages`; the "load external images" button only
    /// appears for files in this set.
    @State private var markdownURLsWithExternalImages: Set<URL> = []
    @PortableStorage("Preview.showsRawSource") private var showsRawSource = false
    @Environment(\.design) private var design
    @Environment(\.theme) private var theme
    @EnvironmentObject private var previewConfigurationStore: PreviewConfigurationStore
    @EnvironmentObject private var shortcutStore: ShortcutStore
    @State private var hoverHelpText: String = ""

    var body: some View {
        VStack(spacing: 0) {
            if shouldShowPreviewControls {
                previewControls
            }
            content
        }
        .background(previewBackground)
    }

    @ViewBuilder
    private var content: some View {
        Group {
            if urls.count == 1, let url = urls.first {
                SingleItemPreview(
                    url: url,
                    isDirectory: isDirectory(url),
                    infoItems: showsFileInfo ? previewConfigurationStore.configuration.infoItems : [],
                    hideMetadataWhenRendered: previewConfigurationStore.configuration.hideMetadataWhenRendered
                ) { isRendered in
                    preview(for: url, isRendered: isRendered)
                }
                .id(primaryPreviewTaskID(for: url))
            } else if !urls.isEmpty {
                VStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            ForEach(urls, id: \.self) { url in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(url.lastPathComponent)
                                        .textSelection(.enabled)
                                    if !isDirectory(url) && PreviewImage.supports(url) {
                                        PreviewImage(url: url)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(10)
                    }
                    if showsFileInfo && !previewConfigurationStore.configuration.infoItems.isEmpty {
                        PreviewSelectionInfo(urls: urls, directoryURLs: directoryURLs)
                    }
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(design.fonts.swiftUIFont(for: .title))
                    Text("No preview")
                }
                .font(design.fonts.swiftUIFont(for: .previewCode))
                .foregroundStyle(theme.secondaryForeground)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: urls) {
            resetExternalImageApprovalAfterViewUpdate()
        }
        .onChange(of: directoryURLs) {
            resetExternalImageApprovalAfterViewUpdate()
        }
        .onChange(of: showsRawSource) {
            resetExternalImageApprovalAfterViewUpdate()
        }
        .onChange(of: previewConfigurationStore.configuration) {
            resetExternalImageApprovalAfterViewUpdate()
        }
        .task(id: markdownURLs) {
            await detectExternalImages()
        }
    }

    /// Rendered Markdown files for which external image consent can matter.
    private var markdownURLs: [URL] {
        guard previewConfigurationStore.configuration.markdownExternalImages != .never else { return [] }
        return urls.filter {
            !isDirectory($0) &&
            PreviewKindCache.shared.kind(for: $0) == .markdown &&
            !shouldShowRawSource(for: $0) && !isForcedTextOrNoPreview(for: $0)
        }
    }

    /// Read each previewed markdown file off the main thread and record
    /// which ones reference an external image, so `shouldShowExternalImageButton`
    /// can hide the button for documents that have nothing to load.
    private func detectExternalImages() async {
        let targets = markdownURLs
        guard !targets.isEmpty else {
            markdownURLsWithExternalImages = []
            return
        }
        var found: Set<URL> = []
        for url in targets {
            let hasExternalImage = await Task.detached(priority: .utility) { () -> Bool in
                guard let data = try? BoundedFileReader.readRegularFile(url, limit: MarkdownHTMLRenderer.maxDocumentBytes) else { return false }
                let markdown = String(decoding: data, as: UTF8.self)
                return MarkdownInlineHTML.containsExternalImageReference(in: markdown, baseDirectory: url.deletingLastPathComponent())
            }.value
            if Task.isCancelled { return }
            if hasExternalImage {
                found.insert(url.standardizedFileURL)
            }
        }
        if Task.isCancelled { return }
        markdownURLsWithExternalImages = found
    }

    private func resetExternalImageApprovalAfterViewUpdate() {
        Task { @MainActor in
            await Task.yield()
            approvedExternalImageSelection = nil
        }
    }

    @ViewBuilder
    private func preview(for url: URL, isRendered: Binding<Bool>) -> some View {
        let mode = previewMode(for: url)
        let display = Self.previewDisplay(
            mode: mode,
            showsRawSource: showsRawSource,
            supportsRawSourceToggle: Self.supportsRawSourceToggle(url, mode: mode)
        )

        switch display {
        case .noPreview:
            noPreviewView
        case .rawSource:
            RawTextPreview(url: url)
        case .rendered:
            renderedPreview(for: url, isRendered: isRendered)
        }
    }

    @ViewBuilder
    private func renderedPreview(for url: URL, isRendered: Binding<Bool>) -> some View {
        switch PreviewKindCache.shared.kind(for: url) {
        case .pdf:
            PDFPreview(url: url)
        case .video:
            VideoPreview(url: url)
        case .markdown:
            MarkdownPreview(url: url, allowsExternalImages: shouldAllowExternalImages(for: url), isRendered: isRendered)
        case .csv:
            CSVPreview(url: url, isRendered: isRendered)
        case .json:
            JSONPreview(url: url, isRendered: isRendered)
        case .text:
            RawTextPreview(url: url)
        case .quickLook:
            QuickLookPreview(url: url)
        }
    }

    private var noPreviewView: some View {
        VStack(spacing: 8) {
            Image(systemName: "eye.slash")
                .font(design.fonts.swiftUIFont(for: .title))
            Text("No preview")
        }
        .font(design.fonts.swiftUIFont(for: .previewCode))
        .foregroundStyle(theme.secondaryForeground)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var previewControls: some View {
        HStack {
            Spacer()

            if shouldShowExternalImageButton {
                externalImageButton
            }

            if anyURLSupportsRawSourceToggle {
                renderingModeToggle
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(theme.headerBackground.opacity(design.opacity.background))
    }

    private var renderingModeToggle: some View {
        Button {
            showsRawSource.toggle()
        } label: {
            Image(systemName: "eye")
                .font(design.fonts.swiftUIFont(for: .header, weight: .semibold))
                .foregroundStyle(showsRawSource ? Color.secondary : Color.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background {
                    if !showsRawSource {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color.accentColor)
                    }
                }
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcutStore.info(.toggleRendered))
        .quickHelp(
            toggleHelpTextResource,
            shortcut: shortcutStore.info(.toggleRendered),
            text: $hoverHelpText
        )
        .accessibilityLabel(toggleHelpText)
    }

    private var externalImageButton: some View {
        Button {
            approvedExternalImageSelection = urls.map(\.standardizedFileURL)
        } label: {
            Image(systemName: "photo")
                .font(design.fonts.swiftUIFont(for: .header, weight: .semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.accentColor)
                }
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcutStore.info(.loadExternalImages))
        .quickHelp(
            "Load external images",
            shortcut: shortcutStore.info(.loadExternalImages),
            text: $hoverHelpText
        )
        .accessibilityLabel(Text("Load external images"))
        .padding(.trailing, 8)
    }

    private var shouldShowExternalImageButton: Bool {
        guard previewConfigurationStore.configuration.markdownExternalImages != .never else { return false }
        guard !allowsExternalImages else { return false }
        return urls.contains { url in
            !isDirectory(url) &&
                !shouldShowRawSource(for: url) &&
                !isForcedTextOrNoPreview(for: url) &&
                PreviewKindCache.shared.kind(for: url) == .markdown &&
                markdownURLsWithExternalImages.contains(url.standardizedFileURL)
        }
    }

    private var shouldShowPreviewControls: Bool {
        urls.count == 1 && (anyURLSupportsRawSourceToggle || shouldShowExternalImageButton)
    }

    private var toggleHelpText: Text {
        // Describe what clicking the button will do, matching macOS toolbar
        // conventions.
        showsRawSource ? Text("Show rendered preview") : Text("Show source")
    }

    private var toggleHelpTextResource: LocalizedStringResource {
        showsRawSource ? "Show rendered preview" : "Show source"
    }

    private var anyURLSupportsRawSourceToggle: Bool {
        urls.contains { url in
            !isDirectory(url) && Self.supportsRawSourceToggle(url, mode: previewMode(for: url))
        }
    }

    private var previewBackground: Color {
        theme.fileListBackground.opacity(design.opacity.background)
    }

    private func primaryPreviewTaskID(for url: URL) -> String {
        let configuration = previewConfigurationStore.configuration
        return "\(url.standardizedFileURL.path)|\(isDirectory(url))|\(showsRawSource)|\(allowsExternalImages)|\(configuration.mode(for: url).rawValue)|\(configuration.markdownExternalImages.rawValue)"
    }

    private func shouldShowRawSource(for url: URL) -> Bool {
        showsRawSource &&
            Self.supportsRawSourceToggle(url, mode: previewMode(for: url))
    }

    private func previewMode(for url: URL) -> PreviewConfiguration.Mode {
        previewConfigurationStore.configuration.mode(for: url)
    }

    private func isDirectory(_ url: URL) -> Bool {
        directoryURLs.contains(url.standardizedFileURL)
    }

    private func isForcedTextOrNoPreview(for url: URL) -> Bool {
        switch previewMode(for: url) {
        case .text, .none:
            return true
        case .auto, .rendered:
            return false
        }
    }

    private func shouldAllowExternalImages(for url: URL) -> Bool {
        guard PreviewKindCache.shared.kind(for: url) == .markdown else { return false }
        switch previewConfigurationStore.configuration.markdownExternalImages {
        case .always, .button:
            return allowsExternalImages
        case .never:
            return false
        }
    }

    static func previewDisplay(
        mode: PreviewConfiguration.Mode,
        showsRawSource: Bool,
        supportsRawSourceToggle: Bool
    ) -> PreviewDisplay {
        switch mode {
        case .text:
            return .rawSource
        case .auto, .rendered:
            return showsRawSource && supportsRawSourceToggle ? .rawSource : .rendered
        case .none:
            return .noPreview
        }
    }

    /// True when the URL has a rendered form that is meaningfully different
    /// from its raw text. Markdown, HTML, CSV / TSV, and JSON all qualify.
    static func supportsRawSourceToggle(_ url: URL) -> Bool {
        supportsRawSourceToggle(url, mode: .auto)
    }

    static func supportsRawSourceToggle(_ url: URL, mode: PreviewConfiguration.Mode) -> Bool {
        switch mode {
        case .auto, .rendered:
            break
        case .text, .none:
            return false
        }

        switch PreviewKindCache.shared.kind(for: url) {
        case .markdown, .csv, .json:
            return true
        case .pdf, .video, .text, .quickLook:
            break
        }
        let ext = url.pathExtension.lowercased()
        return ext == "html" || ext == "htm"
    }
}

/// The request identity supplied by PreviewPane scopes both the debounce and
/// render completion to the selected file and mode. A previous renderer cannot
/// hide metadata for a new selection or a switch back to source.
private struct SingleItemPreview<Content: View>: View {
    let url: URL
    let isDirectory: Bool
    let infoItems: [PreviewConfiguration.InfoItem]
    let hideMetadataWhenRendered: Bool
    @ViewBuilder let content: (Binding<Bool>) -> Content
    @State private var isReady = false
    @State private var isRendered = false

    var body: some View {
        VStack(spacing: 0) {
            if isDirectory {
                QuickPreviewFolderListing(url: url)
            } else {
                Group {
                    if isReady {
                        content($isRendered)
                    } else {
                        DeferredPreviewPlaceholder(url: url)
                            .task {
                                try? await Task.sleep(nanoseconds: 120_000_000)
                                guard !Task.isCancelled else { return }
                                isReady = true
                            }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if !infoItems.isEmpty && !(hideMetadataWhenRendered && isRendered) {
                PreviewFileInfoView(url: url, isDirectory: isDirectory, items: infoItems)
            }
        }
    }
}

#endif
