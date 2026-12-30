# tfx Configuration

English | [日本語](configuration.ja.md)

tfx stores user-editable configuration in:

```text
~/Library/Application Support/tfx/
├── config.toml
├── scripts/
├── state.plist
├── state.plist.lock
└── .tfx-preview-cache-*/
```

All app copies run by the same user share this directory. Existing destination files take precedence; missing configuration, scripts, and UI state are copied from the former directory beside the app. Source files are retained.

The main configuration file is `config.toml`. It contains design settings,
startup layout settings, shortcut overrides, terminal-app settings,
extension-specific open-with settings, preview behavior, and user-defined
commands. This file is created automatically when tfx starts if it does not
already exist. Existing files are not overwritten. If the file cannot be parsed,
tfx falls back to the built-in defaults and shows a startup configuration alert.
tfx also reloads this file when the app becomes active again, so edits made in
another editor are picked up when returning to tfx.

## Storage and Portability

- `state.plist` contains saved UI state, including pane visibility and widths, window frame, tabs, recent folders, pins, sidebar section state, editor selection, preview mode, and diagnostic settings. When absent, the app imports the supported legacy UI keys from macOS preferences. Existing state takes precedence. The legacy preferences are retained. The lock file coordinates writes by multiple instances. Unsupported keys are ignored and omitted on the next changed write. If persistence fails, the app logs the error and keeps current changes in memory, retrying on subsequent writes. An existing corrupt file is preserved.
- `.tfx-preview-cache-*` directories contain temporary ZIP preview materializations, with a per-process limit of 64 entries and 256 MiB. Each process uses private directories and removes its cache on normal exit. After a crash or forced quit, close all tfx instances before manually removing leftover preview cache directories.
- Git trust and user-command execution approvals stay in the macOS user preferences domain, separate from `Application Support/tfx`. Persistent Git trust is stored under `trustedGitRepositories.v3`; persistent command approvals use `approvedUserCommands.v1`. Earlier Git trust versions are not carried forward. These values are normally in `~/Library/Preferences/org.spumoni.tfx.plist` and are not copied when migrating the former app-adjacent files. Memory-only approvals and caches disappear when the process exits. Memory-only caches and non-persistent WebKit views require no portable files. The local forwarding socket uses `/tmp` because Unix socket paths have a length limit. File-copy and archive-extraction staging stays on the destination filesystem for safe publication. macOS and external processes may also create their own data outside the app folder.
- Keep the Application Support directory writable and controlled by your user account. A read-only location prevents saving UI state or creating ZIP preview files. State can contain sensitive paths, so consider where you copy or sync the folder. Absolute paths may refer to missing files on another machine. Concurrent instances run by the same user also share its saved state, with the last save of a given key taking precedence.

Quit tfx before transferring the folder or changing `state.plist` manually. Copy `config.toml`, scripts, and `state.plist` to transfer your settings. Temporary preview directories and the coordination lock file can be omitted from a backup made while all instances are stopped.

## Current Scope

`config.toml` supports `[font]`, `[colors]`, `[opacity]`, `[startup]`,
`[shortcuts]`, `[terminal]`, `[openWith]`, `[preview]`,
`[preview.extensions]`, `[preview.markdown]`, `[vim]`, `[fileOperations.history]`, and `[[commands]]`. The
configuration loaders intentionally accept a small TOML subset for these first
slices:

- Top-level `version = 1`
- `[font]`, `[colors]`, `[opacity]`, `[startup]`, `[shortcuts]`, `[terminal]`, `[openWith]`, `[preview]`, `[preview.extensions]`, `[preview.markdown]`, `[vim]`, `[fileOperations.history]`, and `[[commands]]` tables
- String values in double quotes
- Numeric font size values
- Color values as `"#RRGGBB"`
- Opacity values from `0` through `1`
- Shortcut values such as `"cmd+r"`, `"cmd+shift+x"`, and `"cmd+up"`
- Application references as absolute app paths or bundle identifiers
- `#` comments outside quoted strings

Other sections are ignored for now. Lua scripting is planned but not
implemented in the current configuration loaders.

## Default File

New installations create this file:

```toml
version = 1

[font]
ui = "system"
mono = "monospace"
size = 13

# Optional color overrides. Unspecified colors use the built-in tfx base.
#
# [colors]
# fileListBackground = "#000301"
# fileForeground = "#CFFFCF"
# directoryForeground = "#6FFF80"

# Optional opacity overrides. Values must be between 0 and 1.
#
# [opacity]
# inactivePane = 0.5
# disabledItem = 0.45

[startup]
# "single" starts with one pane and restores its tabs.
# "split" starts with two panes and restores their tabs, unless
# rightFolder / rightFolders overrides the right pane.
# "restore" reuses the previous single-, two-, or four-pane layout and pane tabs.
layout = "single"
# rightFolder = "~/Downloads"
# rightFolders = ["~/Downloads", "~/Documents"]

[shortcuts]
reload = "cmd+r"
openTerminal = "cmd+shift+t"
togglePreview = "cmd+p"
toggleSplit = "cmd+backslash"
toggleHorizontalSplit = "cmd+shift+backslash"
swapPanes = "cmd+shift+x"
focusSearch = "cmd+f"
toggleHidden = "cmd+shift+."
goBack = "cmd+["
goForward = "cmd+]"
goUp = "cmd+up"
newTab = "cmd+t"
closeTab = "cmd+w"
previousTab = "cmd+shift+["
nextTab = "cmd+shift+]"
toggleTerminalPane = "cmd+option+t"
focusTerminalPane = "cmd+option+shift+t"

# Optional application launch overrides.
#
# [terminal]
# app = "/System/Applications/Utilities/Terminal.app"
# bundleIdentifier = "com.apple.Terminal"
#
# [openWith]
# md = "com.microsoft.VSCode"
# pdf = "/Applications/Preview.app"
#
# [preview]
# default = "auto"
#
# [preview.extensions]
# md = "rendered"
# log = "text"
# zip = "none"
#
# [preview.markdown]
# externalImages = "button"
```

## Keys

### `version`

Required top-level integer.

```toml
version = 1
```

Only `1` is supported. Any other value is treated as a configuration error.

### `[font]`

Controls the app-wide font families and base size.

```toml
[font]
ui = "system"
mono = "monospace"
size = 13
```

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `ui` | string | `"system"` | Font family for UI-oriented roles such as folder tree, headers, pane title, preview text, and dialog-like surfaces. |
| `mono` | string | `"monospace"` | Font family for file-list rows, status line, raw text, JSON, CSV previews, and the built-in terminal pane. |
| `size` | number | `13` | Base font size in points. Valid range: `8` through `40`. |

`"system"` means the platform system UI font. `"monospace"` means the
platform monospaced system font. Any other string is treated as a font family
name and passed to SwiftUI / AppKit. If a named font is unavailable, rendering
falls back through the platform font APIs.

When a configured font is not already visible to AppKit, tfx scans
`~/Library/Fonts` and `/Library/Fonts` for `.ttf`, `.otf`, and `.ttc` files and
registers them for the current app process. This allows user-installed fonts
such as `CaskaydiaCove NF` to be used without restarting macOS font services.

The built-in terminal is rendered by xterm.js inside a WebView. It uses the
same `mono` and `size` settings, but the font is resolved as a CSS font-family
stack. When `mono = "monospace"` is used, the terminal falls back through:

```text
"SF Mono", Menlo, Monaco, "Courier New", monospace
```

When `mono` names a custom font, that name is placed before the fallback stack.
tfx also adds the resolved family name and PostScript font name when available.
For terminal output, prefer a true monospaced font such as `SF Mono`, `Menlo`,
`Monaco`, `JetBrains Mono`, `Cascadia Mono`, or `CaskaydiaCove NF`.

### `[colors]`

Overrides individual semantic color tokens from the built-in black-and-green
base design.

```toml
[colors]
fileListBackground = "#000301"
fileForeground = "#CFFFCF"
directoryForeground = "#6FFF80"
```

Every value must be a quoted `#RRGGBB` hex color. Tokens are optional. Missing
tokens keep the built-in tfx base color.

#### File Pane / List Rows

| Key | Description |
| --- | --- |
| `fileListBackground` | Base background for file rows and the file pane. |
| `fileListRowSelected` | Background for selected file rows. |
| `fileListRowDropTarget` | Background for in-progress drop targets. |
| `directoryForeground` | Directory names and directory mode glyphs. |
| `fileForeground` | Regular file names. |
| `secondaryForeground` | Size, kind, date, permission, and other secondary columns. |

#### File Pane Chrome

| Key | Description |
| --- | --- |
| `headerForeground` | File-pane column header text and header accents. |
| `headerBackground` | File-pane column header background. |
| `titleBarBackgroundActive` | File-pane title bar when active. |
| `titleBarBackgroundInactive` | File-pane title bar when inactive. |
| `statusLineForegroundActive` | Status-line text for the keyboard target. |
| `statusLineForegroundInactive` | Status-line text when inactive. |
| `statusLineBackground` | Status-line background. |

#### Pane Borders

| Key | Description |
| --- | --- |
| `paneBorderKeyboardTarget` | Border for the current keyboard target. |
| `paneBorderActive` | Border for an active pane that is not the keyboard target. |
| `paneBorderInactive` | Border for inactive panes. |

#### Folder Tree

| Key | Description |
| --- | --- |
| `folderTreeBackground` | Folder-tree background. |
| `folderTreeForeground` | Folder-tree row text. |
| `folderTreeSelectedForeground` | Selected/current folder-tree row text. |
| `folderTreeFolderIcon` | Folder-tree folder icon tint. |
| `folderTreeSelectedActive` | Selected folder-tree row when the tree is the keyboard target. |
| `folderTreeSelectedInactive` | Selected folder-tree row when the tree is inactive. |
| `folderTreeSectionHeader` | Folder-tree section headers such as `PINNED` and `FOLDERS`. |

