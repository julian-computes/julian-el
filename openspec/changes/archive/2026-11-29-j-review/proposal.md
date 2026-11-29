# Proposal

## Why

Reviewing a sequence of Git commits in Emacs should support both close inspection of individual changes and exploration of the surrounding source. A dedicated review session can combine those activities with safe editing and optional local context.

## What Changes

- Open a j-review session for a commit, an explicit range, or a branch relative to a base, from Emacs or through `emacsclient`.
- Show side-by-side diffs with keyboard navigation, a resumable layout, and optional range, commit, and file context.
- Synchronize the existing checkout by default and offer a historical view that leaves the checkout alone.
- Support amending commits and replaying later work on one explicitly selected local branch, with Magit handling conflicts.
- Expose synchronous context providers and a post-rewrite hook for extensions.

## Capabilities

### New Capabilities

- `j-review` provides revision selection, diff navigation, checkout and rewrite lifecycles, and contextual information in GNU Emacs.

### Modified Capabilities

## Impact

The package targets GNU Emacs and uses local Git and Ediff, with Magit handling staging and conflict resolution. Doom and Evil integration is optional. The v1 scope is committed revisions and transient review sessions. Provider storage, agent and CI workflows, hosting integrations, and approval tracking are outside the package scope.
