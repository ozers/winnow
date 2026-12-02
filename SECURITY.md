# Security

Winnow removes files, so a bug that makes it remove the wrong thing is a
security bug. Please report it privately, not in a public issue.

**How to report:** open a [private security advisory](https://github.com/ozers/winnow/security/advisories/new)
on this repository. Include the macOS version, the command or button you used,
and what was removed or would have been.

Examples of what counts:

- anything outside the catalog getting removed, or anything inside the
  never-deleted floor (`ProtectedPaths`) being reachable
- a race where a path swapped between the review and the removal gets deleted
- a removal that runs without the approved plan's digest
- following a symlink or crossing to another volume during a scan or removal

You'll get a reply within a week. Fixes for these ship before anything else.
