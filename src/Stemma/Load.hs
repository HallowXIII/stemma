-- | Reading a project directory and flattening it into items.
--
-- Every thing that has a form at some stage is an 'Item': roots, affixes,
-- derivatives and paradigm cells alike. Cells are named @entry.CELL@.
module Stemma.Load
  ( Project (..)
  , Item (..)
  , ItemKind (..)
  , From (..)
  , Piece (..)
  , Sourced (..)
  , Alter (..)
  , Passage (..)
  , ParadigmDef (..)
  , loadProject
  , loadProjectWith
  , loadSources
  , projectRulesRefs
  , categoryIn
  , isAncestorOrSelf
  , ancestorsOrSelf
  , itemDeps
  , fromDeps
  , fateAt
  , itemFates
  , allomorphItems
  , paradigmAt
  , paradigmHistory
  , citedAt
  , glossAt
  , propertiesAt
  ) where

import Control.Applicative ((<|>))
import Control.Monad (forM_, unless, when)
import Data.ByteString (ByteString)
import Data.Foldable (toList)
import Data.List (elemIndex, nub, sortOn)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isJust, listToMaybe, mapMaybe, maybeToList)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Yaml qualified as Y

import Stemma.Sources
import Stemma.Types

data Project = Project
  { prDir :: FilePath
  , prFamily :: Family
  , prRootStage :: StageId
  , prStageOrder :: [StageId]
  -- ^ Parents before children.
  , prItems :: Map ItemId Item
  , prItemOrder :: [ItemId]
  -- ^ The order items were written in.
  , prParadigms :: Map Text ParadigmDef
  , prSources :: Sources
  -- ^ The files the project was loaded from. Rules files are read from
  -- here when building.
  }

data ItemKind = KRoot | KAffix | KDerivative | KCell
  deriving (Eq, Show)

-- | Where a form comes from.
data From
  = Written Text
  -- ^ As written, at the stage.
  | Joined [Piece]
  -- ^ Joined from parts.
  | Taken ItemId
  -- ^ Another item's form at the same point, as it is: a cell continuing
  -- one of the previous paradigm.
  | Loaned StageId ItemId (Maybe RulesRef)
  -- ^ A donor's form at the end of another stage, through the adaptation
  -- rules if given.
  | NoForm
  -- ^ None: the item is lost.
  deriving (Show)

-- | A part of a joined form: an item's form, or a stem as written.
data Piece = Whole ItemId | Stem Text
  deriving (Show)

-- | A source, with what the user called it (for error messages) and what
-- a trace says of it.
data Sourced = Sourced
  { soFrom :: From
  , soKind :: Text
  , soLabel :: Maybe Text
  }
  deriving (Show)

-- | A change to the form entering a stage, before its rules.
data Alter = Alter
  { arChange :: AnalogyChange
  , arModel :: Maybe Text
  }
  deriving (Show)

-- | What happens to an item on entering a stage. The order is fixed: the
-- source gives the form, the alters change it, the stage's rules run, and
-- @psSet@ overrules their output.
data Passage = Passage
  { psSource :: Maybe Sourced
  -- ^ 'Nothing': the form is inherited from the parent stage.
  , psRegular :: Maybe Sourced
  -- ^ The source in the regular run, which has no events and no fates: a
  -- continuation still holds there, since the cell is the same word under
  -- a new paradigm.
  , psSuperseded :: [Text]
  -- ^ What a trace says of the sources that 'psSource' took the place of.
  , psAlter :: [Alter]
  , psSet :: Maybe (Text, Maybe Text)
  -- ^ The stage's output, written by hand, and the reason.
  }
  deriving (Show)

-- | The passages for a list of events and fates. Where several events at
-- one stage give the form, the last does; a fate takes the place of them
-- all. @formed@ is how the item is formed, which a @reform@ joins again.
passages :: ItemId -> From -> [Event] -> Map StageId Fate -> Either Text (Map StageId Passage)
passages i formed events fates =
  Map.fromList <$> traverse (\s -> (s,) <$> passage s) (nub (map evAt events ++ Map.keys fates))
  where
    passage s = do
      let evs = [evKind ev | ev <- events, evAt ev == s]
      sources <- concat <$> traverse source evs
      let lost = [Sourced NoForm "fate" Nothing | Map.member s fates]
          winner = listToMaybe (lost ++ reverse (map fst sources))
          superseded = if null lost then drop 1 (reverse sources) else reverse sources
      pure Passage
        { psSource = winner
        , psRegular = listToMaybe (reverse [so | (so, True) <- sources])
        , psSuperseded = reverse [l | (Sourced {soLabel = Just l}, _) <- superseded]
        , psAlter = [Alter change model | Analogy change model <- evs]
        , psSet = listToMaybe [(form, reason) | Irregular form reason <- evs]
        }
    -- A source, and whether it holds in the regular run.
    source = \case
      Reform -> case formed of
        Joined ps -> Right [(Sourced (Joined ps) "reform" (Just "re-formed"), False)]
        Loaned {} -> Left "a loan source cannot be rebuilt"
        _ -> Left "reform: item has no source to rebuild from"
      Rebuild stem base parts desc ->
        Right [(Sourced (Joined [ case p of PBase -> maybe (Whole base) Stem stem; PAffix a -> Whole a | p <- parts ])
                        "repattern" (Just desc), False)]
      Continue x -> Right [(Sourced (Taken x) "continues" (Just ("continues " <> x)), True)]
      Loan from donor adapt ->
        Right [(Sourced (Loaned from (fromMaybe i donor) adapt) "loan" (Just ("borrowed from " <> from)), False)]
      Analogy {} -> Right []
      Irregular {} -> Right []
      Repattern {} -> Right []

-- | An item's fate at a stage, if it is lost there.
fateAt :: Item -> StageId -> Maybe Fate
fateAt it s = case psSource <$> Map.lookup s (itPassages it) of
  Just (Just Sourced {soFrom = NoForm}) -> Just (maybe Lost ReplacedBy (Map.lookup s (itReplacedBy it)))
  _ -> Nothing

itemFates :: Item -> Map StageId Fate
itemFates it = Map.mapMaybeWithKey (\s _ -> fateAt it s) (itPassages it)

