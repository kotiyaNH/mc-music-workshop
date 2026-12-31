# Local patch

Vendored from https://github.com/edenkollcinaku/ExpressiveUI tag 1.0.0-beta.1 (MIT, see LICENSE; Apache-2.0 parts see NOTICE).

One-line fix in `ExpressiveAnchoredDraggable.update`: local `let move = firstMove` renamed to `firstMoveAction`, because it shadows the `move(to:)` method and fails to compile with Xcode 26 (upstream tested on iOS 27 simulator).
