#if os(macOS)
import Foundation
import Testing
@testable import tfx

@Suite("PreviewConfiguration", .serialized)
struct PreviewConfigurationTests {
    @Test
    func parsesPreviewDefaultsAndExtensionModes() throws {
        let configuration = try PreviewConfigurationLoader.parse("""
        version = 1

        [preview]
        default = "auto"

        [preview.extensions]
        md = "rendered"
        log = "text"
        zip = "none"
        "tar.gz" = "none"

        [preview.markdown]
        externalImages = "button"
        """)

        #expect(configuration.defaultMode == .auto)
        #expect(configuration.extensionModes["md"] == .rendered)
        #expect(configuration.extensionModes["log"] == .text)
        #expect(configuration.extensionModes["zip"] == PreviewConfiguration.Mode.none)
        #expect(configuration.extensionModes["tar.gz"] == PreviewConfiguration.Mode.none)
        #expect(configuration.markdownExternalImages == .button)
    }

    @Test
    func omittedPreviewSettingsPreserveDefaultScopeAndMetadata() throws {
        let configuration = try PreviewConfigurationLoader.parse("[preview]\ndefault = \"auto\"")

        #expect(configuration.quickPreviewScope == .auto)
        #expect(configuration.quickPreviewScope.coversAllPanes(isEditor: false))
        #expect(!configuration.quickPreviewScope.coversAllPanes(isEditor: true))
        #expect(!configuration.hideMetadataWhenRendered)
    }

    @Test(arguments: ["auto", "active", "all"])
    func parsesQuickPreviewScopeForPreviewAndEditor(scope: String) throws {
        let configuration = try PreviewConfigurationLoader.parse("""
        [preview]
        quickPreviewScope = "\(scope)"
        hideMetadataWhenRendered = true
        """)

        #expect(configuration.quickPreviewScope.rawValue == scope)
        #expect(configuration.quickPreviewScope.coversAllPanes(isEditor: false) == (scope != "active"))
        #expect(configuration.quickPreviewScope.coversAllPanes(isEditor: true) == (scope == "all"))
        #expect(configuration.hideMetadataWhenRendered)
    }

