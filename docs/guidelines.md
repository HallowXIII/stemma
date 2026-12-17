# Coding guidelines

How stemma's code should be written and reviewed. It is for anyone
changing the code, human or agent, and it is what the reviewer agent
checks a change against (see §13).

Each rule is a **must** or a **should**. A *must* is a reason to block a
change. A *should* can be broken for a reason, and the reason should be
given in a comment or the commit message. Reviews cite rules by section,
as in "§6.2".

**Existing code.** Most of the code predates this document and breaks some
of it: long `where` blocks, `Map.!`, tuples that should be records,
logic inside `IO` (`writeBuild`, `build`). Don't fix code a change
doesn't otherwise touch. Within a function you are already changing,
leave it better than you found it, but keep large clean-ups (splitting
`runMode`, say) to commits of their own (§12).

## 1. Principles

1. **The project format is the product.** `docs/schema.md` is a promise to
   users with YAML files of their own. A change that alters what an
   existing project builds to, or rejects a file that used to load, needs
   a reason and a note in the docs.
2. **Plain over clever.** The domain (sound change, paradigms, dated
   events) is hard enough. Code should read top to bottom without having
   to decode point-free chains or type-level tricks.
3. **Errors are for the person writing the YAML.** Every message should
   say where the problem is and what to do about it, in their terms
   (items, stages, cells), not ours (maps, lookups).
4. **Effects at the boundary.** The logic is pure, and `IO` happens at
   the edges, where `main`, the server's handlers and the tests compose
   it (§6.7–6.9). Pure code is what can be tested, previewed in memory
   and reasoned about.
5. **Comments explain the linguistics.** Why a form goes through the
   parent's morphophonology is the hard part, and it belongs next to the
   code that does it.

## 2. Tools

1. **Must:** code is formatted with fourmolu, using `fourmolu.yaml` at the
   root: `fourmolu -i $(git ls-files '*.hs')`. It is in the dev shell
   (`nix develop`). Without Nix, install the version the dev shell pins
   (`fourmolu --version`), since versions format differently. CI checks
   the formatting before it builds, with the version pinned in
   `.github/workflows/build.yml`. When nixpkgs moves to a new fourmolu,
   update that pin, and reformat in a commit of its own.
2. **Must:** `cabal build all --enable-tests` gives no warnings under
   `-Wall`. Don't silence a warning with a pragma; fix it.
3. **Must:** `cabal test` passes. It builds the Romance example and every
   fixture, and checks the attested forms.
4. **Must:** CI builds on Linux, macOS and Windows. Keys for source files
   and paths written to JSON or Typst use `/` on every platform
   (`Stemma.Sources`). Use `System.FilePath` only for paths on disk, and
   read and write text as UTF-8 explicitly (`encodeUtf8`,
   `decodeUtf8Lenient`), never through the locale.
5. **Must:** `CPP` only around whole top-level declarations, never inside a
   `do` block or an expression. fourmolu cannot format a file that does
   that. Put the platform-specific part in a function of its own:

   ```haskell
   -- Bad: app/Main.hs today
   main = do
     setLocaleEncoding utf8
   #if defined(mingw32_HOST_OS)
     setConsoleOutputCP 65001
   #endif

   -- Good
   consoleUtf8 :: IO ()
   #if defined(mingw32_HOST_OS)
   consoleUtf8 = setConsoleOutputCP 65001
   #else
   consoleUtf8 = pure ()
   #endif
   ```

6. **Should:** lines fit in 100 columns. fourmolu breaks code at 100, but
   not long string literals or comments. Prose comments wrap at about 75,
   as they do now.

## 3. Modules

1. **Must:** every module starts with a Haddock comment saying what it
   is for, in a sentence or a short paragraph (`Stemma.Build` has a
   good one).
2. **Must:** every module has an explicit export list. Export what other
   modules use, and nothing kept only for convenience.
3. **Must:** imports come in groups separated by a blank line: `base` and
   other libraries, then `Stemma.*`, then `Server.*`. Within a group
   fourmolu sorts them.
4. **Should:** import names explicitly (`Data.Maybe (fromMaybe)`) or
   qualified. Unqualified open imports are fine only for this package's
   own modules and for vocabulary-heavy libraries used throughout a
   module (`Data.Aeson` in `Stemma.Types`, `Network.Wai` in
   `Server.Api`).
