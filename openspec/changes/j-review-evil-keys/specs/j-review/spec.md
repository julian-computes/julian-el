# Spec Delta

## ADDED Requirements

### Requirement: Move by a count
Hunk, file, and commit movement SHALL accept a count and move that many units in the given direction as one step. Movement SHALL stop at the last reachable position when the count passes an endpoint.

#### Scenario: Move three hunks
- **WHEN** the user moves forward by hunk with a count of 3
- **THEN** the viewer shows the position three hunk stops ahead, crossing file and commit boundaries as needed, and the intermediate positions are not displayed.

#### Scenario: Count passes the end
- **WHEN** the count is larger than the number of remaining stops
- **THEN** the viewer moves to the last stop in that direction and reports that it reached the boundary.

#### Scenario: Synchronized checkout
- **WHEN** a counted move in a synchronized review lands on a different commit
- **THEN** the checkout changes once, directly to the destination commit, subject to the usual pending-edit checks.

### Requirement: Repeat movement without the prefix
When the user has enabled `repeat-mode`, the viewer SHALL let the next and previous hunk, file, and commit commands repeat through their single keys after any of them is invoked through the review prefix.

#### Scenario: Step through hunks
- **WHEN** `repeat-mode` is on and the user invokes the next hunk command through the review prefix
- **THEN** pressing `n` again moves to the next hunk, and the other movement keys continue the repetition until another key is pressed.

#### Scenario: Repeat mode off
- **WHEN** `repeat-mode` is off
- **THEN** each movement requires the review prefix, as before.

### Requirement: Choose review actions from a menu
The viewer SHALL provide a command that opens a menu of review actions with one key per action while the selected frame shows a review. The menu SHALL include context scope selection, context refresh, amend, hide, and end. Without a visible review, the command SHALL offer the start choices instead.

#### Scenario: Review visible
- **WHEN** the user runs the menu command in a frame that shows a review
- **THEN** the viewer lists the review actions with their keys, and a single key runs the chosen action.

#### Scenario: No review visible
- **WHEN** the user runs the menu command in a frame that shows no review
- **THEN** the viewer offers the commit, range, branch, and resume choices.

### Requirement: Offer optional Evil bindings
An optional library SHALL bind Evil normal-state keys in review windows: `]d` and `[d` for the next and previous hunk, `]f` and `[f` for files, and `]r` and `[r` for commits, each accepting a count. In read-only review panes, `q` SHALL hide the review. The bindings SHALL apply only in windows that belong to a visible review, and the core package SHALL not require Evil.

#### Scenario: Navigate with Evil keys
- **WHEN** Evil and the optional library are loaded and the user presses `3]d` in normal state in a review pane
- **THEN** the viewer moves three hunks forward.

#### Scenario: Same buffer outside the review
- **WHEN** the live source buffer from a synchronized review is also shown in a window outside the review layout
- **THEN** that window keeps the user's ordinary bindings for these keys, and `q` keeps its usual meaning in the live source pane.

#### Scenario: Without Evil
- **WHEN** the user loads j-review without Evil or the optional library
- **THEN** the review works with the review prefix, the menu command, and repeat-mode support.