    @Test(arguments: ["quickPreviewScope = \"window\"", "hideMetadataWhenRendered = \"true\"", "hideMetadataWhenRendered = 1"])
    func rejectsInvalidPreviewSettings(assignment: String) {
        #expect(throws: PreviewConfigurationError.self) {
            _ = try PreviewConfigurationLoader.parse("[preview]\n\(assignment)")
        }
    }

    @Test
    func modeForURLUsesExtensionOverrideBeforeDefault() throws {
        let configuration = try PreviewConfigurationLoader.parse("""
        version = 1

        [preview]
        default = "text"

        [preview.extensions]
        md = "rendered"
        """)

        #expect(configuration.mode(for: URL(fileURLWithPath: "/tmp/readme.md")) == .rendered)
        #expect(configuration.mode(for: URL(fileURLWithPath: "/tmp/notes.txt")) == .text)
    }

    @Test
    func modeForURLSupportsCompoundExtensionOverrides() throws {
        let configuration = try PreviewConfigurationLoader.parse("""
        version = 1

        [preview]
        default = "auto"

        [preview.extensions]
        gz = "text"
        "tar.gz" = "none"
        """)

        #expect(configuration.mode(for: URL(fileURLWithPath: "/tmp/archive.tar.gz")) == PreviewConfiguration.Mode.none)
        #expect(configuration.mode(for: URL(fileURLWithPath: "/tmp/log.gz")) == .text)
    }

    @Test
    func modeForURLChoosesLongestCaseInsensitiveExtensionAndSkipsEmptyKey() {
        var configuration = PreviewConfiguration(defaultMode: .auto)
        configuration.extensionModes = [
            "": .none,
            "gz": .text,
            "tar.gz": .rendered,
        ]

        #expect(configuration.mode(for: URL(fileURLWithPath: "/tmp/ARCHIVE.TAR.GZ")) == .rendered)
        #expect(configuration.mode(for: URL(fileURLWithPath: "/tmp/log.gz")) == .text)
        #expect(configuration.mode(for: URL(fileURLWithPath: "/tmp/readme.")) == .none)
        #expect(configuration.mode(for: URL(fileURLWithPath: "/tmp/readme")) == .auto)
    }

    @Test
    func reloadCanApplySharedConfigurationSource() {
        let store = PreviewConfigurationStore()
        store.reload(source: .success("[preview]\ndefault = \"text\""))
        #expect(store.configuration.defaultMode == .text)
        #expect(store.configurationError == nil)

        store.reload(source: .failure(CocoaError(.fileReadUnknown)))
        #expect(store.configuration == .default)
        #expect(store.configurationError != nil)
    }

    @Test
    func previewKindOnlyClassifiesKnownBuiltInExtensions() {
        #expect(PreviewKind(url: URL(fileURLWithPath: "/tmp/readme.md")) == .markdown)
        #expect(PreviewKind(url: URL(fileURLWithPath: "/tmp/table.csv")) == .csv)
        #expect(PreviewKind(url: URL(fileURLWithPath: "/tmp/data.json")) == .json)
        #expect(PreviewKind(url: URL(fileURLWithPath: "/tmp/settings.toml")) == .text)
    }

    @Test
    func renderedModeStillSupportsRawSourceToggle() {
        let markdownURL = URL(fileURLWithPath: "/tmp/readme.md")

        #expect(PreviewPane.supportsRawSourceToggle(markdownURL, mode: .rendered))
        #expect(!PreviewPane.supportsRawSourceToggle(markdownURL, mode: .text))
        #expect(!PreviewPane.supportsRawSourceToggle(markdownURL, mode: PreviewConfiguration.Mode.none))
    }

    @Test
    func autoModeUsesRenderedPreviewUntilSourceToggleIsEnabled() {
        #expect(PreviewPane.previewDisplay(mode: .auto, showsRawSource: false, supportsRawSourceToggle: true) == .rendered)
        #expect(PreviewPane.previewDisplay(mode: .auto, showsRawSource: true, supportsRawSourceToggle: true) == .rawSource)
        #expect(PreviewPane.previewDisplay(mode: .rendered, showsRawSource: false, supportsRawSourceToggle: true) == .rendered)
        #expect(PreviewPane.previewDisplay(mode: .text, showsRawSource: false, supportsRawSourceToggle: false) == .rawSource)
        #expect(PreviewPane.previewDisplay(mode: PreviewConfiguration.Mode.none, showsRawSource: true, supportsRawSourceToggle: true) == .noPreview)
    }

    @Test
    func invalidPreviewModeThrows() {
        #expect(throws: PreviewConfigurationError.self) {
            _ = try PreviewConfigurationLoader.parse("""
            version = 1

            [preview.extensions]
            md = "fancy"
            """)
        }
    }

    @Test
    func invalidExternalImagePolicyThrows() {
        #expect(throws: PreviewConfigurationError.self) {
            _ = try PreviewConfigurationLoader.parse("""
            version = 1

            [preview.markdown]
            externalImages = "remote"
            """)
        }
    }
    @Test
    func informationItemsPreserveConfiguredOrderAndAllowEmpty() throws {
        let configured = try PreviewConfigurationLoader.parse("[preview]\ninfoItems = [\"dimensions\", \"size\"]")
        #expect(configured.infoItems == [.dimensions, .size])
        let empty = try PreviewConfigurationLoader.parse("[preview]\ninfoItems = []")
        #expect(empty.infoItems.isEmpty)
        #expect(PreviewConfiguration.default.infoItems.prefix(3) == [.kind, .size, .dimensions])
    }

    @Test
    func invalidInformationItemIsReported() {
        #expect(throws: PreviewConfigurationError.self) {
            _ = try PreviewConfigurationLoader.parse("[preview]\ninfoItems = [\"unknown\"]")
        }
    }

}
#endif