#### Split Handle

| Key | Description |
| --- | --- |
| `splitHandleIdle` | Split-pane resize handle when idle. |
| `splitHandleActive` | Split-pane resize handle during drag. |

#### Git Status

Automatic Git status is disabled until you approve the repository from the
file-pane status line or context menu. It supports only an ordinary repository
owned by the current user on fixed internal storage, with a real `.git`
directory. Linked worktrees, external Git metadata paths, nested repositories,
and nested mounts are rejected.
Only approve a repository you created or whose contents and local metadata
you genuinely trust. The repository and its ancestor directories must pass
ownership, mode, ACL, and mount checks. Hard-linked Git metadata or objects are unsupported,
so repositories made with `git clone --local` may be rejected. Metadata
discovery shares one budget across the `.git` directory and worktree scan:
100,000 entries, 64 directory levels, or two seconds. Files are not opened by
the worktree scan, and symlinks are skipped. External references, including
`ext::` URLs, are rejected.

Before every status run, tfx verifies the code signature and SHA-256 of its
Apple Git executable. The only candidates are
`/Library/Developer/CommandLineTools/usr/bin/git` and
`/Applications/Xcode.app/Contents/Developer/usr/bin/git`. All path components
must be root-owned and protected from non-root writes. tfx checks the hash
before and after signature
verification and again immediately before launch. A valid Apple-signed update
can be accepted with its new digest. The `/usr/bin/git` shim and any unverified
executable are never run; the fixed Xcode candidate is considered only when it
passes the same checks. Status accepts only an explicit allowlist of repository
configuration. Includes, filters, and helpers are rejected; Git protocols and
lazy fetching are disabled. A fixed environment is used, and global and
system Git configuration are not loaded.

The local `.git/config` parser accepts only `core.repositoryformatversion = 0`,
`core.bare = false`, the boolean keys `core.filemode`, `core.logallrefupdates`,
`core.ignorecase`, `core.precomposeunicode`, and `core.symlinks`; `remote.<name>.url`
and a valid `remote.<name>.fetch` refspec; and `branch.<name>.remote` / `branch.<name>.merge`
with valid local ref names. Remote URLs are metadata only: status never contacts
a remote. Every other key or section, duplicate key, include, continuation,
escape, or control character makes the repository ineligible.

Choose **Trust for This Launch** to approve in the current tfx process, or
**Trust Across Launches** to store approval in macOS user preferences,
independently of the repository and `config.toml`. Persistent approvals use
the `trustedGitRepositories.v3` key in the app's standard preferences domain
(`org.spumoni.tfx`), normally at
`~/Library/Preferences/org.spumoni.tfx.plist`. Either approval is bound to the
canonical work tree and its Git metadata fingerprint. A fingerprint change
clears approval and requires a new review. Earlier approval versions are not
carried forward. Revoke trust from the status line or context menu, or revoke
all repositories from the app menu.

Git runs with the user's normal macOS permissions and no OS isolation.
Cancellation targets the process group, but a process can race with
cancellation or a descendant can escape the group. This approval controls
automatic file-list status only; terminal use and user-run Git commands are
unchanged. If neither fixed candidate passes verification, automatic status
is skipped. A binary whose snapshot changes before launch is rejected.

Unsupported repositories show a localized error when approval is requested.
This includes linked worktrees, external Git metadata, unreadable metadata,
and configuration outside the allowlist. If the metadata changes while the
approval dialog is open, approval is not saved and tfx asks you to review it
again.

| Key | Description |
| --- | --- |
| `gitModified` | Modified file badge. |
| `gitAdded` | Added file badge. |
| `gitDeleted` | Deleted file badge. |
| `gitRenamed` | Renamed file badge. |
| `gitUntracked` | Untracked file badge. |
| `gitIgnored` | Ignored file badge. |
| `gitConflicted` | Conflicted file badge. |

### `[opacity]`

Overrides semantic opacity tokens used by the built-in design.

```toml
[opacity]
background = 1
inactivePane = 0.5
disabledItem = 0.45
headerSecondary = 0.75
```

Every value must be a number from `0` through `1`. Tokens are optional.
Missing tokens keep the built-in tfx base value.
When `background` is less than `1`, tfx makes the window background transparent
so the configured background opacity is visible.

| Key | Default | Description |
| --- | --- | --- |
| `background` | `1` | Global opacity for theme background surfaces: file list, folder tree, headers, title bars, status lines, selected rows, and drop-target rows. |
| `inactivePane` | `0.5` | Active-but-not-keyboard-target pane title background strength. |
| `disabledItem` | `0.45` | Disabled row opacity, currently used by the unavailable parent-directory row. |
| `headerSecondary` | `0.75` | Secondary header affordances such as the resize indicator. |
| `selectedParentRow` | `0.8` | Selected parent-directory row background strength. |
| `dropIndicator` | `0.85` | Folder-tree insertion indicator strength. |
| `dragPreview` | `0.96` | Floating pinned-folder drag preview opacity. |
| `dragPreviewShadow` | `0.18` | Floating pinned-folder drag preview shadow opacity. |
| `subtleBackground` | `0.07` | Very subtle backgrounds, currently used by the path breadcrumb control. |

