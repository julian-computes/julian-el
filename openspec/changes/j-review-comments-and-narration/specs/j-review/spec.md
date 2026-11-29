# Spec Delta

## ADDED Requirements

### Requirement: Report review events to listeners
The viewer SHALL report each review event to registered listeners: a move to a new position, hiding and resuming the layout, an edit saved to the live source, a successful rewrite with its commit mapping, and the end of the session. Each event SHALL identify the repository and the review position. The viewer SHALL NOT depend on any listener.

#### Scenario: Listener receives a move
- **WHEN** a listener is registered and the user moves to the next hunk
- **THEN** the listener receives one move event naming the repository, commit, file paths, and hunk of the new position.

#### Scenario: Listener fails
- **WHEN** a listener signals an error while handling an event
- **THEN** the viewer reports the failure, completes the user's action, and still calls the remaining listeners.

#### Scenario: No listeners
- **WHEN** no listener is registered
- **THEN** the viewer behaves as it does without event reporting.