5. **Must:** use the usual qualified aliases:

   | Module                      | Alias  |
   |-----------------------------|--------|
   | `Data.Text`                 | `T`    |
   | `Data.Text.IO`              | `TIO`  |
   | `Data.Map.Strict`           | `Map`  |
   | `Data.Map.Lazy`             | `LMap` |
   | `Data.Set`                  | `Set`  |
   | `Data.ByteString`           | `B`    |
   | `Data.ByteString.Lazy`      | `BL`   |
   | `Data.Aeson`                | `A`    |
   | `Data.Aeson.KeyMap`         | `KM`   |
   | `Data.Aeson.Key`            | `Key`  |

6. **Should:** a module has one job. `Stemma.Load` and `Stemma.Build` are
   already near 800 lines. New work that is a separate concern
   (allomorph choice, the boundary checks) goes in a new module rather
   than growing them.
7. **Must:** the library (`src/`) does not depend on the server or the
   CLI. Code both executables need moves into `src/`.

## 4. Naming

1. **Must:** record fields have a short prefix from their type, written
   in the same case as the rest of the name: `rxForms` (`Reflex`),
   `evAt` (`Event`), `stParent` (`Stage`), `pdCells` (`Paradigm`). Pick a
   prefix that no other type uses.
2. **Should:** use the project's vocabulary, as `docs/schema.md` defines
   it: *item*, *entry*, *stage*, *cell*, *paradigm*, *event*, *reflex*,
   *form* (a list of graphemes), *spelled form*. Don't introduce a
   synonym for one of these (*word*, *node*, *slot*).
3. **Should:** local names may be short (`s` for a stage, `it` for an
   item, `f` for a form, `ev` for an event) if they follow these
   conventions and the scope is short. A binding used more than a dozen
   lines from where it is made gets a descriptive name.
4. **Should:** British spelling in identifiers, messages and docs
   (`tokenise`, `honours`), as elsewhere in the project.

## 5. Types and data

1. **Must:** a tuple of three or more, or one that crosses a function
   boundary, becomes a record. `(f, descs, origin)` in `Stemma.Build` is
   the cautionary example: everything that touches it has to re-learn
   which slot is which.
2. **Should:** a `Bool` argument or field that selects between behaviours
   becomes a sum type (`data Mode = Actual | Regular`, as `runMode` has),
   unless its meaning is obvious at every call site.
3. **Should:** new kinds of identifier are `newtype`s. `StageId` and
   `ItemId` are `Text` synonyms for now; turning them into newtypes is
   its own refactor.
4. **Must:** a constructor that has invariants (a non-empty alphabet
   letter, a boundary without `*` or `-`) is checked where it is parsed,
   in its `FromJSON` instance or in `Stemma.Load`, and then trusted.
   Don't re-check it everywhere it is used.
5. **Should:** use `Map` and `Set` from `containers`, strict by default.
   Use `Data.Map.Lazy` only where laziness carries the algorithm (the
   knot-tied `inputs` in `runMode`), with a comment saying so.

## 6. Functions

1. **Must:** every top-level binding has a type signature, and every
   exported one a Haddock comment.
2. **Should:** a top-level function fits on a screen, about 60 lines.
   When a `where` block grows past a handful of helpers, or a helper
   needs a comment to explain what it is for, promote it to the top
   level with a signature and a Haddock comment. Helpers that close over
   many local variables are a sign the function needs a record of
   context instead.
3. **Should:** local helpers longer than a couple of lines get a type
   signature too.
4. **Must:** no partial functions in `src/` and `server/`: `head`, `tail`,
   `init`, `last`, `!!`, `fromJust`, `Map.!`, `T.head`, `read`, `error`
   or `undefined`. Use `Map.lookup`, pattern matching, `listToMaybe`,
   `readMaybe` and an error message. Where an invariant really makes a
   case impossible, say which invariant in a comment on that line. The
   test suite may be partial.
5. **Should:** prefer pattern matching, guards and `case` to boolean
   chains and `maybe`/`either` with long lambdas. A list comprehension
   with pattern guards is idiomatic here, but give each generator its own
   line once there are more than two.