### `[startup]`

Controls the file-pane layout used when tfx starts.

```toml
[startup]
layout = "single"
# rightFolder = "~/Downloads"
# rightFolders = ["~/Downloads", "~/Documents", "~/Desktop"]
```

| Value | Behavior |
| --- | --- |
| `"single"` | Always starts with one file pane and its saved tabs. This is the default. |
| `"split"` | Always starts in split view and restores both panes' tabs. `rightFolders` / `rightFolder` overrides the right pane when set. |
| `"restore"` | Restores the previous single-, side-by-side, stacked, or four-pane layout and saved pane tabs. |

Each visible pane restores its tab order and selected tab. Unavailable folders are skipped. If the selected tab is unavailable, the closest remaining tab is selected, preferring the earlier tab when distances match. If no tab survives, the pane opens its fallback directory. A folder specified on the command line opens as the only tab of the left pane in every startup layout.

`rightFolders` is optional and only affects `layout = "split"`. It opens each
valid folder as a right-pane tab, with the first item active:

```toml
[startup]
layout = "split"
rightFolders = ["~/Downloads", "~/Documents", "~/Desktop"]
```

`rightFolder` remains supported for a single right-pane startup tab:

```toml
[startup]
layout = "split"
rightFolder = "~/Downloads"
```

Both settings accept absolute paths or `~`-expanded user paths. If
`rightFolders` is set, it takes precedence over `rightFolder`. If no valid
right-side startup folder is available, tfx keeps the previous right-pane
display.

### `[shortcuts]`

Defined in `config.toml`.

```toml
[shortcuts]
reload = "cmd+shift+r"
togglePreview = "cmd+option+p"
goUp = "cmd+up"
rename = "ctrl+r"
copyPath = "cmd+option+c"
```

Supported modifier tokens:

| Token | Meaning |
| --- | --- |
| `cmd`, `command` | Command |
| `shift` | Shift |
| `opt`, `option`, `alt` | Option |
| `ctrl`, `control` | Control |

Supported key tokens:

