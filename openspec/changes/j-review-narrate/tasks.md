# Tasks

## 1. Review events and header extras in the core

- [ ] 1.1 Add `j-review-event-functions` and a wrapped dispatcher shared with `j-review--notify-rewrite`. Report `move`, `hide`, `resume`, `rewrite`, and `end` events with the repository and position. Verify with ERT tests that a listener sees one `move` per hunk step, including counted moves, and that a failing listener is reported while later listeners still run.
- [ ] 1.2 Report `edit` events from a buffer-local `after-save-hook` on the live source. Include the path and the line ranges changed since the last save, and collect ranges only when listeners exist. Verify with an ERT test that edits and a save in a synchronized review produce one `edit` event with the right ranges.
- [ ] 1.3 Add `j-review-header-functions` and the `:eval` element in the review header. Verify with an ERT test that a function's string appears in the header and that a nil return leaves the header unchanged.
- [ ] 1.4 Document the event hook and header functions in the README's extension section. Verify that `make -C j-review check` passes with no behavior change when no listener is registered.

## 2. Narration records and lifecycle

- [ ] 2.1 Create `j-review/j-review-narrate.el`, add it to the lint sources in `test/j-review-lint.el`, and verify that `make -C j-review lint` passes and that loading it without `rec` or any engine installed raises no error.
- [ ] 2.2 Implement narration start, finish, and the per-session state. Create the record directory under the Git common directory, and append events to `events.eld` with a flush per event. Verify with ERT tests that commands outside a review explain and do nothing, that a second start reuses the narration in progress, and that a truncated last line in `events.eld` is skipped when reading.
- [ ] 2.3 Listen to core events and log moves, hides, resumes, edits, and rewrites with anchor snapshots (excerpt, subject, line range). Add the `window-buffer-change-functions` watcher while the layout is hidden. Verify with ERT tests that hiding and visiting a file logs its path and line but no contents, and that resuming removes the watcher.
- [ ] 2.4 Handle the `end` event. When the user runs it, ask whether to finish and open the transcript, and keep the record either way. Verify with ERT tests for both answers and for a noninteractive end.

## 3. Recording and transcription

- [ ] 3.1 Implement the recorder from `j-review-narrate-record-command`. Start a clip with `make-process`, stop it with `interrupt-process`, and wait for exit. A nil command records no audio. Verify with an ERT test that uses a fake recorder script that writes a placeholder file and exits on SIGINT, and with a test that a missing program reports the reason and the microphone permission hint and leaves no clip recording.
- [ ] 3.2 Implement the engine registry, the FIFO transcription queue, and result files `clip-NNN.<engine>.eld`. Verify with ERT tests using a stub engine that results arrive in order, that navigation is not blocked while a result is pending, and that `:error` results are saved and do not stop later clips.
- [ ] 3.3 Implement the shell engine with `%f` and `%o` substitution. It reads `%o.json`, then `%o.txt`, then stdout, and parses whisper.cpp and OpenAI Whisper JSON. Verify with ERT tests that use small shell scripts emitting each format, plus one that exits non-zero.
- [ ] 3.4 Implement the typed engine. Verify with an ERT test that feeds the minibuffer input and checks that the clip's text is saved.
- [ ] 3.5 Implement `j-review-narrate-retry` for failed clips. Verify with an ERT test where a stub engine fails once and then succeeds.

## 4. Transcript

- [ ] 4.1 Implement the pure renderer from the log, results, and mappings to Markdown: header, clips in time order, `→` move lines, edit and amend entries, excerpts capped by `j-review-narrate-excerpt-lines`, anchors without excerpts for file-level stops, and failure marks. Verify with ERT tests that compare rendered output for fixed inputs.
- [ ] 4.2 Split clips with timed segments at moves, and apply rewrite mappings transitively with the earlier ID noted. Verify with ERT tests for a move during a segmented clip, a move during a plain-text clip, and a commit amended twice.
- [ ] 4.3 Implement the transcript buffer: a read-only live view during the narration, editable after finishing, with copy (`kill-new`) and save commands. Verify with ERT tests that live re-rendering picks up a new result, that edits after finishing survive later results, and that copying returns the edited text.
- [ ] 4.4 Implement reopening and rebuilding a saved narration with a chosen engine. Verify with an ERT test that rebuilding with a second stub engine writes new result files and leaves `events.eld` and the audio byte-for-byte unchanged.

## 5. Keys, status, and documentation

- [ ] 5.1 Bind `m` and `M` under the review prefix and add a Narrate group to the review menu on load. Verify with ERT tests that the keys resolve to the narration commands only after loading.
- [ ] 5.2 Show recording status through `j-review-header-functions`, with a one-second timer only while recording. Verify with an ERT test that the header shows the recording mark and pending count and that no timer remains after a clip stops.
- [ ] 5.3 Bind `gm` in `j-review-evil.el` after narration loads. Verify with an ERT test that runs only when Evil is on the load path.
- [ ] 5.4 Add a README section on narration covering loading, keys, recorder and engine settings, a whisper.cpp example, the macOS microphone permission, where records live and how to delete them, and the Evil `gm` override. Verify that each documented command and variable exists.

## 6. Integration

- [ ] 6.1 Run `make -C j-review check PACKAGE_LINT_DIR=...` and verify that Checkdoc, package-lint, byte compilation, and ERT all pass.
- [ ] 6.2 Manually narrate a short review in the running Emacs with `rec` and one real transcription command: speak, move during a clip, amend, then finish and copy. Record the result in this task, as was done for the picker check.

## Workflow follow-up

- Archive `j-review-evil-keys` before archiving this change, since this change adds to its menu and Evil library.
- Archive this change after review.
