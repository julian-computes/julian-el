# Tasks

## 1. Review events and header extras in the core

- [x] 1.1 Add `j-review-event-functions` and a wrapped dispatcher shared with `j-review--notify-rewrite`. Report `move`, `hide`, `resume`, `rewrite`, and `end` events with the repository and position. Verify with ERT tests that a listener sees one `move` per hunk step, including counted moves, and that a failing listener is reported while later listeners still run.
- [x] 1.2 Report `edit` events from a buffer-local `after-save-hook` on the live source. Include the path and the line ranges changed since the last save, and collect ranges only when listeners exist. Verify with an ERT test that edits and a save in a synchronized review produce one `edit` event with the right ranges.
- [x] 1.3 Add `j-review-header-functions` and the `:eval` element in the review header. Verify with an ERT test that a function's string appears in the header and that a nil return leaves the header unchanged.
- [x] 1.4 Document the event hook and header functions in the README's extension section. Verify that `make -C j-review check` passes with no behavior change when no listener is registered.

## 2. Comment sessions and the log

- [x] 2.1 Create `j-review/j-review-comments.el`, add it to the lint sources in `test/j-review-lint.el`, and verify that `make -C j-review lint` passes and that the core works with the file unloaded.
- [x] 2.2 Implement the per-review session, created lazily under `<git-common-dir>/j-review/sessions/<ts>/`, and `events.eld` with a flush per entry. Verify with ERT tests that a review with no comments creates no directory, that hide and resume keep one session, and that a truncated last line is skipped when reading.
- [x] 2.3 Implement anchor snapshots for a selection, the current hunk, a file-level stop, and a commit with no changed files, with the excerpt capped by `j-review-comments-excerpt-lines`. Verify with ERT tests for each kind of anchor.
- [x] 2.4 Implement `j-review-comments-add`, `j-review-comments-resolve`, and `j-review-comments-log`. Verify with ERT tests that a pending comment resolves to text and to a failure, and that a logged entry is stored with its time.
- [x] 2.5 Listen to `rewrite` events and store each mapping in the log. Verify with an ERT test that an anchor shows the newest ID and the original ID after two amends.

## 3. Typed comments

- [x] 3.1 Implement `j-review-comment` with its buffer, where `C-c C-c` saves, `C-c C-k` cancels, and the header line names the anchor. Verify with ERT tests that saving adds one typed comment, that canceling adds nothing, and that running the command outside a review explains and opens nothing.
- [x] 3.2 Implement `j-review-comment-edit` and `j-review-comment-delete` as appended entries, offering comments at the current position first. Verify with ERT tests that the latest text wins, that a deleted comment drops out, and that the log keeps both.

## 4. Transcript

- [x] 4.1 Implement the pure renderer in time and location order. It covers the header, sources, anchors, excerpts, pending and failed marks, and action entries in time order only. Verify with ERT tests that compare rendered output for fixed entries in both orders.
- [x] 4.2 Implement the transcript buffer: a read-only live view with `C-c r t`, finishing with `C-c r T`, the order prompt on a prefix argument, and copy and save commands. Verify with ERT tests that the live view picks up a new comment, that edits after finishing survive later events, that copying returns the edited text, and that a finished session takes no new entries.
- [x] 4.3 Implement `j-review-comments-reopen`. Verify with an ERT test that a saved session renders after its commits are removed and that `events.eld` is unchanged byte for byte.
- [x] 4.4 Handle the `end` event. When the user ends a review whose session has comments, ask whether to finish and open the transcript, and keep the record either way. Verify with ERT tests for both answers, for a session with no comments, and for a noninteractive end.
- [x] 4.5 Bind `;`, `t`, and `T` and add the Comment group to the review menu on load. Verify with ERT tests that the keys resolve only after loading. Document comments in the README, covering keys, both orders, export, where sessions live and how to delete them, and reopening, and verify that each documented command and variable exists.

## 5. Narration lifecycle and action logging