| Token | Meaning |
| --- | --- |
| Single character, such as `r`, `.`, `[`, `]` | That key |
| `up`, `down`, `left`, `right` | Arrow keys |
| `escape`, `esc` | Escape |
| `delete`, `backspace` | Delete / Backspace. Also matches Forward Delete. |
| `return`, `enter` | Return |
| `tab` | Tab |
| `space` | Space |
| `backslash` | `\` |
| `f1` through `f20` | Function keys |

Supported action keys:

`toggleSplit` controls the left/right split, and `toggleHorizontalSplit` controls the top/bottom split. The two settings are independent, so enabling both displays four panes. When one split is disabled while four panes are visible, the tabs in the two panes that become hidden are discarded; enabling that split again creates those panes from the folder in a visible pane. The final tab in a pane stays open while all four panes are visible.

| Key | Default | Action |
| --- | --- | --- |
| `reload` | `cmd+r` | Reload the active file pane. |
| `openTerminal` | `cmd+shift+t` | Open the configured terminal app at the active folder. |
| `togglePreview` | `cmd+p` | Show or hide the preview pane. |
| `toggleSplit` | `cmd+backslash` | Toggle the side-by-side (left/right) split. |
| `toggleHorizontalSplit` | `cmd+shift+backslash` | Toggle the stacked (top/bottom) split. |
| `swapPanes` | `cmd+shift+x` | Swap the left and right panes. |
| `focusSearch` | `cmd+f` | Focus the search field. |
| `toggleHidden` | `cmd+shift+.` | Show or hide hidden files. |
| `goBack` | `cmd+[` | Navigate back. |
| `goForward` | `cmd+]` | Navigate forward. |
| `goUp` | `cmd+up` | Navigate to the parent folder. |
| `openItem` | `cmd+o` | Open the selected item. |
| `newFolder` | `cmd+n` | Create a folder and start inline name editing. |
| `newFile` | `cmd+shift+n` | Create a file and start inline name editing. |
| `rename` | `cmd+return` | Rename the selected item inline. |
| `moveToTrash` | `cmd+backspace` | Move the selected items to Trash. |
| `compressToZip` | `cmd+option+z` | Compress the selected items to a zip archive. |
| `extractZip` | `cmd+option+e` | Extract the selected zip archive. |
| `copyItems` | `cmd+c` | Copy the selected items. |
| `cutItems` | `cmd+x` | Cut the selected items. |
| `pasteItems` | `cmd+v` | Paste into the active folder. |
| `movePasteItems` | `cmd+option+v` | Paste by moving into the active folder. |
| `selectAll` | `cmd+a` | Select all visible items. |
| `revealInFinder` | `cmd+option+r` | Reveal the selected items in Finder. |
| `copyPath` | `cmd+option+c` | Copy the selected item path, or the current folder path when no item is selected. |
| `newTab` | `cmd+t` | Open a new tab in the active pane at the current folder. |
| `closeTab` | `cmd+w` | Close the active tab. The last tab in a pane stays open. |
| `previousTab` | `cmd+shift+[` | Select the previous tab in the active pane. |
| `nextTab` | `cmd+shift+]` | Select the next tab in the active pane. |
| `toggleTerminalPane` | `cmd+option+t` | Show or hide the built-in terminal pane. |
| `focusTerminalPane` | `cmd+option+shift+t` | Show and focus the built-in terminal pane. |

If two actions resolve to the same shortcut, tfx reports a configuration error
and uses the built-in shortcut defaults.

The same action keys are used by toolbar buttons, the View menu, keyboard
handling, and file-list context menu items. For example, changing `rename`
updates both the row context menu display and the shortcut that starts inline
renaming.

### `[terminal]`

Overrides the app used by the terminal button and `openTerminal` shortcut.

```toml
[terminal]
app = "/Applications/Ghostty.app"
```

You can also use a bundle identifier:

```toml
[terminal]
bundleIdentifier = "com.googlecode.iterm2"
```

If both `app` and `bundleIdentifier` are present, `app` is used. If this table
is omitted, tfx uses `/System/Applications/Utilities/Terminal.app`.

### `[openWith]`

Overrides the app used when opening files by extension. Keys are extensions
without the leading dot. Values can be absolute app paths or bundle
identifiers.

```toml
[openWith]
md = "com.microsoft.VSCode"
txt = "/System/Applications/TextEdit.app"
pdf = "/Applications/Preview.app"
```

Compound extension keys can be quoted:

```toml
[openWith]
"tar.gz" = "com.example.ArchiveApp"
```

Unknown extensions keep the normal macOS default-app behavior. Directories,
zip navigation, and archive-internal files keep their existing tfx behavior.

### `[fileOperations.history]`

```toml
[fileOperations.history]
enabled = true
limit = 100
```

Controls the persistent move and rename log. `limit` is the number of retained operations, counting a batch as one operation. Disabling recording preserves the existing log.

### `[vim]`

```toml
[vim]
enabled = true
```

Controls Vim bindings in the file list. With `enabled = false`, Space still opens the built-in editor and its Vim controls remain available.

### `[preview]`

Controls preview behavior. `default` applies when an extension is not listed in
`[preview.extensions]`.

```toml
[preview]
default = "auto"
infoItems = ["kind", "size", "dimensions", "location", "created", "modified", "accessed", "permissions", "signature"]
quickPreviewScope = "auto"
hideMetadataWhenRendered = false
```

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `default` | string | `"auto"` | Preview mode for extensions without an override. |
| `quickPreviewScope` | string | `"auto"` | Space preview and editor area: `active` for the active file pane, `all` for all file panes, or `auto` for an active-pane editor and all-pane preview. |
| `hideMetadataWhenRendered` | boolean | `false` | Hide file information while Markdown, CSV, TSV or JSON renders successfully. Source views and errors retain it. |

`infoItems` controls the metadata fields and their order. Omitting the key uses the order above. An empty array (`[]`) hides the information area. `dimensions` displays the original pixel dimensions of an image. Multiple selections display their count and total file size.

Preview modes:

| Mode | Behavior |
| --- | --- |
| `auto` | Use tfx's built-in preview selection. The rendered/source toggle is available for supported files. |
| `rendered` | Start in the rendered preview path for that extension. The rendered/source toggle remains available for supported text-based formats. |
| `text` | Force raw text preview for that extension. |
| `none` | Disable content preview for that extension. File metadata still appears. |

### `[preview.extensions]`

Overrides preview behavior by extension. Keys are extensions without the
leading dot. Compound extension keys can be quoted.

Use this table mainly for text-based formats whose preview mode is ambiguous or
user-dependent, such as Markdown, HTML, CSV, JSON, plain text, and logs. Image,
PDF, video, and other QuickLook-style formats normally do not need entries here:
they do not have a meaningful raw text view, so `rendered` is effectively the
normal preview behavior and `text` cannot make them readable as text.

By default, tfx sends these extensions directly to the raw text preview:
`toml`, `yaml`, `yml`, `ini`, `cfg`, `conf`, `log`, `txt`, and `env`.
Markdown (`md`, `markdown`, `mdown`, `mkd`), CSV / TSV, JSON, and HTML are also
text-based, but they have dedicated rendered previews or rendered/source
switching behavior.

```toml
[preview.extensions]
md = "rendered"
markdown = "rendered"
txt = "text"
log = "text"
json = "text"
zip = "none"
"tar.gz" = "none"
```

### `[preview.markdown]`

Controls Markdown-specific preview behavior.

```toml
[preview.markdown]
externalImages = "button"
```

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `externalImages` | string | `"button"` | `button`, `always`, or `never`. |

External Markdown image modes:

| Mode | Behavior |
| --- | --- |
| `button` | Load local raster images inside the document directory within a size budget. Require the load-images button for remote images and local images outside the document directory. |
| `always` | Legacy value, now treated as `button`. |
| `never` | Always block external images. |

### `[[commands]]`

Adds user-defined commands to the file-list context menus. Commands are shown
only when the current selection matches their filters. A command shortcut, when
set, is checked before built-in shortcuts.

```toml
[[commands]]
name = "Open in VS Code"
run = "code {path}"
target = "any"
selection = "single"

