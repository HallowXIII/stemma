# Design: stage slices, paradigm amendment, and contact between families

Status: **proposal**, from a design discussion in December 2026. Nothing
here is built. Section numbers (§) point to `schema.md`. Effort uses the
roadmap's scale: **S** is two hours or less, **M** half a day to a day,
**L** one to three days.

## Why

Two things make a larger project unwieldy.

1. **Everything about an item is filed under the item.** A paradigm's
   `becomes`, `lost` and re-formings, an affix's `allomorphs`, an entry's
   events, glosses, fates and expectations all sit in family-level files,
   inside the entry they belong to. Both the files and the single entries
   grow with every stage. A person working on a language thinks in
   temporal steps ("what happens in Old French"), and the files can't be
   cut that way.
2. **A project is one family.** A conworld has unrelated languages that
   lend each other words, expressions and grammatical patterns. stemma
   can't hold two families, and can't build two languages that borrow
   from each other.

The two overlap: both are solved by making the **stage** the unit of
storage. Once a stage directory owns its lexicon, its share of the
morphology and its notation, a second family is only a set of stage
directories whose `parent` chain ends at another root.

## Where things stand

- Stage-keyed data is already everywhere, but always nested inside the
  item: `becomes`, `lost`, `allomorphs`, `cite`, `gloss`, `notes`,
  `properties`, `fate`, `expect`, and every `at:`. Each is a fact of the
  shape (item, stage, field, value).
- The family is assumed in three places. `stageTree` (`Load.hs`) rejects
  more than one root stage; ids are unique across the project; and
  `notation` and `morphology.yaml` are one per project.
- Loans order whole stages. The build computes donor stages before
  recipient stages and fails with "loans form a cycle through stage …"
  (`Build.hs`). Two stages that borrow from each other can't be built,
  within one family or across two.
- A paradigm changes in two unrelated ways. An `at:` re-forming keeps the
  paradigm's name, and the cells it doesn't name keep their forms.
  `becomes` gives a new name, and every cell is rebuilt from the new
  templates unless it `continues` an old one (§2). So `noun-a` >
  `noun-a-wr` rebuilds six cells to change one.

## Principles

- **Four constructs under the hood** (part 0). The schema's names stay,
  as sugar, and what the build computes does not change. New syntax is
  written on the constructs directly.
- **Composition is the loader's work.** It lowers every file, in either
  layout, to the same steps and attributes, as dimensions and `extends`
  are expanded on loading today.
- **Both layouts stay valid.** A stage map inside an entry and a file in
  a stage directory say the same thing. `examples/romance` keeps working,
  and a project can move over piece by piece.
- **Semantics stays prose.** Contact adds references that resolve, not a
  model of meaning.

---

## 0. Four constructs under the hood

Everything dated in the schema is one of four kinds of statement about an
item at a stage. The build does this for each item and stage: pick the
form that enters, adjust it, run the rules, and perhaps overrule the
result. Beside that, the item has attributes that change.

| construct | meaning | written today as |
|---|---|---|
| **source** | where the form entering the stage comes from | below |
| **alter** | change that form before the rules | `analogy` (`replace`, `rule`), a loan's `adapt` |
| **set** | give the stage's output by hand | `irregular` |
| **attribute** | what the item is, from this stage on | `gloss`, `category`, `properties`, `notes`, `cite`, `fate`'s `replaced-by`, and the paradigm an entry has |

A source is one of:

- **inherited**: the default, and `keep` (part 2);
- **written**: a root's `form`, a `stem`, an allomorph's form;
- **built** from parts: a derivative, `reform`, an `at:` cell, the cells
  of a `repattern` or `becomes`;
- **taken** from another item: `continues` (a cell of the same entry),
  `loan` (another stage), a suppletive `base` with `morph: ~`;
- **none**: `fate: lost`, a paradigm's `lost`.

**The old names stay, as sugar.** No file changes. The loader lowers
every surface form to these constructs, and the build knows nothing
else.

### What the code had

Before this part was built, the build was partly there. `Load.hs` already
turned `repattern` and `becomes` into `Rebuild` and `Continue` events on
cells, which nobody writes by hand. The rest was spread out: a list of
events folded in order, with seven kinds; fates read separately;
`Irregular` picked out of the events again after the rules; `itBuild`
for the stage where the item is formed; and attributes in five shapes.

