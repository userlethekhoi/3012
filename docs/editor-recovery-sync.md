# Editor recovery and reviewed sync (5.9)

Version 5.10 adds [reviewed Files/iCloud reconciliation and safe original-file write-back](files-icloud-sync.md). The Files limitations below describe the 5.9 behavior; in 5.10 persisted links can be reopened for a fresh two-sided preview and explicit receive/send.

3012 restores text tabs, unsaved drafts, the selected tab, language override, pin and cursor/selection after restarting. Sessions are stored separately for each project in Application Support, outside project files. Documents paths survive an app-container change. Drafts are not automatically written over changed files.

The journal updates approximately once a second while editing and flushes when the app becomes inactive or enters the background. A sudden termination may lose edits since the last successful write. It cannot recover data after uninstalling the app. Up to 64 text tabs and 512 pending reviews share an 8 MiB budget, with a 1 MiB limit per text file. Errors and limits appear in the recovery banner; save/close tabs or resolve reviews to reduce usage. Binary/archive tabs are not journaled. A damaged journal is retained rather than deleted.

If disk content changed while a draft was pending, open **Bản nháp & Đồng bộ** from the banner. Compare the draft against disk and choose to keep the draft for a later save or use the disk version. Applying an old preview is rejected if disk bytes or the editor buffer changed; refresh and review again. Unavailable external files are opened as local recovered copies. Restored Files/iCloud mirror caches stay local: automatic write-back is disabled, and the banner explains that you must select external files again to compare. Reimporting a same-named standalone file creates a separate import instead of replacing the existing project file. Reopening a mirrored folder preserves existing cache files and merges only new paths; it does not reconnect automatic folder write-back. Full File Provider merge/reconciliation is not included.

## PC Sync

Install **3012-vscode-sync.vsix 5.9.0** from the same Release, or copy the full, newly generated companion script from the app. The old hosted script/old extension may connect, but cannot authorize guarded writes. Node.js 18+ is required for the new standalone companion.

Saving a file queues an outgoing change. Connecting or reconnecting no longer automatically flushes this queue. Open **PC Sync → Xem trước Outbox**, select an item, compare the PC version, then confirm. The PC checks exact content revisions and its workspace/process identity before writing. Unsaved VS Code documents block an incoming mobile write. Only a successful PC acknowledgment removes an outgoing request. If a response is lost, refresh the preview and inspect PC state before retrying. Changes are reviewed one at a time; this is not a multi-file distributed transaction.

Incoming snapshots and file operations enter **Bản nháp & Đồng bộ**, where you can keep local content or accept a change. Acceptance rechecks the source PC and the local file/buffer. Reconnect to the same PC project and pull a fresh snapshot after restarting the companion. Existing rename destinations, symlinks, unsupported entries and oversized operations are refused. A directory preview shows paths rather than a full recursive text diff. Text previews are truncated to 55 changed lines/2,000 characters per line; acceptance applies the full reviewed content.

Each project has its own persisted Outbox. A queue from an older app version is preserved separately and can be explicitly imported into the selected project for review. Clearing or discarding the Outbox discards pending requests, not local project files. PC Sync is text-oriented; it does not mirror all binary files or delete local files absent from a full snapshot.

## Git and backups

A Git Pull that conflicts with tracked/untracked local text stages previews before changing files. Resolve the relevant previews and Pull again to finish Git metadata. Keeping a divergent local file can leave the Pull blocked until you commit or otherwise reconcile it. Binary Git conflicts still require manual resolution. This is not a full Git merge UI or a whole-Pull rollback mechanism.

Before accepting a review, 3012 records disk data and affected editor buffers. The 20 most recent backups can be exported from **Bản nháp & Đồng bộ** into a new `Documents/SyncRecovery` folder, without replacing the current project. Guarded PC writes retain their own latest 20 backups under `.3012/sync-backups`. These are local recovery copies, not cloud backups or a cross-device undo transaction.

Foundation tests cover a fresh-process journal restore, exact-byte/buffer conflicts, limits, damaged journals, project separation and retention. Node tests exercise the actual Swift-generated companion over WebSocket as well as dirty-document checks. Physical iPhone suspension, File Provider permissions and real device-to-PC networking still require device testing.
