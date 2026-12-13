# Files/iCloud reviewed sync (5.10)

Open **Đồng bộ Files/iCloud** from the cloud button in the editor toolbar, the Files/iCloud banner, or **Bản nháp & Đồng bộ**. Files opened through the system picker retain a bookmark to their original source and a separate local working copy. Links are stored privately with the project session, outside project files. After restarting, a fresh preview is required; a stored bookmark does not guarantee the provider still grants access.

For an older recovered local draft, open that tab and choose **Chọn nguồn gốc cho tab đang mở**. Select the actual original file. Relinking only records the source: it does not overwrite either side. A same-named import continues to create a separate local copy. Temporary copy/ZIP imports cannot retain an original source link.

Saving, formatting, Agent checkpoints and PC/Git changes update the local cache. They do not automatically write, rename or delete original Files/iCloud items. Open the sync screen, select a linked file and get a preview of local versus source. You can then explicitly:

- **Nhận Files/iCloud về local**: replace the local file and editor buffer with the source version. An unsaved draft is backed up before replacement.
- **Ghi local về file gốc**: replace the original source with the saved local version. Save a dirty local draft and refresh its preview first.

If the chosen source side is missing, the corresponding action is an explicit deletion of the other side, with an additional confirmation. Missing paths and revoked permissions are different: permission/provider errors preserve the link and local content and do not trigger an uncoordinated fallback write. Some providers cannot resolve a bookmark to an item that has been deleted; in that case the operation is refused until access is restored. Existing unresolved iCloud file versions must be resolved in Files before writes; this screen does not select or merge all historical provider versions.

Both exact disk snapshots, the selected link/path and the editor buffer are checked again before applying. IO runs off the main actor. The editor is temporarily read-only during application. Reads and writes use Apple's [NSFileCoordinator](https://developer.apple.com/documentation/foundation/nsfilecoordinator/coordinate(readingitemat:options:writingitemat:options:error:byaccessor:)); provider errors are shown. Local and source snapshots, including affected draft text, are saved in the existing recovery history before any mutation. Backup failure prevents the write. A second validation follows backup IO. The changed file is read back before reporting success.

**Writing the provider's local item is not confirmation that iCloud uploaded it to the server or another device.** Cloud upload/retry is managed by iOS and the File Provider. File coordination and revision checks protect cooperating writers; they are not a distributed transaction or a kernel-level compare-and-swap against arbitrary uncoordinated processes. The app uses a cancellation request for long coordination waits; it cannot hard-cancel an operating system file read already in progress.

## Linked folders

Opening an external project folder preserves its existing local cache and registers a folder bookmark. Select the folder in the sync screen and choose **Quét file văn bản hai bên để đối chiếu**. This collects the union of eligible relative paths, including files that exist on only one side, without applying them. Each file is reviewed independently.

Scanning is bounded to 400 eligible paths and 2,000 inspected entries per side. It skips symlinks, build/dependency folders, binary/non-UTF-8 files and files larger than 1 MiB. A limit or unreadable directory aborts the scan rather than silently applying a partial mirror. Up to 512 link records share the editor journal's 8 MiB budget. Existing links remain available even if a later scan is refused.

This is text-file reconciliation, not a full filesystem mirror: empty directories, permissions/ACLs, binary assets and automatic remote renames are not synchronized. A local rename keeps the existing file's source identity; it does not rename the original. The source path is shown before confirmation. Relink explicitly if a different destination is intended. Unlinking preserves both sides; unlinking a folder removes its child links too. PC Sync/SSH queues are not automatically flushed by a Files action.

## Recovery and validation

Open **Bản nháp & Đồng bộ** to export recovery history. Each apply records separate **Local** and **Files-iCloud** entries; the latest 20 entries are retained, rather than 20 pairs. Export creates a new `SyncRecovery` folder, without replacing the active project. Recovery history is local and is removed if the app is uninstalled.

Foundation tests cover changes on either side after preview, stale editor buffers, directions, creation/deletion, Unicode, symlinks, binary/size limits, failed-backup preservation and persisted link metadata. macOS CI additionally exercises the real NSFileCoordinator API with temporary files, including nested creation and a missing-source deletion. These checks do not replace signed-iPhone testing with iCloud/third-party providers, revoked permissions, eviction, suspension and real network conditions.