- [x] 5.1 Create `j-review/j-review-narrate.el` requiring comments, and add it to the lint sources. Verify that `make -C j-review lint` passes and that loading it without `rec` or any transcription program raises no error.
- [x] 5.2 Implement narration start and stop within the session, where stopping does not finish the session. Verify with ERT tests that commands outside a review explain and do nothing, that a second start reuses the narration in progress, and that a typed comment during a narration lands in the same transcript.
- [x] 5.3 Log `move`, `hide`, `resume`, `edit`, and `rewrite` actions through `j-review-comments-log` while narrating, and add the hidden-layout `window-buffer-change-functions` watcher. Verify with ERT tests that a move is logged with its position, that visiting a file while hidden logs its path and line but no contents, and that resuming removes the watcher.

## 6. Recording and transcription

- [x] 6.1 Implement the recorder from `j-review-narrate-record-command`. It starts with `make-process`, stops with `interrupt-process`, and waits for exit, and each clip adds a pending voice comment at its starting anchor. Verify with an ERT test that uses a fake recorder script that writes a placeholder file and exits on SIGINT, and with a test that a missing program reports the reason and the microphone permission hint and leaves no clip recording.
- [x] 6.2 Implement the engine registry, the FIFO queue, and result files `clip-NNN.<engine>.eld`, resolving each clip's comment. Verify with ERT tests using a stub engine that results arrive in order, that navigation is not blocked while a result is pending, and that `:error` results are saved and do not stop later clips.
- [x] 6.3 Implement the shell engine with `%f` and `%o` substitution. It reads `%o.json`, then `%o.txt`, then stdout, and parses whisper.cpp and OpenAI Whisper JSON. Verify with ERT tests that use small shell scripts emitting each format, plus one that exits non-zero.
- [x] 6.4 Implement `j-review-narrate-retry` for failed clips. Verify with an ERT test where a stub engine fails once and then succeeds.

## 7. Splitting and transcribing again

- [x] 7.1 Split segmented clips at moves into anchored pieces for the renderer, and list moves after plain-text clips. Verify with ERT tests for a move during a segmented clip and during a plain-text clip.
- [x] 7.2 Implement transcribing a saved session again with a chosen engine. Verify with an ERT test that a second stub engine writes new result files and leaves the audio, `events.eld`, and the first engine's results unchanged.

## 8. Narration keys, status, and documentation

- [x] 8.1 Bind `m` and `M` and add the Narrate group to the review menu on load. Verify with ERT tests that the keys resolve only after loading.
- [x] 8.2 Show recording status through `j-review-header-functions`, with a one-second timer only while recording. Verify with an ERT test that the header shows the recording mark and pending count and that no timer remains after a clip stops.
- [x] 8.3 Bind `gm` in `j-review-evil.el` through its table of optional library keys, one entry per optional library, bound from `after-load-functions` once the library loads. Verify with ERT tests that run only when Evil is on the load path: `gm` toggles talking when narration loads either before or after `j-review-evil`, and `gm` keeps its standard Evil meaning when only the base package and `j-review-evil` are loaded.
- [x] 8.4 Add a README section on narration covering loading, keys, recorder and engine settings, a whisper.cpp example, the macOS microphone permission, clip storage, and the Evil `gm` override. Verify that each documented command and variable exists.

## 9. Integration

- [x] 9.1 Run `make -C j-review check PACKAGE_LINT_DIR=...` and verify that Checkdoc, package-lint, byte compilation, and ERT all pass. Result with Emacs 31.1: everything passes except `j-review-test-discard-needs-confirmation-and-only-touches-selected-paths`, which fails the same way on `main` before this change.
- [ ] 9.2 Manually review a short range in the running Emacs with `rec` and one real transcription command. Type a comment, speak a clip, move during a clip, amend, then finish and copy the transcript in both orders. Record the result in this task, as was done for the picker check.

## Workflow follow-up

- Archive `j-review-evil-keys` before archiving this change, since this change adds to its menu and Evil library.
- Archive this change after review.
