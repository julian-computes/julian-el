# j-review

Review committed Git changes side by side in GNU Emacs 31.1 or later. The historical viewer uses local Git, Ediff, and the `diff` executable. It leaves the checkout alone. Synchronized review and history rewriting are planned separately. Rewriting will use Magit for staging and conflict resolution.

## Open a review

Load `j-review/j-review.el` with `M-x load-file`. Use `M-x j-review` to choose a commit, an explicit `BASE..TIP` range, or a branch and base. From the monorepo root, this example opens the last two commits in the running Emacs server:

```sh
emacsclient --eval -- '
  (let ((library (pop server-eval-args-left))
        (repository (pop server-eval-args-left))
        (range (pop server-eval-args-left)))
    (unless (featurep (quote j-review)) (load library nil t))
    (j-review-open :repository repository :range range
                   :checkout (quote historical)))' \
  "$PWD/j-review/j-review.el" "$PWD" 'HEAD~2..HEAD'
```

Pass `--socket-name NAME` before `--eval` to select a named server. The expression consumes the library path, repository path, and range as arguments. The running Emacs must be able to access those paths.

`j-review-open` takes keyword arguments. Supply `:repository` and exactly one of `:commit`, `:range`, or `:branch` with `:base`. The optional `:frame` is a live Emacs frame and defaults to the selected frame. Checkout mode defaults to historical in this build.

- A new review returns a plist with `:status opened`, the canonical `:repository`, and `:commit-count`.
- Repeating the same selection returns `:status resumed` at the existing position.
- A blocked request returns `:status blocked`, a symbolic `:reason`, and a human-readable `:message`. The Lisp entry point completes without prompting. If a frame is too small, enlarge it and use `M-x j-review-resume`.

## Move through the review

| Key | Action |
| --- | --- |
| `C-c r n`, `C-c r p` | Next or previous hunk |
| `C-c r ]`, `C-c r [` | Next or previous file |
| `C-c r }`, `C-c r {` | Next or previous commit |
| `C-c r h` | Hide the review and restore the previous layout |
| `C-c r q` | End the review |

Use `M-x j-review-resume` to return from ordinary source exploration. Customize `j-review-key-prefix` to change the review-local prefix. In Doom, with the library loaded, you can opt into a leader binding such as `SPC g j`:

```elisp
(map! :leader :desc "Git revision review" "g j" #'j-review)
```

## Development checks

Run the lint checks and ERT tests from the monorepo root. Point `PACKAGE_LINT_DIR` to the directory containing your installed copy of `package-lint.el` or `package-lint.elc`:

```sh
make -C j-review check PACKAGE_LINT_DIR=/path/to/package-lint
```

The command runs Checkdoc, package-lint, and byte compilation with warnings treated as errors, followed by ERT. It uses a fresh `emacs -Q --batch` process. The lint script disables file and directory settings and loads only its declared dependencies. Use `EMACS=/path/to/emacs` and the same version of package-lint when comparing results across machines. Use `make -C j-review test` to run ERT on its own.
