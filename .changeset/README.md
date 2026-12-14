# Changesets

Run `pnpm changeset` to describe a change that should appear in a package's changelog. See
[the Changesets documentation](https://github.com/changesets/changesets). Each package (the CLI and
the four platform packages) is versioned and released on its own (`pnpm version:<package>`, then
the release workflow), so a changeset names one package; versions stay at 0.x before 1.0.