-- | How a source is formed.
sourceFrom :: Source -> From
sourceFrom = \case
  SBase b -> Joined [Whole b]
  SMorph b ps -> Joined [case p of PBase -> Whole b; PAffix a -> Whole a | p <- ps]
  SCell b c -> Joined [Whole (b <> "." <> c)]
  SCompound xs -> Joined (map Whole xs)
  SLoan s x adapt -> Loaned s x adapt

data Item = Item
  { itId :: ItemId
  , itKind :: ItemKind
  , itOwner :: Maybe ItemId
  -- ^ The entry a derivative or cell belongs to.
  , itStage :: StageId
  -- ^ Where the item was formed.
  , itFormed :: From
  -- ^ How it is formed, from the forms at the end of 'itStage'.
  , itBound :: Bool
  -- ^ Not a word on its own: an affix, a bound root or stem.
  , itGloss :: Maybe Gloss
  , itCategory :: Staged Text
  , itNotes :: Maybe (Staged Text)
  , itProperties :: Map Text (Staged Text)
  -- ^ The entry's own; see 'propertiesAt'.
  , itPassages :: Map StageId Passage
  -- ^ What happens to it on entering a stage, where anything does.
  , itReplacedBy :: Map StageId ItemId
  -- ^ Where it is lost to another word.
  , itExpect :: Map StageId Text
  , itCells :: [ItemId]
  , itParadigm :: Staged Text
  -- ^ The paradigm it is formed with, and those it changes to, each from
  -- its stage on; see 'paradigmHistory'.
  , itAllomorphs :: Map StageId [(Maybe Condition, ItemId)]
  -- ^ For an affix: its allomorphs from each stage on, each with its
  -- condition and the internal item that carries its form there.
  , itInternal :: Bool
  -- ^ Joined like any item, but left out of the item order and the build
  -- products: an allomorph, or a stem given to cells.
  , itCite :: Maybe Cite
  -- ^ The entry's own choice of the cell it is cited by.
  }
  deriving (Show)

-- | The internal items that carry an affix's allomorphs.
allomorphItems :: Item -> [ItemId]
allomorphItems it = [i | als <- Map.elems (itAllomorphs it), (_, i) <- als]

loadProject :: FilePath -> IO (Either [Text] Project)
loadProject = loadProjectWith id

