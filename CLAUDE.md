# stemma

An etymological database for constructed language families, in Haskell.
`README.md` covers the layout and commands, and `docs/schema.md` the
project format.

- Follow `docs/guidelines.md` for any code you write or review.
- Before you report a change as done, check that
  `fourmolu --mode check` is clean on the files you changed,
  `cabal build all --enable-tests` has no warnings, and `cabal test`
  passes.
- For a change worth reviewing, the user may run `/stemma-supervise
  <task>`, which uses the `stemma-coder` and `stemma-reviewer` agents in
  `.claude/agents/`. `/stemma-review [branch]` runs the reviewer alone.