### The normal form

**Built** (branch `normal-form`), with no change in any output.

```haskell
data From                          -- where a form comes from
  = Written Text
  | Joined [Piece]                 -- a piece is an item, or a written stem
  | Taken ItemId                   -- a sibling's form, as it is
  | Loaned StageId ItemId (Maybe RulesRef)
  | NoForm

data Passage = Passage             -- what happens on entering a stage
  { psSource     :: Maybe Sourced  -- Nothing: inherited
  , psRegular    :: Maybe Sourced  -- the source in the regular run
  , psSuperseded :: [Text]         -- for trace
  , psAlter      :: [Alter]        -- in order
  , psSet        :: Maybe (Text, Maybe Text)
  }

data Staged a = Always a | Since [(StageId, a)]
```

- An item has `itFormed :: From`, how it is formed from the forms at the
  end of its stage, and `itPassages :: Map StageId Passage`. Together
  they replace `itBuild`, `itEvents` and `itFate`. `passages` in
  `Load.hs` is the lowering; the surface `Event` type is still what the
  YAML parses to, and what the loader's paradigm logic produces.
- A `Sourced` is a `From` with the name the user gave it (for error
  messages) and what a trace says of it.
- **Order is fixed**: source, alter, rules, set. `enter` in `Build.hs` is
  one function of a passage, in place of the fold over events.
- **`Staged a`** is every attribute: gloss, notes, properties, the cell
  cited, the category, and the paradigm an entry has. `stagedIn` is the
  one lookup: the nearest on the path to the root, and the last written
  where several share a stage. `stagedAll` is for notes, which add up.

Three things turned out differently from the sketch above.

- **Formation is not a passage.** An item can be formed at a stage and
  also enter that stage by a source of its own (a cell that a later
  paradigm adds is joined from the forms *entering* the stage, where one
  coined there is joined from its *final* forms). So formation is a
  field beside the passages. This is the timing axis, below.
- **The regular run needs a source of its own**, not a flag. Where a
  cell continues another and is also re-formed at the same stage, the
  actual run takes the re-forming and the regular run the continuation.
- **Sources can stack.** A change of paradigm gives a cell, and an `at:`
  re-forms it at the same stage. The last source wins; the trace still
  says what the others were (`psSuperseded`).

Behaviour differs from before only in cases no fixture has:

- An analogy written *before* a `reform`, a `loan` or a re-forming at
  the same stage used to be undone by it. Now the alters always follow
  the source.
- Where a source is superseded at its own stage, it is no longer
  evaluated: its allomorph choices are not in the trace, and an error in
  it is not raised.
- A `reform` on an item with no source to rebuild is an error on
  loading, not in the build.
- Where an item has a fate and a source at one stage, the fate wins in
  every case. (It did, except for an item formed at that same stage.)
- Two repatterns of one entry at one stage: the last wins, not the
  first.

### What it makes plain