6. **Should:** no point-free style beyond simple composition
   (`map T.words . filter (not . T.null)`). If it takes `flip` or `(.) .
   (.)`, write the arguments.
7. **Should:** a function is pure wherever it can be, and is lifted into
   an effectful context where it is used (`<$>`, `traverse`, `pure`,
   `either`). This holds *even if* its only caller, when it is written, is
   in `IO` or another monad: a function doesn't get a monadic type because
   its caller has one. A function that needs a value an effect produces
   takes that value as an argument.
8. **Must:** an `IO` action performs an effect and returns the result:
   it reads or writes a file, calls the engine, takes a lock, or sends a
   response. It may adapt the effect's own result, by decoding bytes or
   handling the effect's own exceptions (a missing file as `Nothing`),
   but it makes no decisions about stemma's domain. No validating,
   diffing, or choosing what to write inside `IO`. Effects are composed
   (sequenced, and connected through pure functions) as close to `main`
   as possible: in `main` and the command functions of `app/Main.hs`,
   the request handlers of `Server.Api`, and the checks in `test/`. The
   library offers pure functions and small actions, and does not string
   them together into programs.

   `Stemma.Output.writeBuild` breaks this. In one action it checks that
   the build can be written, reads the last `forms.tsv`, diffs it and
   writes four files. Split, it becomes:

   ```haskell
   -- Stemma.Output: pure. What a build writes, given the last forms.tsv.
   buildFiles :: Maybe Text -> Built -> Either [Text] ([(FilePath, BL.ByteString)], Maybe [Change])

   -- One effect each.
   readIfExists :: FilePath -> IO (Maybe Text)
   writeFiles :: FilePath -> [(FilePath, BL.ByteString)] -> IO ()

   -- app/Main.hs: the composition.
   old <- readIfExists (outDir </> "forms.tsv")
   (files, diff) <- orDie (buildFiles old built)
   writeFiles outDir files
   ```

   Now the diff and the JSON can be tested without a file system, and the
   server can preview a build's output without writing it.
9. **Must:** where an algorithm has to interleave an effect with pure
   work, as a build calls the engine stage after stage, the effect is
   passed in as an argument and the algorithm is polymorphic in the monad
   (`Monad m => ([Form] -> m [Evolution]) -> …`). Its type does not
   mention `IO`, so it can't do anything but call what it was given, and
   `IO` is chosen where it is run. The work between the effects is in
   pure functions of its own, not in the monadic code. `Stemma.Build` and
   the `Engine` record predate this rule. Changes to them move towards
   it, and the full conversion is a refactor of its own.

## 7. Errors and warnings

1. **Must:** the library never exits or throws for a problem in the
   user's project. It returns `Left` with messages, and the executables
   decide what to do. Exceptions are for bugs and for I/O failures.
2. **Must:** error and warning messages
   - start with what they are about: `"homo.SG: no form at old-french"`,
     `"rules/latin-to-wr.bsc#3: no such segment"`;
   - are lower case, with no full stop at the end;
   - quote YAML keys and values in backticks: ``"`continues` takes no
     other keys"``;
   - say what to do, when that isn't obvious.
3. **Should:** collect every error rather than stopping at the first, as
   `build` does with `partitionEithers`. Someone fixing a lexicon wants
   the whole list.
4. **Should:** when a function nests more than two levels of
   `case ... of Left e -> pure (Left e)` in `IO`, use `ExceptT` from
   `transformers`, or split the function. `build` shows the problem.
5. **Must:** a new warning comes with a test that triggers it.

## 8. The engine boundary

1. **Must:** stemma never parses or rewrites rules itself. Everything
   about a rules file goes through `Stemma.Engine`, so that another
   engine can be added. Code that would only work with Brassica belongs
   in `Stemma.Engine.Brassica`.
2. **Must:** `rulesApply` is called on batches, as many words at once as
   possible. Calling it per word is far slower.

## 9. Output and compatibility

1. **Must:** `build/lexicon.json` is read by `ui/index.html`,
   `typst/stemma.typ` and users' own documents. Add fields freely, but
   don't rename or remove one, or change its type, without updating
   both readers and saying so in the commit message.