[[commands]]
name = "Optimize PNG"
run = "pngquant --force --ext .png {paths}"
extensions = ["png"]
target = "file"
terminal = true

[[commands]]
name = "Git Pull"
run = "git -C {cwd} pull --ff-only"
target = "current"
requireGit = true
terminal = true
shortcut = "cmd+shift+g"
```

Supported keys:

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `name` | string | required | Menu label. |
| `run` | string | required | Command line or multi-line script body. |
| `extensions` | string array | all | Matching file extensions without dots. Use `["*"]` for all. |
| `target` | string | `"any"` | `file`, `folder`, `current`, or `any`. `current` acts on the current folder and appears in the empty-area context menu. |
| `selection` | string | `"any"` | `single`, `multiple`, or `any`. Ignored for `target = "current"`. |
| `requireGit` | boolean | `false` | Show only inside a Git work tree. |
| `terminal` | boolean | `false` | Stream stdout/stderr to the built-in terminal pane's Output tab. |
| `shortcut` | string | none | Shortcut using the same grammar as `[shortcuts]`. |
| `shell` | string | `$SHELL` or `/bin/zsh` | Supported shells are `/bin/sh`, `/bin/bash`, and `/bin/zsh`. |

Tokens in `run`:

| Token | Value |
| --- | --- |
| `{path}` | First selected item path, or the current folder when nothing is selected. |
| `{paths}` | All selected item paths separated by spaces, or the current folder when nothing is selected. |
| `{dir}` | Parent folder of the first selected item, or the current folder. |
| `{name}` | First selected item filename with extension. For a selected folder, this is the folder name. |
| `{stem}` | First selected item filename without extension. |
| `{ext}` | First selected item extension without the dot. Empty for folders. |
| `{cwd}` | Current folder regardless of selection. |
| `{scripts}` | `scripts` folder next to `config.toml`, created on demand. |

Use template tokens as bare shell arguments, such as `file {path}`, or assign a
single-value token to a variable, such as `project={name}`. tfx passes each value
as a separate positional argument to the shell, including each item of `{paths}`.
To combine a token with other text, assign it first and quote the shell variable,
for example `scripts={scripts}; "$scripts/tool.sh"`. Quoted, escaped, embedded,
and nested token forms are rejected. Place token assignments before command
substitutions and other complex shell constructs. Commands using tokens cannot
contain here-documents, backticks, shell arithmetic expressions, or backslash line
continuations. Treat path-derived values as data throughout the approved script,
including when passing them to builtins or other programs. Environment references such as `"$NAME"` or
`"${NAME}"` are expanded by the shell at runtime.

Every new or changed command requires approval when first invoked from a menu or
shortcut. Choose **Approve for This Launch** or **Approve Across Launches**.
Persistent approvals are stored in macOS app preferences (`approvedUserCommands.v1`
in the `org.spumoni.tfx` domain). Both durations expire when the fingerprint of
the effective shell or command settings changes, or when you revoke approvals
from the app menu. Approved scripts run with your account's
permissions. Use `--` where the command supports it to terminate option parsing,
and handle filenames as data in your script.

User-defined commands run in their own process. The process working directory
is the parent folder of the first selected item, or the current folder when
nothing is selected. `cd {dir}` affects that command process only; it does not
change the current directory of an already open interactive built-in terminal
session. When `terminal = true`, stdout/stderr is shown in the built-in terminal
pane's Output tab. When `terminal = false`, stdout/stderr is discarded.

When a user-defined command contains an invalid value, the configuration alert
includes the command number and, if already parsed, the command name. This makes
errors such as an invalid `target` easier to locate in a long `config.toml`.

Multi-line scripts can be written with TOML literal strings. The shell executes
the script body directly without creating a temporary file or loading login profiles.

```toml
[[commands]]
name = "File Info"
target = "file"
terminal = true
run = '''
file {path}
stat -f "size=%z modified=%Sm" {path}
'''
```

Xcode project folders can be built and opened without hard-coding the scheme
or app name by reading the first scheme and wrapper name from `xcodebuild`:

```toml
[[commands]]
name = "Build and Run Xcode Project"
extensions = ["xcodeproj"]
target = "folder"
terminal = true
run = '''
cd {dir}

project={name}
derived=".build/xcode"

scheme=$(
  xcodebuild -list -json -project "$project" |
  /usr/bin/python3 -c 'import json,sys; p=json.load(sys.stdin).get("project",{}); s=p.get("schemes",[]); print(s[0] if s else "")'
)

if [ -z "$scheme" ]; then
  echo "No scheme found in $project"
  exit 1
fi

xcodebuild -project "$project" -scheme "$scheme" -configuration Debug -derivedDataPath "$derived" build

app=$(
  xcodebuild -project "$project" -scheme "$scheme" -configuration Debug -showBuildSettings 2>/dev/null |
  awk -F" = " '/ WRAPPER_NAME = / { print $2; exit }'
)

if [ -z "$app" ]; then
  echo "No app product found for scheme: $scheme"
  exit 1
fi

open "$derived/Build/Products/Debug/$app"
'''
```

If the project has multiple schemes, this sample uses the first scheme reported
by `xcodebuild -list -json`.

## Font Role Mapping

The user-facing configuration stays small, while the app maps roles internally:

| UI role | Family source | Size |
| --- | --- | --- |
| File list rows | `mono` | `size` |
| Parent directory row | `mono` | `size` |
| Folder tree rows | `ui` | `size` |
| Path/search controls | `mono` | `size` |
| Raw text preview | `mono` | `size` |
| JSON preview | `mono` | `size` |
| CSV preview | `mono` | `size` |
| Built-in terminal pane | `mono` | `size` |
| Headers | `ui` | `size - 1`, minimum `8` |
| Pane title path field | `ui` | `size - 1`, minimum `8` |
| Status line | `mono` | `size - 2`, minimum `8` |
| Captions/help text | `ui` | `size - 2`, minimum `8` |
| Settings title / empty preview icon scale | `ui` | `size + 2` |

## Examples

Use the system UI font and a larger monospaced file list:

```toml
version = 1