- **Timing is a second axis.** A passage's source and alters act on the
  form entering the stage, and `set` on its output. But formation is from
  the stage's final forms, and a `loan` source skips its stage's rules
  where a `loan` event goes through them. Open finding 22 (events after
  the stage's rules) is the missing square: alter, on leaving. `itFormed`
  beside `itPassages` is this axis as it stands; a timing field on the
  passage would be the general form.
- **A paradigm's statement is an entry's, for every member.** Paradigm
  `events`, re-formings, `lost` and `becomes` are lowered to passages on
  the members' cells. The rule for the user: what can be said of a cell
  on an entry can be said on a paradigm; the entry's wins.
- **`allomorphs` and `expect` are not passages.** One is a choice of form
  inside a join, the other an assertion.

### How it was checked

`build/lexicon.json`, `trace.json`, `forms.tsv`, `diff.txt` and the
build's own output, for `examples/romance` and every fixture, are byte
for byte what they were; so are `history`, `trace`, `paradigm` and
`shifts` over a sample of items. The test suite passes.

### Left to do

- The loader still builds lists of `Event` for the cells of a paradigm
  and lowers them at the end. Producing passages directly would let
  `Rebuild` and `Continue` leave `EventKind`. It is worth doing with
  stage slices (part 1), which rewrite that code anyway.
- `ParadigmDef` keeps its own fields (`pfLost`, `pfBecomes`, `pfAt`,
  `pfContinues`). Part 2 changes them.

---

## 1. Stage slices

### Layout

```
family.yaml                    as now; may shrink to a name and defaults
stages/
  latin/
    stage.yaml                 name, abbr, alphabet, forbid, orthography ...
    morphology.yaml            affixes and paradigms formed here
    lexicon/*.yaml             entries formed here
  western-romance/
    stage.yaml                 parent: vulgar-latin, rules: ...
    morphology.yaml            new affixes and paradigms; amendments
    lexicon/*.yaml             new entries; amendments
rules/*.bsc                    as now
```

A file in a stage directory holds two kinds of thing:

- **Items formed at the stage.** `stage:` defaults to the directory, for
  entries, affixes and paradigms alike.
- **Amendments** to items from a stage above: what happens to them here.
  `at:` and the stage keys of maps are implied.

```yaml
# stages/french/lexicon/verbs.yaml
- amend: amare
  gloss: "love; like"
  cells:
    FUT.1SG: { from: { stem: "ajm-", morph: [~, INF.A, FUT.1SG] } }
    INF:     { alter: { replace: { a: aj } }, model: "aime" }
  expect: { INF: eme, PRS.1SG: ɛm }

# stages/ibero-romance/lexicon/nouns.yaml
- amend: corpus
  paradigm: noun-o             # an attribute; was a repattern event
  stem: "kɔ́rp-"

# stages/western-romance/morphology.yaml
paradigms:
  noun-o: { lost: ["GEN.*"] }
  noun-a:
    cells:
      - NOM.PL: A.ACC.PL       # an amendment: see part 2
```

An amendment is written on the constructs of part 0: what is said of a
cell goes under the cell (`from`, `alter`, `set`, `keep`, `lost`), not in
a list of events that point at cells. The old forms (`events:`, `at:`,
`fate`) are accepted too, and mean the same.

An amendment may only name an item whose stage is an ancestor of the
directory's stage, or that stage itself.

### Merging

Merging is of steps and attributes (part 0):

- Two sources, or two `set`s, for one item at one stage are an error
  that names both places. So is the same attribute given twice at one
  stage.
- Attributes that add up (`notes`) add up as they do now.
- An item's alters at one stage come from one file, since their order
  matters. Nothing else depends on order.

### Reading it back

Once *homo* is spread over six files, something has to put it together
again.

- `stemma show ID` prints the composed entry as YAML, with the file and
  line each fact came from.
- The loader keeps that provenance for every fact. The server needs it
  to know which lines an edit touches, and where a new fact goes: by
  default in the stage directory if the project has one for that stage,
  and otherwise in the entry.

### Rules are not sliced

One rules file per line of descent, cut by `report`, carries Brassica's
categories from one segment to the next (§1). A file per stage would
lose that. `rules:` references stay as they are; a stage directory may
hold the file, but need not.

### Expectations from a table

Most of the bulk of `examples/romance/lexicon/verbs.yaml` is `expect`
blocks, generated from `attested.tsv` by a script. A stage could read
its expectations from a table directly (`stages/french/expect.tsv`: id,
cell, form). It is independent of everything else here and worth doing
first.

---

## 2. How a paradigm changes

Paradigms change both subtly and totally. The Romance languages keep
some of the Latin declensions and conjugations and merge others. At the
other end, sound change can leave a paradigm standing in name only,
rebuilt on different forms.

### One transition, three fates

Where a paradigm changes at a stage, each cell does one of three things:

- **continues**: it keeps its form and its history, and goes through the
  stage's rules;
- **is rebuilt**: joined again from a template, with the affixes as they
  enter the stage;
- **is lost**.

The engine has all three. What differs between a subtle change and a
total one is the default for the cells nobody mentions, and that is
separate from whether the name changes.

| | name | cells not mentioned |
|---|---|---|
| **amendment** | the same | continue |
| **succession** (`becomes`) | a new one | are rebuilt, unless they `continue` |

### Amendment

A paradigm named in a stage slice, with the cells that change. The cells
listed are re-formed at that stage for every entry with the paradigm, as
a paradigm's `at:` re-forming does now; `lost` removes cells; the rest
continue. It is the same thing as `at:` re-formings written inside the
paradigm, which stay valid.

This replaces the shadow paradigms of the Romance example (`noun-a-wr`,
`noun-c-wr`, `adj-o-a-wr`), which exist to change one cell and rebuild
the others in passing. That is harmless one stage below Latin. After
heavier sound change it is wrong, since the affixes' own reflexes no
longer join into the forms the words have.

### Succession

`becomes` stays as it is, for a real change of class: the paradigm is
another one from that stage on, and its cells are rebuilt from its
templates.

Add a wildcard for mergers: `continues: "*"` on the new paradigm means
that every cell with the same name carries on from the old one. Merging
subtypes is mostly this. The forms persist; what changes is which class
the word belongs to, and that matters to words coined later and to later
amendments, not to the forms there already.

So the name carries information. Paradigms that merge need one new name.
A paradigm that drifts keeps its own.

### Amending a dimension member

A re-forming is per cell today. Where the system stands and the
exponents are replaced, the change belongs to a member of a dimension:

```yaml
# stages/nishnaabemwin/morphology.yaml
paradigms:
  noun-possessed:
    dimensions:
      - possessor: [1: POSS.1.NEW, 2: POSS.2.NEW, 3: POSS.3.NEW]
```

Every cell with an amended member is re-formed; the others continue.

The case in mind is the Nishnaabemwin possessive prefixes. Syncope
reduced *ni-*, *gi-*, *o-* to *n-*, *g-*, *w-*, and new prefixes
(*ndoo-*, *gdoo-*, *wdoo-*) arose from the old prefix, the linking *-d-*
and the first vowel of vowel-initial stems. The cells are the same; the
forms are new. (The details want checking against Valentine's grammar
before this goes into an example.) Where old and new prefixes stand side
by side, the new member is a variant (`1~new`), which exists already.

### Affixes born by resegmentation

An affix can have a `source`, but only a whole item or cell (`FUT.1SG`
from *habēre*). *ndoo-* is a piece of a joined form with the stem taken
out. Written by hand at its stage, it loses its etymology and stops
following the rules. A new source:

```yaml
affixes:
  POSS.1.NEW:
    source: { resegment: { of: akik.1, drop: ~ } }
```

builds the model form, removes the base, and takes what is left as the
affix, bound, with the model as its etymology. It needs the boundaries
to be in the form (`notation.boundary`), or the base can't be found.

### Holdouts: `keep`

Where a change leaves some words behind, it is lexical: English *oxen*
and *children*, when the nouns went over to *-s*. That is a list of
words, so it belongs on the entries:

```yaml
- id: ox
  cells:
    PL: { at: middle-english, keep: true }
```

The paradigm's amendment of that cell at that stage does not reach the
entry, and the cell continues.

Today an entry keeps an older form by re-forming to it (§2), which joins
the old template from the parts as they enter the stage. After enough
sound change that isn't the form the word had. `keep` continues the real
history.

- The build knows the fossils. `lexicon.json` marks them, the dictionary
  can call them irregular without an `irregular` event, and
  `stemma fossils STAGE` lists them.
- Which side gets written out is a matter of cost. Where most words take
  the change, amend the paradigm and mark the holdouts. Where few take
  it (lexical diffusion), leave the paradigm and re-form those entries'
  cells, which works now.

### Considered and dropped: an amendment for new words only

An amendment that changes the template for words formed later and leaves
every existing form alone. No case needs it:

- where the affix's reflex has drifted, `allomorphs` already apply only
  to forms joined from their stage on (§2);
- where cells have merged, a continuing cell already has a template
  beside it for words formed with the paradigm (`noun-rom`: existing
  nouns continue the accusative, and *perro* is built as an o-stem);
- where only some words are left alone, it is `keep`.

---

## 3. Contact between families

### A forest

- `stageTree` allows several roots. Each tree is a family; a root with a
  lexicon and no rules is a stub, for a substrate or a neighbour nobody
  wants to derive.
- "The root stage" as a default (for affixes, paradigms and entries)
  means the root of the item's own tree. In a stage directory the
  default is the directory.
- `notation` belongs to a root stage and holds for its tree. Different
  transcriptions meet in the `adapt` rules, which must declare the
  donor's graphemes.
- **Ids are unique within a tree.** A reference already names a stage
  (`{id @ stage}`, `loan: { from: STAGE, id }`), and the stage gives the
  tree. A reference without a stage means the tree of the item it is
  written in. Stage ids stay unique across the project. Build products
  need a tree-qualified id (`tree/id`), which changes `lexicon.json`.

### Loans ordered by item

The build orders stages so that donors come first. Order the loans by
item instead: a stage may be computed in more than one pass, or lazily,
so long as no item's form depends on itself. Then two contemporary
languages can borrow from each other, and a word can go out and come
back at a later stage. Only a word that depends on its own form is a
cycle.

Beside the normal form (part 0), this is the one change to the engine in
this document, and it is useful in a single family too.

### Contact as part of a stage

A recipient stage names its donors once, with the default adaptation:

```yaml
# stages/middle-english/stage.yaml
contact:
  old-french: { adapt: rules/french-into-english.bsc }
```

and a file of loans gets a header in place of a `source` on every entry:

```yaml
# stages/middle-english/lexicon/french-loans.yaml
defaults:
  source: { loan: { from: old-french } }
entries:
  - id: beef
    loan: boef            # the donor's id
```

This is the stage slice again: "the French loans in Middle English" is
one file in one directory. File `defaults` are useful beyond loans
(`paradigm`, `category`).

### A model that resolves

Calques, borrowed meanings and borrowed grammatical patterns take no
form from the other language, only a model. `model:` on an analogy is
prose today. Let it be a reference as well, and allow it on derivatives,
re-formings, amendments and stage glosses:

```yaml
- id: skyscraper-fr
  source: { compound: [gratter, ciel] }
  model: { id: skyscraper, stage: english }      # a calque

- amend: realiser
  gloss: "carry out; realise (understand)"
  model: { id: realise, stage: english }         # a borrowed meaning
```

- The reference must resolve, as a note's does, but nothing is computed
  from it: it is not a dependency of the form.
- It appears in etymologies and in `lexicon.json`.
- `stemma contact A B` lists what B has from A: loans, calques and
  modelled changes.

### Dates (optional)

`from:` and `to:` on a stage, in the world's own years. The build can
then warn about a loan or a model taken from a stage later than its
recipient, and the UI can draw unrelated families on one timeline.

---

## Order

| | change | effort | needs |
|---|---|---|---|
| 1 | Expectations from a per-stage table | S | — |
| 2 | The normal form (part 0), with no change in output. **Done.** | L | — |
| 3 | Loans ordered by item | M | 2 |
| 4 | Stage slices: stage directories, `amend` for entries, merging with provenance, `stemma show` | L | 2 |
| 5 | Paradigm amendment in a slice; `continues: "*"`; `keep` and `stemma fossils` | M | 4 |
| 6 | Amending a dimension member | M | 5 |
| 7 | Several roots, ids per tree, tree-qualified ids in the build products | L | 4 |
| 8 | `contact` on a stage, file `defaults` | S | 4, 7 |
| 9 | `model:` as a reference, `stemma contact` | M | 7 |
| 10 | `resegment` sources | M | 2 |
| 11 | Stage dates | S | 7 |

The server and `ui/` follow 4 (writing edits to the right file) and 7
(a tree switcher), and are not counted here.

## Open questions

- **Retiring the sugar.** The old names stay "for now". Whether `events:`
  and `repattern` are ever deprecated in favour of the cell-centred
  form can wait until the new form has been used in a real project.
- **Timing in the surface syntax.** If the normal form has a timing
  field, does the user get one (`alter` after the rules, finding 22), and
  under what name?

- **Amending an amendment.** If Western Romance amends `noun-a` and
  Old French amends it again, the second applies to the first's result.
  Is there any case where a lower stage needs to undo an amendment made
  above it, other than by `keep` on entries?
- **`extends` and amendments.** Does a paradigm that extends an amended
  one inherit the amendments, as it inherits re-formings and `lost` now?
  Presumably yes.
- **`resegment` when the model changes.** The new affix follows its
  model's form. If an analogy later reaches the model, should the affix
  move with it, or is it frozen like a derivative?
- **Converting layouts.** A command that rewrites a project from one
  layout to the other would make the migration easy, but comments can't
  be carried over reliably. Probably not worth it.
- **Shared morphology across trees.** A borrowed affix is a loan like
  any other. A borrowed paradigm (a whole conjugation taken with its
  verbs) has no obvious form yet.