2. **Must:** a change to the project format updates `docs/schema.md` in
   the same commit. A new key is optional, with a default that keeps
   existing projects building the same.
3. **Should:** `ui/index.html` stays one file with no build step and no
   network dependencies, so `stemma-server` can embed it.
4. **Must:** writes to the user's project files (the server's edits) keep
   comments and layout, change only the lines involved, and are
   test-built in memory before anything is written, as the existing
   edits are.

## 10. Comments and documentation

1. **Must:** exported functions and types, and record fields whose
   meaning isn't obvious from the name, have Haddock comments. Use `-- |`
   before a declaration and `-- ^` after a field.
2. **Should:** comments say *why*, and what the linguistics requires.
   `-- The regular run ignores events, but not continuations: a cell that
   continues another is the same word, under a new paradigm.` is the
   model. Don't restate the code.
3. **Should:** cite `docs/schema.md` by section (`§2`) or a finding by
   number (`findings 16`) when the code exists because of it.
4. **Must:** user-visible changes update the docs in the same change:
   `docs/schema.md` for the format, `README.md` for commands and the UI,
   `docs/roadmap.md` to mark an item **Done**, and `docs/findings.md`
   when a finding is answered.
5. **Should:** the docs are written in plain, short sentences, without
   marketing ("powerful", "seamlessly"). Read a page of `schema.md`
   first and match it.

## 11. Tests

1. **Must:** every feature has a fixture in `test/fixtures/<feature>/`,
   a minimal project that uses it and has `expect`s for its forms, listed
   in `projects` in `test/Example.hs`. Behaviour that `expect` cannot
   express (warnings, JSON fields, server edits) gets a `check…`
   function there.
2. **Must:** a bug fix comes with a test that fails without it.
3. **Must:** the Romance example keeps reproducing every attested form.
   If a change alters a Romance form, that is either a bug or a
   linguistic decision. Say which in the commit message.
4. **Should:** a check's failure message says what was expected and what
   happened, so a CI log is enough to see what broke.
5. **Should:** fixtures are as small as they can be. A fixture is
   documentation of the feature as much as a test.

## 12. Commits and branches

1. **Must:** work happens on a branch, `feature-<topic>` or
   `fix-<topic>`, and reaches `master` through a pull request.
2. **Must:** commit messages follow Conventional Commits, with a scope
   where it helps: `feat(paradigms): …`, `fix: …`, `docs(roadmap): …`,
   `test: …`, `refactor: …`, `chore(nix): …`, `ci: …`.
3. **Should:** the subject states the behaviour after the change, as the
   history does: `fix: source files are keyed with / on every platform`,
   not `fix: change key separator`. Lower case, no full stop.
4. **Must:** one logical change per commit. Formatting-only changes and
   refactors that change no behaviour are separate commits from features
   and fixes, so that a reviewer can read the behaviour change on its
   own.
5. **Must:** every commit builds and passes the tests.

## 13. Review checklist

What a reviewer, human or agent, goes through. Findings are graded:

- **blocking**: breaks a *must*, or is a bug: wrong forms, a crash, a
  lost user file, a broken platform;
- **should-fix**: breaks a *should* without a stated reason, or makes the
  code markedly harder to follow;
- **nit**: taste. Never blocks.

The checks:

1. Does it do what was asked, and only that? Unrelated changes are
   called out.
2. `fourmolu --mode check` is clean, the build has no warnings, and
   `cabal test` passes (§2).
3. Correctness first: wrong forms, edge cases (an empty form, a deleted
   word, a lost cell, a stage with no rules, a loan cycle), Windows
   paths, and what an existing project now builds to (§1.1, §9).
4. Partial functions and error messages (§6.4, §7).
5. Effects: does any new or changed `IO` action make decisions that
   belong in a pure function, or compose effects away from `main` and the
   handlers? Does a function have a monadic type it doesn't need
   (§6.7–6.9)?
6. Structure: function size, tuples, `Bool` flags, module growth (§3.6,
   §5, §6).
7. Tests: is the new behaviour, or the fixed bug, covered (§11)?
8. Docs: schema, README, roadmap, findings (§10.4).
9. The commit history (§12).