-- | Load a project with its files changed first, to try an edit without
-- writing it.
loadProjectWith :: (Sources -> Sources) -> FilePath -> IO (Either [Text] Project)
loadProjectWith change dir = do
  src <- change <$> readSources dir
  case loadSources src of
    Left errs -> pure (Left errs)
    -- A rules file outside the project isn't in the sources yet.
    Right proj -> do
      src' <- readExtra dir [rrFile r | r <- Set.toList (projectRulesRefs proj)] src
      pure (Right proj {prSources = src'})

-- | Load a project from files already in memory.
loadSources :: Sources -> Either [Text] Project
loadSources src = do
  family <- fromMaybe (Left [T.pack (sourcePath src "family.yaml") <> ": not found"])
    (decodeYaml "family.yaml")
  morphology <- fromMaybe (Right (Morphology Map.empty Map.empty)) (decodeYaml "morphology.yaml")
  entries <- concat <$> sequence
    [ fromMaybe [] <$> decodeYaml' f b | (f, b) <- sourceFiles "lexicon" src, isYaml f ]
  assemble src family morphology entries
  where
    isYaml f = any (`T.isSuffixOf` T.pack f) [".yaml", ".yml"]
    decodeYaml f = decodeYaml' f <$> sourceFile f src
    decodeYaml' :: Y.FromJSON a => FilePath -> ByteString -> Either [Text] a
    decodeYaml' f b = case Y.decodeEither' b of
      Left e -> Left [T.pack (sourcePath src f) <> ": " <> T.pack (Y.prettyPrintParseException e)]
      Right a -> Right a

-- | Every rules file the project refers to.
projectRulesRefs :: Project -> Set RulesRef
projectRulesRefs proj = Set.fromList $
  concat [ maybeToList (stRules st) ++ maybeToList (stMorphophonology st) ++ maybeToList (stOrthography st)
         | st <- Map.elems (famStages (prFamily proj)) ]
    ++ [r | it <- Map.elems (prItems proj), Loaned _ _ (Just r) <- itemFroms it]

assemble :: Sources -> Family -> Morphology -> [Entry] -> Either [Text] Project
assemble src family morphology entries = do
  (root, order) <- stageTree (famStages family)
  paradigms <- resolveParadigms (moParadigms morphology)
  let stages = famStages family
      derives = Map.mapMaybe enDerives (moAffixes morphology)
      flat = concatMap (flattenEntry stages root paradigms derives KAffix Nothing [] root)
                       (Map.elems (moAffixes morphology))
          ++ concatMap (flattenEntry stages root paradigms derives KRoot Nothing [] root) entries
      lostErrs = [ "paradigm " <> n <> ": lost at unknown stage " <> s
                 | (n, p) <- Map.toList paradigms, s <- Map.keys (pfLost p), not (Map.member s stages) ]
          ++ [ "paradigm " <> n <> ": becomes " <> q <> " at unknown stage " <> s
             | (n, p) <- Map.toList paradigms, (s, q) <- Map.toList (pfBecomes p), not (Map.member s stages) ]
          ++ [ "paradigm " <> n <> ": becomes " <> q <> " at " <> s <> ", which is not below its stage " <> ps
             | (n, p) <- Map.toList paradigms, Just ps <- [pfStage p], (s, q) <- Map.toList (pfBecomes p)
             , Map.member s stages, not (isAncestorOrSelf stages ps s) || ps == s ]
  unless (null lostErrs) $ Left lostErrs
  items <- sequence flat
  let dupes = Map.keys (Map.filter (> 1) (Map.fromListWith (+) [(itId i, 1 :: Int) | i <- items]))
  unless (null dupes) $ Left ["duplicate id: " <> d | d <- dupes]
  let itemMap = Map.fromList [(itId i, i) | i <- items]
      itemOrder = [itId i | i <- items, not (itInternal i)]
      proj = Project (srcDir src) family root order itemMap itemOrder paradigms src
  validate proj
  pure proj

-- | Find the root stage and a parents-first ordering.
stageTree :: Map StageId Stage -> Either [Text] (StageId, [StageId])
stageTree stages = do
  let roots = Map.keys (Map.filter ((== Nothing) . stParent) stages)
      badParents =
        [ s <> ": unknown parent " <> p
        | (s, st) <- Map.toList stages, Just p <- [stParent st], not (Map.member p stages) ]
  unless (null badParents) $ Left badParents
  root <- case roots of
    [r] -> Right r
    [] -> Left ["no root stage (every stage has a parent)"]
    rs -> Left ["more than one root stage: " <> T.intercalate ", " rs]
  let children p = [s | (s, st) <- Map.toList stages, stParent st == Just p]
      go s = s : concatMap go (children s)
      order = go root
  when (length order /= Map.size stages) $
    Left ["stage tree has a cycle among: "
          <> T.intercalate ", " (Map.keys stages `minus` order)]
  pure (root, order)
  where
    minus xs ys = filter (`notElem` ys) xs

flattenEntry
  :: Map StageId Stage -> StageId -> Map Text ParadigmDef -> Map ItemId Text
  -> ItemKind -> Maybe ItemId -> [CatShift] -> StageId -> Entry -> [Either [Text] Item]
flattenEntry stages root paradigms derives kind owner ownerCat defStage e =
  self : allomorphs ++ stems ++ cells ++ derivs
  where
    eid = enId e
    stage = fromMaybe defStage (enStage e)
    -- Without a category of its own, a derivative takes the one its
    -- affixes derive (the last that says, as the outermost suffix decides
    -- in most languages), or else the one its parent has where it is formed.
    category
      | not (null (enCategory e)) = enCategory e
      | Just t <- derived = [CatShift stage t]
      | otherwise = [CatShift stage t | Just t <- [categoryIn stages ownerCat stage]]
    derived = case enSource e of
      Just (SMorph _ parts) -> listToMaybe (reverse [t | PAffix a <- parts, Just t <- [Map.lookup a derives]])
      _ -> Nothing
    err msg = Left [eid <> ": " <> msg]

    self = do
      formed <- case (enForm e, enSource e) of
        (Just f, Nothing) -> Right (Written f)
        (Nothing, Just s) -> Right (sourceFrom s)
        (Nothing, Nothing) -> err "needs either `form` or `source`"
        (Just _, Just _) -> err "has both `form` and `source`"
      steps <- either err Right (passages eid formed (concatMap restem ownEvents) (enFate e))
      forM_ [ev | ev <- events, evCell ev /= Nothing] $ \ev -> unless (cellOf ev `elem` cellNames) $
        err ("event targets unknown cell " <> cellOf ev)
      when (T.any (== '~') eid) $ err "ids may not contain ~ (it is reserved for variants and internal items)"
      unless (Map.null (enAllomorphs e) || (kind == KAffix && owner == Nothing)) $
        err "only affixes can have allomorphs"
      forM_ (Map.toList (enAllomorphs e)) $ \(s, als) -> do
        let at = "allomorphs at " <> s
            conds = map alCondition als
        unless (Map.member s stages) $ err (at <> ": unknown stage")
        unless (isAncestorOrSelf stages stage s) $
          err (at <> ": " <> s <> " is not at or below " <> stage <> ", where the affix is formed")
        when (null als) $ err (at <> ": the list is empty")
        when (any (== Nothing) (drop 1 (reverse conds))) $
          err (at <> ": only the last may have no condition (the elsewhere case)")
        when (any isAfter conds && any isBefore conds) $
          err (at <> ": `after` and `before` may not be mixed in one list")
      forM_ (citeCells (enCite e)) $ \c -> unless (c `elem` cellNames) $
        err ("cite names unknown cell " <> c)
      forM_ (maybe [] stagedStages (enCite e)) $ \s -> unless (Map.member s stages) $
        err ("cite at unknown stage " <> s)
      when (kind /= KAffix && isJust (enDerives e)) $
        err "only an affix derives a category; give the entry its own `category`"
      pure Item
        { itId = eid
        , itKind = kind
        , itOwner = owner
        , itStage = stage
        , itFormed = formed
        , itBound = fromMaybe (kind == KAffix) (enBound e)
        , itGloss = enGloss e
        , itCategory = Since [(csAt c, csIs c) | c <- category]
        , itNotes = enNotes e
        , itProperties = enProperties e
        , itPassages = steps
        , itReplacedBy = replacedBy (enFate e)
        , itExpect = Map.mapMaybe exForm (enExpect e)
        , itCells = [eid <> "." <> c | c <- cellNames]
        , itParadigm = case (enParadigm e, [(evAt ev, p) | ev@Event {evKind = Repattern p _} <- events]) of
            (Just p, []) -> Always p
            (Just p, changes) -> Since ((stage, p) : changes)
            (Nothing, changes) -> Since changes
        , itAllomorphs = Map.mapWithKey (\s als -> [(alCondition a, allomorphId s n) | (n, a) <- numbered als])
                                        (enAllomorphs e)
        , itInternal = False
        , itCite = enCite e
        }

    isAfter = \case Just (After _) -> True; _ -> False
    isBefore = \case Just (Before _) -> True; _ -> False

    -- Each allomorph is an item formed at its stage from its written form,
    -- so that it evolves like any affix. It goes where the affix goes.
    numbered = zip [1 :: Int ..]
    allomorphId s n = eid <> "~" <> s <> "~" <> T.pack (show n)
    allomorphs =
      [ Right Item
          { itId = allomorphId s n
          , itKind = KAffix
          , itOwner = Just eid
          , itStage = s
          , itFormed = Written (alForm a)
          , itBound = True
          , itGloss = Nothing
          , itCategory = Since []
          , itNotes = Nothing
          , itProperties = Map.empty
          , itPassages = lostOnly (enFate e)
          , itReplacedBy = replacedBy (enFate e)
          , itExpect = Map.empty
          , itCells = []
          , itParadigm = Since []
          , itAllomorphs = Map.empty
          , itInternal = True
          , itCite = Nothing
          }
      | (s, als) <- Map.toList (enAllomorphs e), (n, a) <- numbered als ]

    -- Each stem written on a cell is an item of its own, formed with the
    -- paradigm's cells and used as their base, so that it evolves like a
    -- bound root. Cells with the same stem share it. Cells joined later
    -- (`at:`) take theirs as written instead, as a repattern stem.
    stemTexts = nub [t | (_, ov) <- enCells e, coAt ov == Nothing, Just t <- [coStem ov]]
    stemId t = eid <> "~stem~" <> T.pack (show (maybe 0 (+ 1) (elemIndex t stemTexts)))
    stems =
      [ Right Item
          { itId = stemId t
          , itKind = KRoot
          , itOwner = Just eid
          , itStage = either (const stage) id paradigmStage
          , itFormed = Written t
          , itBound = True
          , itGloss = Nothing
          , itCategory = Since []
          , itNotes = Nothing
          , itProperties = Map.empty
          , itPassages = lostOnly (enFate e)
          , itReplacedBy = replacedBy (enFate e)
          , itExpect = Map.empty
          , itCells = []
          , itParadigm = Since []
          , itAllomorphs = Map.empty
          , itInternal = True
          , itCite = Nothing
          }
      | t <- stemTexts ]
    cellBase ov = coBase ov <|> (stemId <$> coStem ov)

    -- The events of its paradigm, and of any it changes to, come first,
    -- except on cells the entry doesn't have.
    paradigmEvents = [ ev | ev <- concatMap pfEvents (toList paradigm ++ repatternParadigms)
                          , maybe True (`elem` cellNames) (evCell ev) ]
    (cellEvents, ownEvents) = partitionBy (\ev -> evCell ev /= Nothing) (paradigmEvents ++ events)
    cellOf ev = fromMaybe "" (evCell ev)

    -- The entry's events, with a repattern for each stage where the
    -- paradigm in force `becomes` another: its own, or one it repatterns
    -- to, and then the one that becomes, in turn, below where each comes
    -- into force. A repattern of the entry's own takes over from there.
    events = enEvents e ++
      [ Event s Nothing (Repattern q Nothing)
      | (s, q) <- nub [ (s, q) | (s, q, from) <- maybe [] (becomes Nothing) (enParadigm e)
                                   ++ concat [becomes (Just r) q | (r, q) <- ownRepatterns]
                               , not (overridden s from) ] ]
    ownRepatterns = [(evAt ev, q) | ev@Event {evKind = Repattern q _} <- enEvents e]
    becomes from pname = case Map.lookup pname paradigms of
      Just p -> concat
        [ (s, q, from) : becomes (Just s) q
        | (s, q) <- Map.toList (pfBecomes p), maybe True (`strictlyAbove` s) from ]
      Nothing -> []
    overridden s from =
      or [isAncestorOrSelf stages r s && maybe True (`strictlyAbove` r) from | (r, _) <- ownRepatterns]
    strictlyAbove a s = a /= s && isAncestorOrSelf stages a s

    paradigm = enParadigm e >>= (`Map.lookup` paradigms)

    -- A paradigm's cells with this entry's changes: name, base, template.
    -- Cells with a stage of their own (`at:`) are not part of any paradigm.
    -- A cell the entry adds by `continues` (a variant, say) is only added
    -- to a paradigm it changes to; a change to a cell of one of its
    -- paradigms adds nothing to the others.
    cellsOf target p = foldl' change [(c, (eid, ps)) | (c, ps) <- pcells]
      [ (c, ov) | (c, ov) <- enCells e, coAt ov == Nothing
      , c `elem` map fst pcells
          || if target then coContinues ov /= Nothing || c `notElem` anyParadigmCells
             else coContinues ov == Nothing ]
      where pcells = maybe [] pfCells p
    anyParadigmCells = [c | p <- toList paradigm ++ repatternParadigms, (c, _) <- pfCells p]
    -- The entry takes its paradigm as it is where the cells are formed:
    -- without the cells it lost there or above.
    entryCells = [ cell | cell@(c, _) <- cellsOf False paradigm
                 , not (or [lostAtOrAbove s p c | Right s <- [paradigmStage], Just p <- [paradigm]]) ]
    change acc (c, ov) = case lookup c acc of
      Just (b, ps) ->
        [(k, if k == c then (fromMaybe b (cellBase ov), fromMaybe ps (coMorph ov)) else v) | (k, v) <- acc]
      Nothing -> acc ++ [(c, (fromMaybe eid (cellBase ov), fromMaybe [PBase] (coMorph ov)))]

    -- `at:` cells: the entry's own, then those of its paradigm and of any it
    -- changes to, except where the entry re-forms the same cell at the
    -- same stage itself.
    -- (A continuation for one stage's change is not a re-forming.)
    entryAts = [(c, s) | (c, ov) <- enCells e, Just s <- [coAt ov], coContinues ov == Nothing]
    atCells = [(c, ov) | (c, ov) <- enCells e, Just _ <- [coAt ov], coContinues ov == Nothing] ++
      [ (c, CellOverride Nothing Nothing (Just ps) (Just s) Nothing)
      | (c, s, ps) <- nub [a | p <- toList paradigm ++ repatternParadigms, a@(c', s', _) <- pfAt p
                             , not (lostAtOrAbove s' p c')]
      , (c, s) `notElem` entryAts ]

    -- Cells joined later than the paradigm: those that a repattern's
    -- paradigm has and the entry's own lacks, and those given `at:`,
    -- unless the paradigm has them. Each is joined at the stages nearest
    -- the root where it is given, one on each line of descent (the others
    -- re-form it), from the forms entering them; the first of those gives
    -- its source. None is joined where the entry itself is lost or
    -- replaced.
    later =
      [ (c, bp, births)
      | c <- nub [c | (c, _, _) <- joins]
      , let given = nub [s | (c', _, s) <- joins, c' == c]
            births = [s | s <- given, not (any (`strictlyAbove` s) given)]
      , bp : _ <- [[bp | (c', bp, s) <- joins, c' == c, s `elem` births]] ]
    joins = filter (\(_, _, s) -> alive s)
      ( [ (c, (b, ps), s) | (s, _, _, new) <- repatterns, (c, (b, ps)) <- new, c `notElem` map fst entryCells ]
          ++ sortOn (\(_, _, s) -> length (ancestorsOrSelf stages s))
             [ (c, (fromMaybe eid (coBase ov), fromMaybe [PBase] (coMorph ov)), s)
             | (c, ov) <- atCells, Just s <- [coAt ov], c `notElem` map fst entryCells ] )
    -- Is the entry itself still there (not lost or replaced) at a stage?
    -- No change there brings a cell back.
    alive s = not (any (\f -> isAncestorOrSelf stages f s) (Map.keys (enFate e)))
    joinedAt c = concat [ss | (c', _, ss) <- later, c' == c]
    -- `at:` on a cell that the paradigm, or one the entry changes to, has
    -- re-forms it there, and so does any but the first on a cell joined
    -- later.
    paradigmCells = map fst entryCells ++ [c | (_, _, _, new) <- repatterns, (c, _) <- new]
    reformedAt c =
      [ Event s Nothing (Rebuild (coStem ov) (fromMaybe eid (coBase ov)) (fromMaybe [PBase] (coMorph ov)) ("re-formed at " <> s))
      | (c', ov) <- atCells, c' == c, Just s <- [coAt ov]
      , c `elem` paradigmCells || s `notElem` joinedAt c ]
    fst3 (a, _, _) = a
    cellNames = map fst entryCells ++ map fst3 later

    cells = case (enParadigm e, paradigm) of
      (Just pname, Nothing) -> [err ("unknown paradigm " <> pname)]
      _ -> repatternErrs ++ continuesErrs ++ [ err ("variant " <> c <> " has no main cell " <> m)
           | c <- cellNames, (m, Just _) <- [splitVariant c], m `notElem` cellNames ]
           ++ [ err ("cell " <> c <> " is joined at unknown stage " <> s)
              | (c, _, ss) <- later, s <- ss, not (Map.member s stages) ]
           ++ map (mkCell []) entryCells
           ++ [mkCell ss (c, bp) | (c, bp, ss) <- later, all (`Map.member` stages) ss]

    -- Where the paradigm's cells are formed.
    paradigmStage
      | isAncestorOrSelf stages pstage stage = Right stage
      | isAncestorOrSelf stages stage pstage = Right pstage
      | otherwise = err ("formed at " <> stage <> ", which is not on a line with paradigm stage " <> pstage)
      where pstage = fromMaybe root (paradigm >>= pfStage)
    atStem c s = listToMaybe [t | (c', ov) <- atCells, c' == c, coAt ov == Just s, Just t <- [coStem ov]]

    -- A cell, formed with the paradigm, or else joined later at each of
    -- the stages given (`born`).
    mkCell born (c, (base, parts)) = do
      forM_ born $ \s -> unless (isAncestorOrSelf stages stage s) $
        err ("cell " <> c <> " is joined at " <> s <> ", which is not below " <> stage <> ", where the entry is formed")
      cstage <- case born of
        s : _ -> Right s
        [] -> paradigmStage
      -- A cell joined later than the paradigm enters each stage by a
      -- rebuild, unless that is the root stage, where it is simply formed.
      let given = [s' | (s', _, _, new) <- repatterns, Just _ <- [lookup c new]]
          birth =
            [ Event s Nothing (Rebuild (atStem c s) base parts ("joined at " <> s))
            | s <- born, Just _ <- [Map.lookup s stages >>= stParent], s `notElem` given ]
          -- Nothing about stages above where the cell is joined.
          applies s = null born || any (\b -> isAncestorOrSelf stages b s) born
      -- Where a change of paradigm gives the cell, it can be re-formed
      -- there too, after it is given.
      forM_ (reformedAt c) $ \ev -> unless (applies (evAt ev) && (evAt ev `notElem` born || evAt ev `elem` given)) $
        err ("cell " <> c <> " is re-formed at " <> evAt ev <> ", which is not below "
             <> (if null born then cstage else T.intercalate " or " born) <> ", where it is joined")
      let formed = sourceFrom (SMorph base parts)
          fates = Map.filterWithKey (\s _ -> applies s && s `notElem` born) $ Map.unions
            [ enFate e
            , Map.fromList [(s, Lost) | (s, _, _, new) <- repatterns, Nothing <- [lookup c new]]
            -- A paradigm loses cells only where it is in force.
            , Map.fromList [ (s, Lost) | (pname, p) <- namedParadigms
                           , (s, pats) <- Map.toList (pfLost p), inForce s == Just pname
                           , any (`lostBy` c) pats ]
            ]
      steps <- either (\m -> err ("cell " <> c <> ": " <> m)) Right $ passages (eid <> "." <> c) formed
        ( birth ++ filter (alive . evAt) (
            [ case continuesIn s pname c of
                Just src -> Event s Nothing (Continue (eid <> "." <> src))
                Nothing -> Event s Nothing (Rebuild (if b == eid then stem else Nothing) b ps ("repatterned as " <> pname))
            | (s, pname, stem, new) <- repatterns, applies s, Just (b, ps) <- [lookup c new] ]
              ++ reformedAt c
              -- An analogy without `cell:` reaches every cell, after the
              -- cell's re-formings and before its own events.
              ++ [ev | ev@Event {evKind = Analogy {}} <- ownEvents, applies (evAt ev)]
              ++ [ev | ev <- cellEvents, evCell ev == Just c] ) )
        fates
      pure Item
        { itId = eid <> "." <> c
        , itKind = KCell
        , itOwner = Just eid
        , itStage = cstage
        , itFormed = formed
        , itBound = False
        , itGloss = Nothing
        , itCategory = Since [(csAt k, csIs k) | k <- category]
        , itNotes = Nothing
        , itProperties = Map.empty
        , itPassages = steps
        , itReplacedBy = replacedBy fates
        , itExpect = Map.mapMaybe (Map.lookup c . exCells) (enExpect e)
        , itCells = []
        , itParadigm = Since []
        , itAllomorphs = Map.empty
        , itInternal = False
        , itCite = Nothing
        }

    -- Each repattern: its stage, the new paradigm, the new stem, and the
    -- cells it gives. Nearest the root first, so that a cell two
    -- repatterns add is joined at the earlier one (a paradigm's `becomes`
    -- comes after the entry's own events in `events`). The entry takes the
    -- new paradigm as it is at that stage, so the cells it has lost there
    -- or above are not given, and are lost there.
    repatterns = sortOn (\(s, _, _, _) -> length (ancestorsOrSelf stages s))
      [ (r, pname, stem, [cell | cell@(c, _) <- cellsOf True (Just p), not (lostAtOrAbove r p c)])
      | Event {evAt = r, evKind = Repattern pname stem} <- events
      , Just p <- [Map.lookup pname paradigms] ]
    -- Has the paradigm lost the cell at this stage or above?
    lostAtOrAbove r p c = or
      [ any (`lostBy` c) pats | (s, pats) <- Map.toList (pfLost p), isAncestorOrSelf stages s r ]
    repatternParadigms =
      [p | Event {evKind = Repattern pname _} <- events, Just p <- [Map.lookup pname paradigms]]
    -- The cell of the previous paradigm that a cell continues where the
    -- entry changes to this one at a stage: the entry's own choice for
    -- that stage, or for every stage, or else the paradigm's.
    continuesIn s pname c =
      listToMaybe [src | (c', ov) <- enCells e, c' == c, coAt ov == Just s, Just src <- [coContinues ov]]
        <|> listToMaybe [src | (c', ov) <- enCells e, c' == c, coAt ov == Nothing, Just src <- [coContinues ov]]
        <|> (lookup c . pfContinues =<< Map.lookup pname paradigms)
    continuesErrs =
      [ err ("cell " <> c <> " continues " <> src <> ", which " <> eid <> " does not have")
      | (s, pname, _, new) <- repatterns, (c, _) <- new
      , Just src <- [continuesIn s pname c], src `notElem` cellNames ]
        ++ [ err ("cell " <> c <> " continues " <> src <> " at " <> s
                  <> ", but the entry doesn't change there to a paradigm with " <> c)
           | (c, ov) <- enCells e, Just s <- [coAt ov], Just src <- [coContinues ov]
           , null [() | (s', _, _, new) <- repatterns, s' == s, Just _ <- [lookup c new]] ]
    namedParadigms =
      [ (pname, p) | pname <- toList (enParadigm e) ++ [q | Event {evKind = Repattern q _} <- events]
      , Just p <- [Map.lookup pname paradigms] ]
    -- The paradigm in force at a stage: the one given by the nearest
    -- repattern on the path back to the root, or the entry's own.
    -- (The last, if the entry has two at one stage, as in 'paradigmAt'.)
    inForce s = listToMaybe [q | d <- ancestorsOrSelf stages s, (r, q, _, _) <- reverse repatterns, r == d]
      <|> enParadigm e
    repatternErrs = concat
      [ [ err ("repattern at " <> evAt ev <> ": unknown paradigm " <> pname)
        | Nothing <- [Map.lookup pname paradigms] ]
          ++ [ err ("repattern at " <> evAt ev <> " applies to every cell; it cannot have `cell:`")
             | Just _ <- [evCell ev] ]
      | ev@Event {evKind = Repattern pname _} <- events ]
    -- On the entry itself, a repattern with a stem replaces its form.
    restem ev = case evKind ev of
      Repattern pname (Just stem) -> [ev {evKind = Rebuild (Just stem) eid [PBase] ("repatterned as " <> pname)}]
      Repattern {} -> []
      _ -> [ev]

    replacedBy fates = Map.fromList [(s, x) | (s, ReplacedBy x) <- Map.toList fates]
    lostOnly fates = Map.map (const (Passage (Just (Sourced NoForm "fate" Nothing)) Nothing [] [] Nothing)) fates

    derivs = concatMap (flattenEntry stages root paradigms derives KDerivative (Just eid) category stage) (enDerivatives e)

partitionBy :: (a -> Bool) -> [a] -> ([a], [a])
partitionBy p xs = (filter p xs, filter (not . p) xs)

ancestorsOrSelf :: Map StageId Stage -> StageId -> [StageId]
ancestorsOrSelf stages s = s : maybe [] (ancestorsOrSelf stages) (Map.lookup s stages >>= stParent)

-- | @isAncestorOrSelf stages a b@: is @a@ on the path from the root to @b@?
isAncestorOrSelf :: Map StageId Stage -> StageId -> StageId -> Bool
isAncestorOrSelf stages a b = a `elem` ancestorsOrSelf stages b

-- | Items an item is built from.
itemDeps :: Item -> [ItemId]
itemDeps = fromDeps . itFormed

-- | The items a source takes forms from.
fromDeps :: From -> [ItemId]
fromDeps = \case
  Written _ -> []
  Joined ps -> [x | Whole x <- ps]
  Taken x -> [x]
  Loaned _ x _ -> [x]
  NoForm -> []

-- | Every source of an item: how it is formed, and what it takes on
-- entering a stage, in either run.
itemFroms :: Item -> [From]
itemFroms it = itFormed it :
  [soFrom so | ps <- Map.elems (itPassages it), so <- toList (psSource ps) ++ toList (psRegular ps)]

validate :: Project -> Either [Text] ()
validate Project {..} = do
  let stages = famStages prFamily
      items = Map.elems prItems
      knownStage s = Map.member s stages
      stageRefs it =
        [itStage it]
          ++ Map.keys (itPassages it)
          ++ [s | Loaned s _ _ <- itemFroms it]
          ++ Map.keys (itExpect it)
          ++ stagedStages (itCategory it)
          ++ maybe [] stagedStages (itGloss it)
          ++ maybe [] stagedStages (itNotes it)
          ++ concatMap stagedStages (Map.elems (itProperties it))
      itemRefs it =
        itemDeps it
          ++ [x | Loaned _ x _ <- itemFroms it]
          ++ Map.elems (itReplacedBy it)
      errs =
        [ itId it <> ": unknown stage " <> s | it <- items, s <- stageRefs it, not (knownStage s) ]
          ++ [ itId it <> ": unknown item " <> x | it <- items, x <- itemRefs it, not (Map.member x prItems) ]
  unless (null errs) $ Left errs
  -- Items must be built from things that exist where they are formed.
  let lineErrs =
        [ itId it <> ": formed at " <> itStage it <> " from " <> d
            <> ", which is only formed at " <> itStage dep
        | it <- items, Joined _ <- [itFormed it]
        , d <- itemDeps it, Just dep <- [Map.lookup d prItems]
        , not (isAncestorOrSelf stages (itStage dep) (itStage it)) ]
  unless (null lineErrs) $ Left lineErrs
  -- No item may be built from itself.
  let cyclic = mapMaybe (\it -> if reaches (itId it) Set.empty (itemDeps it) then Just (itId it) else Nothing) items
      reaches _ _ [] = False
      reaches target seen (x : xs)
        | x == target = True
        | Set.member x seen = reaches target seen xs
        | otherwise = reaches target (Set.insert x seen)
            (maybe [] itemDeps (Map.lookup x prItems) ++ xs)
  unless (null cyclic) $ Left ["item is built from itself: " <> c | c <- cyclic]

-- | The category in force at a stage: the tag set at the nearest stage
-- on the path back to the root (the last one written, if several share a
-- stage).
categoryIn :: Map StageId Stage -> [CatShift] -> StageId -> Maybe Text
categoryIn stages cats s = stagedIn (Since [(csAt c, csIs c) | c <- cats]) (ancestorsOrSelf stages s)

------------------------------------------------------------------------
-- Paradigms

-- | A paradigm with @extends@ resolved and its dimensions expanded.
data ParadigmDef = ParadigmDef
  { pfStage :: Maybe StageId
  , pfDimensions :: [Dimension]
  , pfCells :: [(Text, [Part])]
  -- ^ The cells formed with the paradigm.
  , pfAt :: [(Text, StageId, [Part])]
  -- ^ Cells re-formed at a later stage, or joined there if they are not
  -- in 'pfCells': the cell, the stage and the template.
  , pfContinues :: [(Text, Text)]
  -- ^ Cells that continue a cell of the previous paradigm, where an entry
  -- changes to this one.
  , pfLost :: Map StageId [Text]
  , pfBecomes :: Map StageId Text
  , pfCite :: Maybe Cite
  , pfEvents :: [Event]
  , pfProperties :: Map Text Text
  }

resolveParadigms :: Map Text Paradigm -> Either [Text] (Map Text ParadigmDef)
resolveParadigms raw = case [e | Left e <- Map.elems resolved] of
  [] -> Right (Map.mapMaybe (either (const Nothing) Just) resolved)
  errs -> Left errs
  where
    resolved = Map.mapWithKey
      (\n _ -> either (Left . (("paradigm " <> n <> ": ") <>)) Right (expand =<< inherit [n] n)) raw

    -- The paradigm with everything it inherits merged in.
    inherit seen n = do
      p <- maybe (Left ("unknown paradigm " <> n)) Right (Map.lookup n raw)
      checkUnique "dimension" (map dmName (pdDimensions p))
      forM_ (pdDimensions p) $ \d -> checkUnique ("member of " <> dmName d) (map fst (dmMembers d))
      checkUnique "cell" (map fst (pdCells p))
      case pdExtends p of
        Nothing -> Right p
        Just parent
          | parent `elem` seen ->
              Left ("extends forms a cycle: " <> T.intercalate " > " (reverse (parent : seen)))
          | otherwise -> do
              b <- inherit (parent : seen) parent
              Right Paradigm
                { pdStage = pdStage p <|> pdStage b
                , pdExtends = Nothing
                , pdDimensions = mergeDims (pdDimensions b) (pdDimensions p)
                , pdTemplate = pdTemplate p <|> pdTemplate b
                , pdCells = override (pdCells b) (pdCells p)
                , pdExclude = pdExclude b ++ pdExclude p
                , pdLost = Map.unionWith (++) (pdLost b) (pdLost p)
                -- Not inherited: a paradigm that extends the one it
                -- replaces would otherwise become itself.
                , pdBecomes = pdBecomes p
                , pdCite = pdCite p <|> pdCite b
                , pdEvents = pdEvents b ++ pdEvents p
                , pdProperties = Map.union (pdProperties p) (pdProperties b)
                }

    checkUnique what xs = case nub [x | x <- xs, length (filter (== x) xs) > 1] of
      [] -> Right ()
      ds -> Left ("duplicate " <> what <> ": " <> T.intercalate ", " ds)

    -- A dimension of the same name merges its members into the inherited
    -- one; a new dimension is added after the inherited ones.
    mergeDims = foldl' $ \acc d ->
      if dmName d `elem` map dmName acc
        then [ if dmName a == dmName d then a {dmMembers = override (dmMembers a) (dmMembers d)} else a
             | a <- acc ]
        else acc ++ [d]

    expand p = do
      let dims = pdDimensions p
          names = map dmName dims
      slots <- case pdTemplate p of
        Nothing -> Right ("~" : names)
        Just _ | null dims -> Left "has a template but no dimensions"
        Just t -> Right (if "~" `elem` t then t else "~" : t)
      when (length (filter (== "~") slots) > 1) $ Left "a template may contain only one ~"
      forM_ names $ \d -> unless (length (filter (== d) slots) == 1) $
        Left ("dimension " <> d <> " must appear exactly once in the template")
      forM_ dims $ \d -> forM_ (map fst (dmMembers d)) $ \m -> case splitVariant m of
        (main, Just _) | main `notElem` map fst (dmMembers d) ->
          Left ("variant " <> m <> " of " <> dmName d <> " has no main member " <> main)
        _ -> Right ()
      -- The first dimension varies slowest: SG.DIR, SG.GEN, PL.DIR, ...
      -- Variant members name variant cells: NPST~archaic gives 1S.NPST~archaic.
      let cellName combo =
            T.intercalate "." [fst (splitVariant m) | (m, _) <- combo]
              <> T.concat ["~" <> l | (m, _) <- combo, (_, Just l) <- [splitVariant m]]
          combined =
            [ (cellName combo, CellDef (Just (concatMap (slot (zip names combo)) slots)) [] Nothing)
            | not (null dims), combo <- mapM dmMembers dims ]
          slot chosen s
            | s == "~" = [PBase]
            | Just (_, affs) <- lookup s chosen = map PAffix affs
            | otherwise = [PAffix s]
          cells = override combined (pdCells p)
          unknown = [c | c <- pdExclude p, c `notElem` map fst cells]
      unless (null unknown) $ Left ("exclude names unknown cells: " <> T.intercalate ", " unknown)
      let kept = [c | c@(n, _) <- cells, n `notElem` pdExclude p]
      when (null kept) $ Left "has no cells"
      forM_ kept $ \(c, _) -> case splitVariant c of
        (main, Just _) | main `notElem` map fst kept -> Left ("variant " <> c <> " has no main cell " <> main)
        _ -> Right ()
      let unmatched = [pat | pats <- Map.elems (pdLost p), pat <- pats, not (any (lostBy pat . fst) kept)]
      unless (null unmatched) $ Left ("lost names no cells: " <> T.intercalate ", " unmatched)
      let unknownTargets = [q | q <- Map.elems (pdBecomes p), not (Map.member q raw)]
      unless (null unknownTargets) $ Left ("becomes unknown paradigm: " <> T.intercalate ", " unknownTargets)
      let uncited = [c | c <- citeCells (pdCite p), c `notElem` map fst kept]
      unless (null uncited) $ Left ("cite names unknown cells: " <> T.intercalate ", " uncited)
      Right ParadigmDef
        { pfStage = pdStage p
        , pfDimensions = dims
        -- A continuing cell without a template is the bare base, where
        -- an entry is formed with the paradigm.
        , pfCells = [ (c, fromMaybe [PBase] ps) | (c, CellDef ps _ cont) <- kept
                    , isJust ps || isJust cont ]
        , pfAt = [(c, s, ps) | (c, CellDef _ ats _) <- kept, (s, ps) <- ats]
        , pfContinues = [(c, src) | (c, CellDef _ _ (Just src)) <- kept]
        , pfLost = pdLost p
        , pfBecomes = pdBecomes p
        , pfCite = pdCite p
        , pfEvents = pdEvents p
        , pfProperties = pdProperties p
        }

-- | Does a @lost@ pattern cover this cell? A cell's variants go with it.
lostBy :: Text -> Text -> Bool
lostBy pat c = globMatch pat c || globMatch pat (fst (splitVariant c))

-- | Replace entries by name, keeping their position; add new ones at the end.
override :: [(Text, a)] -> [(Text, a)] -> [(Text, a)]
override = foldl' $ \acc (k, v) ->
  if k `elem` map fst acc
    then [(k', if k' == k then v else v') | (k', v') <- acc]
    else acc ++ [(k, v)]

-- | The cells a citation names.
citeCells :: Maybe Cite -> [Text]
citeCells = \case
  Just (Always (Just c)) -> [c]
  Just (Since cs) -> [c | (_, Just c) <- cs]
  _ -> []

-- | The paradigm in force for an entry at a stage: the one given by the
-- nearest repattern on the path back to the root, or the one it is formed
-- with.
paradigmAt :: Project -> Item -> StageId -> Maybe Text
paradigmAt proj it s = stagedIn (itParadigm it) (ancestorsOrSelf (famStages (prFamily proj)) s)

-- | The paradigm an entry is formed with, and the stages where it changes
-- to another, in the order given.
paradigmHistory :: Item -> (Maybe Text, [(StageId, Text)])
paradigmHistory it = case itParadigm it of
  Always p -> (Just p, [])
  Since ((s, p) : changes) | s == itStage it -> (Just p, changes)
  Since changes -> (Nothing, changes)

-- | The gloss in force at a stage: the one given at the nearest stage on
-- the path back to the root.
glossAt :: Project -> Item -> StageId -> Maybe Text
glossAt proj it s = itGloss it >>= (`stagedIn` ancestorsOrSelf (famStages (prFamily proj)) s)

-- | The properties in force at a stage, such as gender. Each is the one
-- declared nearest on the path back to the root: by the entry itself, or
-- by a paradigm where it comes into force for the entry (where the entry
-- is formed, or changes to it), the entry's own first at the same stage.
-- An entry's property without stages is in force everywhere.
propertiesAt :: Project -> Item -> StageId -> Map Text Text
propertiesAt proj it s = Map.fromList [(p, v) | p <- names, Just v <- [at p]]
  where
    (formedWith, changes) = paradigmHistory it
    -- Of two changes at one stage only the last comes into force, as in
    -- 'paradigmAt'.
    paradigmsAt d = take 1 (reverse [q | (r, q) <- changes, r == d]) ++ [q | d == itStage it, Just q <- [formedWith]]
    defs q = maybe Map.empty pfProperties (Map.lookup q (prParadigms proj))
    names = nub (Map.keys (itProperties it)
      ++ concatMap (Map.keys . defs) (toList formedWith ++ map snd changes))
    at p = case Map.lookup p (itProperties it) of
      Just (Always v) -> Just v
      own -> listToMaybe
        [ v | d <- ancestorsOrSelf (famStages (prFamily proj)) s
        , v <- reverse [v | Just (Since vs) <- [own], (d', v) <- vs, d' == d]
                 ++ [v | q <- paradigmsAt d, Just v <- [Map.lookup p (defs q)]] ]

-- | The item an entry is cited by at a stage, as a headword: the cell its
-- own @cite@ names, or else the one the paradigm in force there names, or
-- else its first cell. An entry without cells, or cited by its bare form,
-- is cited by itself.
citedAt :: Project -> Item -> StageId -> ItemId
citedAt proj it s = case itCells it of
  [] -> itId it
  first : _ -> maybe first (maybe (itId it) (\c -> itId it <> "." <> c)) (fromEntry <|> fromParadigm)
  where
    path = ancestorsOrSelf (famStages (prFamily proj)) s
    fromEntry = itCite it >>= (`stagedIn` path)
    fromParadigm = paradigmAt proj it s >>= (`Map.lookup` prParadigms proj) >>= pfCite >>= (`stagedIn` path)