[font]
ui = "system"
mono = "SF Mono"
size = 14
```

Use custom Japanese-friendly UI text with a separate monospaced font:

```toml
version = 1

[font]
ui = "Hiragino Sans"
mono = "Menlo"
size = 13
```

Use JetBrains Mono throughout the file-oriented parts:

```toml
version = 1

[font]
ui = "system"
mono = "JetBrains Mono"
size = 13
```

Use Menlo for the built-in terminal and other monospaced surfaces:

```toml
version = 1

[font]
ui = "system"
mono = "Menlo"
size = 13
```

The built-in terminal also uses these color tokens:

| Terminal area | Color token |
| --- | --- |
| Terminal background | `fileListBackground` |
| Terminal text | `fileForeground` |
| Terminal cursor | `directoryForeground` |
| Terminal selection | `fileListRowSelected` |

Change only the primary file and folder colors:

```toml
version = 1

[colors]
fileForeground = "#E6FFE6"
directoryForeground = "#80FF9A"
fileListRowSelected = "#12351E"
```

Use a dimmer pane chrome while keeping the file list readable:

```toml
version = 1

[colors]
headerForeground = "#58D66E"
statusLineForegroundInactive = "#2B7A3A"
paneBorderInactive = "#174021"
```

### Color Samples

These samples can be copied into `config.toml` and adjusted token by token.
Each sample defines only colors; font settings can be added in the same file
under `[font]`.

Amber console:

```toml
version = 1

[colors]
fileListBackground = "#120800"
fileListRowSelected = "#3A2406"
fileListRowDropTarget = "#6B3A08"
fileForeground = "#FFE7B0"
directoryForeground = "#FFB84D"
secondaryForeground = "#B87928"
headerForeground = "#FFD36A"
headerBackground = "#1C0D00"
titleBarBackgroundActive = "#4A2A08"
titleBarBackgroundInactive = "#1C0D00"
statusLineForegroundActive = "#FFD36A"
statusLineForegroundInactive = "#B87928"
statusLineBackground = "#1C0D00"
paneBorderKeyboardTarget = "#FFD36A"
paneBorderActive = "#B87928"
paneBorderInactive = "#5A3510"
folderTreeBackground = "#120800"
folderTreeForeground = "#FFE7B0"
folderTreeSelectedForeground = "#FFF0C8"
folderTreeFolderIcon = "#FFB84D"
folderTreeSelectedActive = "#4A2A08"
folderTreeSelectedInactive = "#2A1805"
folderTreeSectionHeader = "#FFD36A"
splitHandleIdle = "#5A3510"
splitHandleActive = "#FFD36A"
gitModified = "#FFD36A"
gitAdded = "#A6E36A"
gitDeleted = "#FF6B5F"
gitRenamed = "#D8A6FF"
gitUntracked = "#B87928"
gitIgnored = "#5A3510"
gitConflicted = "#6FE7D6"
```

Cyan deep sea:

```toml
version = 1

