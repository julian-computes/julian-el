EMACS ?= emacs

.PHONY: check lint test

check: lint test

lint:
	$(EMACS) -Q --batch $(if $(PACKAGE_LINT_DIR),-L "$(PACKAGE_LINT_DIR)") -L . -l test/j-review-lint.el

test:
	$(EMACS) -Q --batch -L . -l test/j-review-test.el -f ert-run-tests-batch-and-exit
