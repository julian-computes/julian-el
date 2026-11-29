# j-review

Run `make -C j-review check PACKAGE_LINT_DIR=/path/to/package-lint` from the monorepo root before handing off changes to j-review. It runs Checkdoc, package-lint, warning-free byte compilation, and ERT in batch Emacs. Use this command to reproduce lint diagnostics independently of a running editor. See the package README for tool paths.
