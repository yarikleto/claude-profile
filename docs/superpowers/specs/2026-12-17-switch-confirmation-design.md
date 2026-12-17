# Review changes before switching profiles

A harness update can install a skill while a profile is active. The next
switch would silently save it. Show changes since the last profile commit
before saving for `use`, `switch`, `new` and `fork`.

## Approaches

A notice after saving comes too late to stop an unexpected change. The
chosen approach asks before saving. Declining cancels the switch and keeps
live edits available for review. There is no discard option.

## Behaviour

List added, modified and deleted paths using the same history policy as
`diff`. Keep file contents private. Skip the question when nothing tracked
changed. Accept y or yes, ignoring case. Cancel on any other answer or EOF.
Ask before moving files, writing a switch marker or creating a destination.
Keep detached safeguards, crash recovery and explicit saves unchanged.
