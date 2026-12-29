# File operation history

Move and rename requests are recorded in `~/Library/Application Support/tfx/file-operations.json`. Each user action occupies one record, including batch actions and Undo / Redo. Records contain an ISO 8601 timestamp, operation kind, overall result and per-item source, original requested destination, actual destination, conflict resolution and outcome. A skipped item has no actual destination. Partial success, cancellation and unknown state have distinct results. Cancellation of an accepted transfer during conflict planning is recorded as well.

```toml
[fileOperations.history]
enabled = true
limit = 100
```

Disabling recording retains existing records. A separate advisory lock serializes read, append, retention and atomic publication across app instances. Log errors are reported separately from file operation results.

Undo / Redo is shared by the windows, tabs and panes in the running app instance. Eligible changes are same-volume moves and renames on a local internal volume, without replacement or merge. Regular files require one hard link. Symlinks and unidentifiable targets are excluded. A partially successful batch can undo its successfully moved items together when every successful item is eligible and no result is unknown.

Before each inverse, all items, both parent directories and vacant destinations are checked. Exclusive renames prevent destination replacement. If a check or inverse fails, processing stops and the history is cleared. An inverse that partly completed is logged as partial success. Other file mutations clear the history. Requesting Undo when unavailable displays the reason.