[colors]
fileListBackground = "#020A12"
fileListRowSelected = "#07314A"
fileListRowDropTarget = "#0A5C78"
fileForeground = "#D6F7FF"
directoryForeground = "#66D9FF"
secondaryForeground = "#4A91A8"
headerForeground = "#8AEFFF"
headerBackground = "#03131D"
titleBarBackgroundActive = "#06354A"
titleBarBackgroundInactive = "#03131D"
statusLineForegroundActive = "#8AEFFF"
statusLineForegroundInactive = "#4A91A8"
statusLineBackground = "#03131D"
paneBorderKeyboardTarget = "#8AEFFF"
paneBorderActive = "#4A91A8"
paneBorderInactive = "#1D5265"
folderTreeBackground = "#020A12"
folderTreeForeground = "#D6F7FF"
folderTreeSelectedForeground = "#FFFFFF"
folderTreeFolderIcon = "#66D9FF"
folderTreeSelectedActive = "#06354A"
folderTreeSelectedInactive = "#062235"
folderTreeSectionHeader = "#8AEFFF"
splitHandleIdle = "#1D5265"
splitHandleActive = "#8AEFFF"
gitModified = "#FFD166"
gitAdded = "#7CFFB2"
gitDeleted = "#FF6B7A"
gitRenamed = "#BDA7FF"
gitUntracked = "#4A91A8"
gitIgnored = "#1D5265"
gitConflicted = "#8AEFFF"
```

Magenta slate:

```toml
version = 1

[colors]
fileListBackground = "#0B0A10"
fileListRowSelected = "#2A2038"
fileListRowDropTarget = "#583066"
fileForeground = "#ECE7F2"
directoryForeground = "#FF8BD1"
secondaryForeground = "#9A8BA8"
headerForeground = "#FFB3E1"
headerBackground = "#14111C"
titleBarBackgroundActive = "#322440"
titleBarBackgroundInactive = "#14111C"
statusLineForegroundActive = "#FFB3E1"
statusLineForegroundInactive = "#9A8BA8"
statusLineBackground = "#14111C"
paneBorderKeyboardTarget = "#FFB3E1"
paneBorderActive = "#9A6BB8"
paneBorderInactive = "#493858"
folderTreeBackground = "#0B0A10"
folderTreeForeground = "#ECE7F2"
folderTreeSelectedForeground = "#FFFFFF"
folderTreeFolderIcon = "#FF8BD1"
folderTreeSelectedActive = "#322440"
folderTreeSelectedInactive = "#211A2A"
folderTreeSectionHeader = "#FFB3E1"
splitHandleIdle = "#493858"
splitHandleActive = "#FFB3E1"
gitModified = "#FFD166"
gitAdded = "#7DDE92"
gitDeleted = "#FF6B8A"
gitRenamed = "#C9A7FF"
gitUntracked = "#9A8BA8"
gitIgnored = "#493858"
gitConflicted = "#7BE7FF"
```

Light graphite:

```toml
version = 1

[colors]
fileListBackground = "#F7FAF5"
fileListRowSelected = "#DDEFD8"
fileListRowDropTarget = "#BEE5B7"
fileForeground = "#18221A"
directoryForeground = "#167A3A"
secondaryForeground = "#5D6B60"
headerForeground = "#1C6B37"
headerBackground = "#EAF3E7"
titleBarBackgroundActive = "#D5EBD0"
titleBarBackgroundInactive = "#EAF3E7"
statusLineForegroundActive = "#176B34"
statusLineForegroundInactive = "#5D6B60"
statusLineBackground = "#EAF3E7"
paneBorderKeyboardTarget = "#17813A"
paneBorderActive = "#6AA66F"
paneBorderInactive = "#C5D5C2"
folderTreeBackground = "#F2F7EF"
folderTreeForeground = "#18221A"
folderTreeSelectedForeground = "#0E2614"
folderTreeFolderIcon = "#167A3A"
folderTreeSelectedActive = "#D5EBD0"
folderTreeSelectedInactive = "#E3EFE0"
folderTreeSectionHeader = "#1C6B37"
splitHandleIdle = "#C5D5C2"
splitHandleActive = "#17813A"
gitModified = "#9A6A00"
gitAdded = "#16813D"
gitDeleted = "#B23B3B"
gitRenamed = "#7653B5"
gitUntracked = "#4F8053"
gitIgnored = "#9AA89A"
gitConflicted = "#007C73"
```

Use stronger active/inactive separation:

```toml
version = 1

[opacity]
background = 0.88
inactivePane = 0.35
disabledItem = 0.35
headerSecondary = 0.55
selectedParentRow = 0.9
dropIndicator = 1
dragPreview = 0.98
dragPreviewShadow = 0.26
subtleBackground = 0.12
```

## Error Handling

tfx treats these as configuration errors:

- Missing or invalid assignment syntax, such as `size: 13`
- Non-string `ui` or `mono` values
- Non-numeric `size`
- `size` outside `8...40`
- Color values that are not quoted `#RRGGBB` strings
- Opacity values outside `0...1`
- Invalid application launch assignment or string syntax
- Invalid preview mode, Markdown external-image mode, extension key, or assignment syntax
- Invalid user-defined command assignment, boolean, target, selection, shortcut, or unterminated multi-line script
- Unavailable configured terminal / open-with application when used
- Unsupported `version`

When an error is found, tfx does not crash. Design and shortcut parse errors
fall back to their built-in defaults and show an alert with the parse error.
Application launch errors are shown when the configured action is used.

## Planned Sections

Lua scripting is still planned for future customization beyond the built-in
configuration tables.
