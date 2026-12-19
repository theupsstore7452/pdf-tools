module State exposing (tests)

import Api.Generated as A
import Da.Dropdown as Dropdown
import Dict
import Expect
import Failure exposing (Failure(..))
import Imposition as I
import Job
import Json.Decode as D
import Json.Encode as E
import Main
import Model exposing (..)
import Organizer as O
import Preview
import RustWire
import Test exposing (..)
import Test.Html.Event as Event
import Test.Html.Query as Query
import Test.Html.Selector as Selector
import Validation as V
import View


initial : Model
initial =
    Tuple.first (Main.init "light")


step : Msg -> Model -> Model
step msg =
    Main.update msg >> Tuple.first


layout : Maybe A.LayoutResult
layout =
    RustWire.cases |> List.filter (\( name, _ ) -> name == "LayoutResult") |> List.head |> Maybe.andThen (Tuple.second >> D.decodeString A.layoutResultDecoder >> Result.toMaybe)


source : Maybe A.PreparedSourceResponse
source =
    RustWire.cases |> List.filter (\( name, _ ) -> name == "PreparedSourceResponse") |> List.head |> Maybe.andThen (Tuple.second >> D.decodeString A.preparedSourceResponseDecoder >> Result.toMaybe)


{-| 72 × 48 in artwork: larger than every sheet.
-}
oversized : Maybe A.PreparedSourceResponse
oversized =
    source
        |> Maybe.map
            (\prepared ->
                let
                    analysis =
                        prepared.analysis
                in
                { prepared | analysis = { analysis | sourcePdfSize = { width = 72, height = 48 }, trimBox = Nothing, suggestedFinishedCutSize = Nothing } }
            )


{-| Run the debounced layout that the last edit scheduled.
-}
laidOut : Model -> Model
laidOut m =
    step (LayoutDue m.revision) m


impose : A.PreparedSourceResponse -> Model
impose prepared =
    step (Prepared 0 (Ok prepared)) { initial | operation = Impose } |> laidOut


tests : Test
tests =
    describe "Validation and workspace transitions"
        [ test "Closing the organizer restores a retained layout after a failed replacement"
            (\_ ->
                let
                    before =
                        { initial | operation = Impose, source = source, layout = layout, layoutReady = False, pageOrganizer = True, error = "Could not replace artwork." }

                    after =
                        step ClosePages before
                in
                Expect.equal ( False, before.revision + 1, ( "", before.source ) ) ( after.pageOrganizer, after.revision, ( after.error, after.source ) )
            )
        , test "Typed oversized dimensions are kept exactly and explained, never fitted"
            (\_ ->
                let
                    typed =
                        { initial | operation = Impose, source = source }
                            |> step (Field "finished-width" "72")
                            |> laidOut
                            |> step (Field "finished-height" "48")
                            |> laidOut

                    rejected =
                        step (LaidOut typed.revision (Err (Rejected 400 "finished cut size and selected bleed do not fit the parent sheet without clipping"))) typed
                in
                Expect.all
                    [ \_ -> Expect.equal { width = 72, height = 48 } typed.request.finishedCutSize
                    , \_ -> Expect.equal (Just "72 × 48 in doesn't fit this 12 × 18 in sheet. Enter a smaller size or choose a larger sheet. The largest that fits is 18 × 12 in.") (sizeOverflow typed)
                    , \_ -> Expect.equal ( "", Nothing ) ( rejected.error, rejected.toast )
                    , \_ -> Expect.equal (sizeOverflow typed) (Just rejected.layoutError)
                    ]
                    ()
            )
        , test "A typed finished size survives sheet edits, including an in-progress custom sheet"
            (\_ ->
                case source of
                    Nothing ->
                        Expect.fail "Missing Rust prepared-source contract"

                    Just prepared ->
                        let
                            typed =
                                impose prepared |> step (Field "finished-width" "4") |> step (Field "finished-height" "6") |> laidOut

                            -- Typing 13 then 19 passes through a valid 1-inch sheet.
                            partial =
                                typed |> step (Field "sheet" "custom") |> step (Field "sheet-width" "1") |> laidOut

                            complete =
                                partial |> step (Field "sheet-width" "13") |> laidOut |> step (Field "sheet-height" "1") |> laidOut |> step (Field "sheet-height" "19") |> laidOut

                            wide =
                                complete |> step (Field "finished-width" "20") |> laidOut
                        in
                        Expect.all
                            [ \_ -> Expect.equal { width = 4, height = 6 } partial.request.finishedCutSize
                            , \_ -> Expect.notEqual Nothing (sizeOverflow partial)
                            , \_ -> Expect.equal ( { width = 4, height = 6 }, { width = 13, height = 19 } ) ( complete.request.finishedCutSize, complete.request.parentSheetSize )
                            , \_ -> Expect.equal ( Nothing, "" ) ( sizeOverflow complete, complete.sizeNotice )
                            , \_ -> Expect.equal { width = 20, height = 6 } wide.request.finishedCutSize
                            , \_ -> Expect.equal (Just "20 × 6 in doesn't fit this 13 × 19 in sheet. Enter a smaller size or choose a larger sheet. The largest that fits is 19 × 5.7 in.") (sizeOverflow wide)
                            ]
                            ()
            )
        , test "An automatic size follows the sheet and is restored when the sheet grows back"
            (\_ ->
                case oversized of
                    Nothing ->
                        Expect.fail "Missing Rust prepared-source contract"

                    Just prepared ->
                        let
                            start =
                                impose prepared

                            small =
                                start |> step (Field "sheet" "8.5x11") |> laidOut

                            partial =
                                small |> step (Field "sheet" "custom") |> step (Field "sheet-width" "1") |> laidOut

                            grown =
                                partial |> step (Field "sheet-width" "12") |> laidOut |> step (Field "sheet-height" "18") |> laidOut
                        in
                        Expect.all
                            [ \_ -> Expect.equal ( { width = 18, height = 12 }, "72 × 48 in doesn't fit this sheet. Reduced to 18 × 12 in." ) ( start.request.finishedCutSize, start.sizeNotice )
                            , \_ -> Expect.equal { width = 11, height = 7.333 } small.request.finishedCutSize
                            , \_ -> Expect.equal True (partial.request.finishedCutSize.width <= 1.5)
                            , \_ -> Expect.equal ( { width = 18, height = 12 }, True ) ( grown.request.finishedCutSize, grown.autoFinishedSize )
                            , \_ -> Expect.equal Nothing (sizeOverflow grown)
                            ]
                            ()
            )
        , test "A preset size is kept on a smaller sheet and the overflow is explained"
            (\_ ->
                case source of
                    Nothing ->
                        Expect.fail "Missing Rust prepared-source contract"

                    Just prepared ->
                        let
                            r =
                                initial.request

                            preset =
                                { id = "p", name = "Big", builtIn = False, finishedCutSize = { width = 10, height = 16 }, parentSheetSize = { width = 12, height = 18 }, impositionMode = r.impositionMode, finishedSizeMode = r.finishedSizeMode, artworkFit = r.artworkFit, sourceBleedOverride = Nothing, bleedHandling = r.bleedOption, createdBleedAmount = r.createdBleedAmount, gutter = r.gutter, orientationPreference = r.orientationPreference, sides = A.SidesSingle, layoutPreference = r.layoutMode, manual = Nothing, duplex = Nothing, outputPreference = A.OutputPreferenceCleanPdf }

                            applied =
                                impose prepared |> (\m -> { m | presets = [ preset ] }) |> step (ApplyPreset "p") |> laidOut |> step (Field "sheet" "8.5x11") |> laidOut
                        in
                        Expect.equal ( { width = 10, height = 16 }, True ) ( applied.request.finishedCutSize, sizeOverflow applied /= Nothing )
            )
        , test "Oversized landscape artwork uses the largest proportional fit, including a sheet quarter-turn"
            (\_ ->
                let
                    r =
                        initial.request

                    large =
                        { r | finishedCutSize = { width = 72, height = 48 } }

                    fitted =
                        I.fitToSheet large

                    bleed =
                        I.fitToSheet { large | bleedOption = A.BleedOptionScaleToBleed, createdBleedAmount = 0.125 }
                in
                Expect.all
                    [ \_ -> Expect.equal { width = 18, height = 12 } fitted.finishedCutSize
                    , \_ -> Expect.equal { width = 11, height = 7.333 } (I.fitToSheet { large | parentSheetSize = { width = 8.5, height = 11 } }).finishedCutSize
                    , \_ -> Expect.equal { width = 19, height = 1.425 } (I.fitToSheet { r | finishedCutSize = { width = 20, height = 1.5 }, parentSheetSize = { width = 13, height = 19 } }).finishedCutSize
                    , \_ -> Expect.equal { width = 17.625, height = 11.75 } bleed.finishedCutSize
                    , \_ -> Expect.equal r (I.fitToSheet r)
                    ]
                    ()
            )
        , test "Reordering keeps per-page artwork settings and repeat quantities with original pages"
            (\_ ->
                let
                    r =
                        initial.request

                    override =
                        { pageNumber = 2, rotationDegrees = 90, finishedCutSize = Nothing, artworkFit = Nothing }

                    ordered =
                        O.remapRequest [ 1, 2, 3 ] [ 3, 1, 2 ] { r | sourcePageCount = Just 3, impositionMode = A.ImpositionModeRepeat, impressionQuantities = Just [ 2, 4, 6 ], pageOverrides = [ override ] }
                in
                Expect.equal ( Just [ 6, 2, 4 ], [ 3 ] ) ( ordered.impressionQuantities, List.map .pageNumber ordered.pageOverrides )
            )
        , test "Duplex quantities follow intact pairs; new front/back pairs start with one copy"
            (\_ ->
                let
                    r =
                        I.setSides A.SidesDouble { request | sourcePageCount = Just 4, impositionMode = A.ImpositionModeRepeat }

                    request =
                        initial.request

                    before =
                        { r | impressionQuantities = Just [ 3, 7 ] }
                in
                Expect.equal ( Just [ 7, 3 ], Just [ 1, 1 ] ) ( (O.remapRequest [ 1, 2, 3, 4 ] [ 3, 4, 1, 2 ] before).impressionQuantities, (O.remapRequest [ 1, 2, 3, 4 ] [ 1, 3, 2, 4 ] before).impressionQuantities )
            )
        , test "A cancelled page draft leaves the committed order intact"
            (\_ ->
                let
                    before =
                        { initial | pageOrder = [ 3, 1, 2 ], pageDraft = [ 2, 1, 3 ], pageOrganizer = True }

                    after =
                        step ClosePages before
                in
                Expect.equal ( [ 3, 1, 2 ], False ) ( after.pageOrder, after.pageOrganizer )
            )
        , test "Duplex rotates sideways backs in the opposite direction without reflecting artwork"
            (\_ ->
                case layout of
                    Just l ->
                        let
                            portrait edge rotation =
                                { l | parentSheetSize = { width = 12, height = 18 }, rotationDegrees = rotation, duplex = Just { flipEdge = edge, rotateBack180 = False, backAlignment = "" } }

                            landscape edge rotation =
                                { l | parentSheetSize = { width = 18, height = 12 }, rotationDegrees = rotation, duplex = Just { flipEdge = edge, rotateBack180 = False, backAlignment = "" } }
                        in
                        Expect.equal [ 0, 270, 180, 90, 180, 90, 0, 270 ]
                            (List.map (\result -> I.sideRotation result True)
                                [ portrait A.DuplexFlipEdgeLongEdge 0
                                , portrait A.DuplexFlipEdgeLongEdge 90
                                , portrait A.DuplexFlipEdgeShortEdge 0
                                , portrait A.DuplexFlipEdgeShortEdge 90
                                , landscape A.DuplexFlipEdgeLongEdge 0
                                , landscape A.DuplexFlipEdgeLongEdge 90
                                , landscape A.DuplexFlipEdgeShortEdge 0
                                , landscape A.DuplexFlipEdgeShortEdge 90
                                ]
                            )

                    Nothing ->
                        Expect.fail "Missing Rust layout fixture"
            )
        , test "Whole-back rotation updates the printer instruction and the finished pair proof"
            (\_ ->
                case layout of
                    Just l ->
                        let
                            before =
                                { l | duplex = Just { flipEdge = A.DuplexFlipEdgeLongEdge, rotateBack180 = True, backAlignment = "" } }

                            model =
                                { initial | display = Just { layout = before, urls = Dict.empty, sheet = 0, back = True, source = "source" } }
                        in
                        Preview.view model
                            |> Query.fromHtml
                            |> Query.has [ Selector.text "Print double-sided · Flip on short edge", Selector.text "Back sheet · PDF page 2", Selector.text "Front · Page 1", Selector.text "Back · Page 2" ]

                    Nothing ->
                        Expect.fail "Missing Rust layout fixture"
            )
        , test "Theme toggle preserves working inputs"
            (\_ ->
                let
                    before =
                        initial |> step (Field "finished-width" "3.5")

                    after =
                        step (Toggle "theme") before
                in
                Expect.equal ( ( False, "dark" ), before.request, before.drafts ) ( ( after.workspaceMenu, after.theme ), after.request, after.drafts )
            )
        , test "Workspace clear action opens confirmation before clearing settings"
            (\_ ->
                let
                    before =
                        initial |> step (Field "finished-width" "3.5") |> step (SetWorkspaceMenu True)

                    after =
                        step (WorkspaceAction "clear") before
                in
                Expect.equal ( ( False, "clear" ), before.request, before.drafts ) ( ( after.workspaceMenu, after.dialog ), after.request, after.drafts )
            )
        , test "Workspace clear cannot interrupt pending work"
            (\_ ->
                let
                    before =
                        { initial | busy = True, workspaceMenu = True }

                    after =
                        step (WorkspaceAction "clear") before
                in
                Expect.equal ( False, "", True ) ( after.workspaceMenu, after.dialog, after.busy )
            )
        , test "Dropdown navigation preserves geometry and pending layout until a value is committed"
            (\_ ->
                let
                    before =
                        initial |> step (Field "finished-width" "3.5") |> step (Field "finished-height" "2")

                    after =
                        step (DropdownChanged "finished-orientation" "landscape" { state = Dropdown.initial, value = "landscape" }) before
                in
                Expect.equal ( before.request, before.revision, before.drafts ) ( after.request, after.revision, after.drafts )
            )
        , test "Committing the orientation dropdown swaps the explicitly chosen dimensions"
            (\_ ->
                let
                    before =
                        initial |> step (Field "finished-width" "3.5") |> step (Field "finished-height" "2")

                    after =
                        step (DropdownChanged "finished-orientation" "landscape" { state = Dropdown.initial, value = "portrait" }) before
                in
                Expect.equal ( { width = 2, height = 3.5 }, A.OrientationPreferenceUpright, ( True, True ) )
                    ( after.request.finishedCutSize, after.request.orientationPreference, ( after.chosenWidth, after.chosenHeight ) )
            )
        , test "Finished orientation overrides a saved quarter-turn in a custom grid"
            (\_ ->
                let
                    r =
                        initial.request

                    before =
                        { initial
                            | chosenWidth = True
                            , chosenHeight = True
                            , request =
                                { r
                                    | finishedCutSize = { width = 2, height = 3.5 }
                                    , orientationPreference = A.OrientationPreferenceQuarterTurn
                                    , layoutMode = A.LayoutModeManual
                                    , manual = Just { rows = 1, columns = 2, rotationDegrees = 90, margins = Nothing }
                                }
                        }

                    after =
                        step (Field "finished-orientation" "landscape") before
                in
                Expect.equal ( { width = 3.5, height = 2 }, A.OrientationPreferenceUpright, Just { rows = 1, columns = 2, rotationDegrees = 0, margins = Nothing } )
                    ( after.request.finishedCutSize, after.request.orientationPreference, after.request.manual )
            )
        , test "Changing sheet size through the dropdown retains finished sizing and fitting"
            (\_ ->
                let
                    before =
                        initial |> step (Field "finished-width" "5") |> step (Field "finished-height" "7") |> step (Field "fit" "cover")

                    after =
                        step (DropdownChanged "sheet" "12x18" { state = Dropdown.initial, value = "11x17" }) before
                in
                Expect.equal ( { width = 11, height = 17 }, before.request.finishedCutSize, before.request.artworkFit )
                    ( after.request.parentSheetSize, after.request.finishedCutSize, after.request.artworkFit )
            )
        , test "Closing presets clears transient dropdown state and retains layout settings"
            (\_ ->
                let
                    before =
                        initial |> step (Field "finished-width" "5") |> step (SetPresetsOpen True) |> step (DropdownChanged "apply-preset" "" { state = Dropdown.initial, value = "" })

                    after =
                        step (SetPresetsOpen False) before
                in
                Expect.equal ( ( False, True ), before.request, before.drafts )
                    ( ( after.presetsOpen, Dict.isEmpty after.dropdowns ), after.request, after.drafts )
            )
        , test "Setup navigation clears transient dropdown state and preserves inputs"
            (\_ ->
                let
                    before =
                        initial |> step (Field "finished-width" "3.5") |> step (DropdownChanged "finished-orientation" "landscape" { state = Dropdown.initial, value = "landscape" })

                    after =
                        step (SetStep 1) before
                in
                Expect.equal ( True, before.drafts, 1 ) ( Dict.isEmpty after.dropdowns, after.drafts, after.step )
            )
        , test "The three setup steps retain custom grid settings and invalid drafts"
            (\_ ->
                let
                    sheet =
                        initial
                            |> step (SetStep 1)
                            |> step (Field "layout" "manual")
                            |> step (Field "rows" "2")
                            |> step (Field "columns" "-")

                    back =
                        sheet |> step (SetStep 2) |> step (SetStep 0) |> step (SetStep 1)
                in
                Expect.equal ( sheet.request, sheet.drafts, 1 ) ( back.request, back.drafts, back.step )
            )
        , test "Bleed is the final setup step and navigation rejects removed steps"
            (\_ ->
                let
                    bleed =
                        step (SetStep 2) initial
                in
                Expect.all
                    [ \_ -> Expect.equal 2 bleed.step
                    , \_ -> Expect.equal bleed (step (SetStep 3) bleed)
                    , \_ -> Expect.equal bleed (step (SetStep -1) bleed)
                    ]
                    ()
            )
        , test "Storage failure keeps the chosen theme and reports that it was not saved"
            (\_ ->
                let
                    changed =
                        step (Toggle "theme") initial

                    failed =
                        step
                            (BrowserEvent
                                (E.object
                                    [ ( "action", E.string "themeStorageError" ) ]
                                )
                            )
                            changed
                in
                Expect.equal ( "dark", False, "" ) ( failed.theme, String.isEmpty failed.notice, failed.error )
            )
        , test "Malformed browser events preserve application state"
            (\_ ->
                Expect.equal initial (step (BrowserEvent E.null) initial)
            )
        , test "Dismissing an error toast retains the failed request and retry state"
            (\_ ->
                let
                    failed =
                        step (Catalog "presets" (Err Unreachable)) initial

                    dismissed =
                        step (DismissToast 1) failed
                in
                Expect.equal ( Nothing, failed.error, "catalog:presets" ) ( dismissed.toast, dismissed.error, dismissed.retryKind )
            )
        , test "An old toast timer cannot dismiss a newer notification"
            (\_ ->
                let
                    confirmed =
                        step (Saved "recent-jobs" (Ok E.null)) initial

                    failed =
                        step (Catalog "presets" (Err Unreachable)) confirmed
                in
                Expect.equal failed.toast (step (DismissToast 1) failed).toast
            )
        , test "Confirmation expiry removes its toast"
            (\_ ->
                step (Saved "recent-jobs" (Ok E.null)) initial
                    |> step (DismissToast 1)
                    |> .toast
                    |> Expect.equal Nothing
            )
        , test "Clearing the workspace preserves toast timer identity"
            (\_ ->
                let
                    confirmed =
                        step (Saved "recent-jobs" (Ok E.null)) initial

                    next =
                        confirmed |> step Clear |> step (Catalog "presets" (Err Unreachable))
                in
                Expect.equal next.toast (step (DismissToast 1) next).toast
            )
        , test "Resolving a failed catalog request removes its error toast"
            (\_ ->
                initial
                    |> step (Catalog "presets" (Err Unreachable))
                    |> step Retry
                    |> .toast
                    |> Expect.equal Nothing
            )
        , test "A valid preset can be saved at any step while the layout is pending"
            (\_ ->
                List.range 0 2
                    |> List.map
                        (\index ->
                            step (Save "presets") { initial | step = index, chosenWidth = True, chosenHeight = True, savedName = "21 business cards", layoutReady = False }
                                |> (\m -> ( m.error, m.retryKind ))
                        )
                    |> Expect.equal (List.repeat 3 ( "", "save:presets" ))
            )
        , test "Saving a preset rejects invalid settings and an empty name"
            (\_ ->
                [ { initial | chosenWidth = True, chosenHeight = True, savedName = "" }
                , { initial | chosenWidth = True, chosenHeight = True, savedName = "Invalid grid", drafts = Dict.singleton "invalid:rows" "bad" }
                ]
                    |> List.map (step (Save "presets") >> (\m -> ( m.error, m.nameError, m.retryKind )))
                    |> Expect.equal [ ( "", "Enter a preset name.", "" ), ( "Complete a valid setup before saving.", "", "" ) ]
            )
        , test "A missing preset name is a field error that typing clears"
            (\_ ->
                { initial | chosenWidth = True, chosenHeight = True, savedName = "" }
                    |> step (Save "presets")
                    |> step (Field "name" "Shop cards")
                    |> (\m -> ( m.nameError, m.toast ))
                    |> Expect.equal ( "", Nothing )
            )
        , test "Saved-work confirmations say what happened"
            (\_ ->
                [ step (Saved "presets" (Ok E.null)) { initial | retryKind = "save:presets" }
                , step (Saved "presets" (Ok E.null)) { initial | retryKind = "save:presets", editingPreset = Just "p1" }
                , step (Saved "presets" (Ok E.null)) { initial | retryKind = "rename", editingPreset = Just "p1" }
                , step (Saved "deleted:presets" (Ok E.null)) initial
                , step (Saved "recent-jobs" (Ok E.null)) { initial | retryKind = "save:recent-jobs" }
                , step (Saved "deleted:recent-jobs" (Ok E.null)) initial
                ]
                    |> List.map .notice
                    |> Expect.equal [ "Preset saved.", "Preset updated.", "Preset renamed.", "Preset deleted.", "Recent job saved.", "Recent job deleted." ]
            )
        , test "Rotating a page preserves shared size, quantities and other artwork overrides"
            (\_ ->
                let
                    r =
                        initial.request

                    before =
                        { initial | operation = Impose, request = { r | sourcePageCount = Just 2, pageOverrides = [ { pageNumber = 2, rotationDegrees = 0, finishedCutSize = Just { width = 3, height = 2 }, artworkFit = Nothing } ] } }

                    after =
                        step (RotateArtwork 2 90) before

                    restored =
                        step (RotateArtwork 2 0) after
                in
                Expect.all
                    [ \_ -> Expect.equal 0 (I.artworkRotation 1 after.request)
                    , \_ -> Expect.equal 90 (I.artworkRotation 2 after.request)
                    , \_ -> Expect.equal before.request restored.request
                    , \_ -> Expect.equal before.request.finishedCutSize after.request.finishedCutSize
                    , \_ -> Expect.equal before.request.quantityRequested after.request.quantityRequested
                    , \_ -> Expect.equal before (step (RotateArtwork 2 45) before)
                    , \_ -> Expect.equal before (step (RotateArtwork 3 90) before)
                    , \_ -> Expect.equal False after.layoutReady
                    ]
                    ()
            )
        , test "Finished size requires source preparation or entered dimensions"
            (\_ ->
                let
                    width =
                        step (Field "finished-width" "3.5") initial

                    both =
                        step (Field "finished-height" "2") width
                in
                Expect.equal [ False, True, False, True ] [ initial.chosenWidth, width.chosenWidth, width.chosenHeight, Main.validSetup both ]
            )
        , test "Prepared artwork initializes finished dimensions and refreshes untouched defaults"
            (\_ ->
                case source of
                    Nothing ->
                        Expect.fail "Missing Rust prepared-source contract"

                    Just prepared ->
                        let
                            analysis =
                                prepared.analysis

                            first =
                                step (Prepared 0 (Ok { prepared | analysis = { analysis | sourcePdfSize = { width = 5, height = 7 }, trimBox = Nothing, suggestedFinishedCutSize = Nothing } })) initial

                            replaced =
                                step (Prepared 0 (Ok prepared)) first
                        in
                        Expect.equal
                            ( ( { width = 5, height = 7 }, True ), ( I.detectedFinishedSize prepared.analysis, True ) )
                            ( ( first.request.finishedCutSize, Main.validSetup first ), ( replaced.request.finishedCutSize, Main.validSetup replaced ) )
            )
        , test "Finished defaults prefer the cut box, then detected cut, then full artwork"
            (\_ ->
                case source of
                    Nothing ->
                        Expect.fail "Missing Rust prepared-source contract"

                    Just prepared ->
                        let
                            analysis =
                                prepared.analysis

                            trim =
                                { left = 0.125, bottom = 0.125, right = 5.125, top = 7.125, width = 5, height = 7 }

                            inferred =
                                { analysis | sourcePdfSize = { width = 5.25, height = 7.25 }, trimBox = Nothing, suggestedFinishedCutSize = Just { width = 5, height = 7 }, sourcePages = [] }

                            withTrim =
                                { inferred | trimBox = Just trim, suggestedFinishedCutSize = Just { width = 4, height = 6 } }

                            full =
                                { inferred | suggestedFinishedCutSize = Nothing }

                            sizes =
                                List.map (\a -> (step (Prepared 0 (Ok { prepared | analysis = a })) initial).request.finishedCutSize) [ withTrim, inferred, full ]
                        in
                        Expect.equal [ { width = 5, height = 7 }, { width = 5, height = 7 }, { width = 5.25, height = 7.25 } ] sizes
            )
        , test "Images matching a common cut plus bleed retain their full 300 DPI size"
            (\_ ->
                case source of
                    Nothing ->
                        Expect.fail "Missing Rust prepared-source contract"

                    Just prepared ->
                        let
                            analysis =
                                prepared.analysis

                            size =
                                { width = 3.75, height = 2.25 }

                            image =
                                { sourcePdfSize = size, sourceTrimBox = Nothing, previewBox = Nothing, physicalSizeAssumed = True, filename = Just "card.png", originalPageNumber = Just 1 }

                            next =
                                step (Prepared 0 (Ok { prepared | analysis = { analysis | sourcePdfSize = size, trimBox = Nothing, suggestedFinishedCutSize = Just { width = 3.5, height = 2 }, sourcePages = [ image ] } })) initial
                        in
                        Expect.equal size next.request.finishedCutSize
            )
        , test "Preparing replacement artwork retains edited dimensions and invalid drafts"
            (\_ ->
                case source of
                    Nothing ->
                        Expect.fail "Missing Rust prepared-source contract"

                    Just prepared ->
                        let
                            edited =
                                step (Prepared 0 (Ok prepared)) initial |> step (Field "finished-width" "5") |> step (Field "finished-height" "7")

                            replaced =
                                step (Prepared 0 (Ok prepared)) edited

                            invalid =
                                edited |> step (Field "finished-width" "4.") |> step (Prepared 0 (Ok prepared))
                        in
                        Expect.equal
                            ( ( { width = 5, height = 7 }, False ), ( Just "4.", False ) )
                            ( ( replaced.request.finishedCutSize, replaced.autoFinishedSize ), ( Dict.get "finished-width" invalid.drafts, Main.validSetup invalid ) )
            )
        , test "Decimal drafts keep 4. intact and recover as 4.25"
            (\_ ->
                let
                    partial =
                        step (Field "finished-width" "4.") initial

                    complete =
                        step (Field "finished-width" "4.25") partial
                in
                Expect.equal ( ( Just "4.", False ), ( 4.25, False ) ) ( ( Dict.get "finished-width" partial.drafts, Main.validSetup partial ), ( complete.request.finishedCutSize.width, Dict.member "invalid:finished-width" complete.drafts ) )
            )
        , test "Cancellation advances identity and retains settings"
            (\_ ->
                let
                    working =
                        { initial | busy = True, epoch = 9, revision = 4, previewToken = 7, request = I.setMode A.ImpositionModeRepeat I.initial }

                    cancelled =
                        step Cancel working
                in
                Expect.equal ( ( 10, False ), ( working.request, 8 ) ) ( ( cancelled.epoch, cancelled.busy ), ( cancelled.request, cancelled.previewToken ) )
            )
        , test "Late inspection and job results cannot re-enter a cancelled workflow"
            (\_ ->
                let
                    cancelled =
                        step Cancel { initial | epoch = 9, busy = True }

                    late =
                        step (Inspected 9 1 (Ok 30)) cancelled |> step (Created 9 "prepare" (Ok "obsolete-job"))
                in
                Expect.equal ( cancelled.files, False, Nothing ) ( late.files, late.busy, late.job )
            )
        , test "Old layout revision cannot publish its response"
            (\_ ->
                case layout of
                    Nothing ->
                        Expect.fail "Missing Rust layout contract"

                    Just l ->
                        let
                            current =
                                { initial | operation = Impose, revision = 8 }

                            late =
                                step (LaidOut 7 (Ok l)) current
                        in
                        Expect.equal ( Nothing, False ) ( late.layout, late.layoutReady )
            )
        , test "Superseded preview URLs cannot replace the display"
            (\_ ->
                let
                    current =
                        { initial | operation = Impose, previewToken = 8, previewLoading = True }

                    late =
                        step (BrowserEvent (E.object [ ( "action", E.string "preview" ), ( "token", E.int 7 ), ( "urls", E.list identity [] ) ])) current
                in
                Expect.equal ( Nothing, True ) ( late.display, late.previewLoading )
            )
        , test "Page selection deduplicates and follows source order" (\_ -> Expect.equal (Ok [ 1, 2, 3, 5 ]) (V.pages 5 "5, 1-3, 2"))
        , test "Page validation rejects reversed ranges, empty input, zero and bounds"
            (\_ ->
                List.map (V.pages 5 >> Result.toMaybe) [ "3-1", ",", "0", "6", "1.5" ] |> Expect.equal (List.repeat 5 Nothing)
            )
        , test "Page validation says what is wrong in plain words"
            (\_ ->
                [ V.pages 5 "6", V.pages 1 "2", V.pagesIn "These PDFs have" 9 "1-12", V.pages 5 "3-1", V.pages 5 "1.5", V.pages 5 "a-b", V.pages 5 "0", V.pages 5 " , " ]
                    |> List.map
                        (\result ->
                            case result of
                                Err reason ->
                                    reason

                                Ok _ ->
                                    ""
                        )
                    |> Expect.equal
                        [ "Page 6 doesn't exist. This PDF has 5 pages."
                        , "Page 2 doesn't exist. This PDF has 1 page."
                        , "Page 12 doesn't exist. These PDFs have 9 pages."
                        , "Start a range with its lower page: 3-1 should be 1-3."
                        , "Use numbers, commas and dashes, like 1-3, 5."
                        , "Use numbers, commas and dashes, like 1-3, 5."
                        , "Page numbers start at 1."
                        , "Enter at least one page, like 1-3, 5."
                        ]
            )
        , test "Page ranges accept dashes, stray spaces and doubled commas, and send the server's form"
            (\_ ->
                Expect.equal
                    ( [ Ok [ 1, 2, 3 ], Ok [ 1, 2, 3 ], Ok [ 1, 3 ], Ok [ 2, 4, 5 ] ], [ "1-3", "1-3, 5", "1, 3", "2, 4-5" ] )
                    ( List.map (V.pages 5) [ "1–3", "1 — 3", "1,,3", " 2 ,, 4 - 5, " ]
                    , List.map V.normalizePages [ "1–3", "1 —3 ,5", "1,,3", " 2 ,, 4 - 5, " ]
                    )
            )
        , test "Number messages state the allowed range and explain a decimal comma"
            (\_ ->
                Expect.equal
                    [ Err "Enter a number from 0.01 to 100.", Err "Enter a number from 0.01 to 100.", Err "Use a point for decimals, like 12.5.", Err "Enter a whole number from 1 to 10000.", Err "Enter a whole number from 1 to 10000." ]
                    [ V.number 0.01 100 "120", V.number 0.01 100 "abc", V.number 0.01 100 "12,5", V.whole 1 10000 "0" |> Result.map toFloat, V.whole 1 10000 "x" |> Result.map toFloat ]
            )
        , test "Numeric validation rejects partial, negative and fractional quantities"
            (\_ ->
                Expect.equal ( Nothing, Nothing, Nothing ) ( Result.toMaybe (V.number 0.01 100 "4."), Result.toMaybe (V.whole 0 10000 "-1"), Result.toMaybe (V.whole 0 10000 "2.5") )
            )
        , test "Enter in Copies for all applies the bulk quantity and prevents native submission"
            (\_ ->
                View.view { initial | dialog = "quantities" }
                    |> Query.fromHtml
                    |> Query.find [ Selector.id "bulk-copy-quantity" ]
                    |> Event.simulate (Event.custom "keydown" (E.object [ ( "key", E.string "Enter" ) ]))
                    |> (\event -> Expect.all [ Event.expect ApplyDialog, Event.expectPreventDefault ] event)
            )
        , test "Bulk copies replace stale individual drafts for simplex and duplex"
            (\_ ->
                let
                    apply sides count =
                        let
                            request =
                                initial.request

                            before =
                                { initial
                                    | dialog = "quantities"
                                    , bulkDraft = String.fromInt count
                                    , quantityDrafts = Dict.fromList [ ( 0, "8" ), ( 1, "-" ) ]
                                    , request = { request | sourcePageCount = Just 6, impositionMode = A.ImpositionModeRepeat, sides = sides }
                                }

                            after =
                                step ApplyDialog before
                        in
                        Expect.equal
                            ( Just
                                (List.repeat
                                    (if sides == A.SidesDouble then
                                        3

                                     else
                                        6
                                    )
                                    count
                                )
                            , ""
                            , Dict.empty
                            )
                            ( after.request.impressionQuantities, after.dialog, after.quantityDrafts )
                in
                Expect.all
                    [ \_ -> apply A.SidesSingle 3
                    , \_ -> apply A.SidesDouble 3
                    , \_ -> apply A.SidesSingle 1
                    , \_ -> apply A.SidesDouble 10000
                    ]
                    ()
            )
        , test "Invalid bulk copies retain the dialog and current page quantities"
            (\_ ->
                let
                    check draft =
                        let
                            before =
                                { initial | dialog = "quantities", bulkDraft = draft }

                            after =
                                step ApplyDialog before
                        in
                        Expect.equal ( before.request, "quantities" ) ( after.request, after.dialog )
                in
                Expect.all (List.map (\draft -> \_ -> check draft) [ "", "0", "-1", "1.5", "10001" ]) ()
            )
        , test "Preset application retains artwork identity, overrides and quantities"
            (\_ ->
                let
                    r =
                        I.initial

                    request =
                        { r | sourceId = Just "source-7", sourcePageCount = Just 3, impositionMode = A.ImpositionModeRepeat, impressionQuantities = Just [ 2, 0, 3 ], quantityRequested = 5, pageOverrides = [ { pageNumber = 2, rotationDegrees = 0, finishedCutSize = Just { width = 2, height = 1 }, artworkFit = Nothing } ] }

                    p =
                        { id = "preset", name = "Test", impositionMode = A.ImpositionModeUnique, finishedSizeMode = A.FinishedSizeModeCommon, artworkFit = r.artworkFit, sourceBleedOverride = Nothing, finishedCutSize = { width = 4.25, height = 6.25 }, parentSheetSize = r.parentSheetSize, bleedHandling = r.bleedOption, createdBleedAmount = r.createdBleedAmount, gutter = r.gutter, orientationPreference = r.orientationPreference, sides = r.sides, layoutPreference = r.layoutMode, manual = r.manual, duplex = r.duplex, outputPreference = A.OutputPreferenceCleanPdf, builtIn = False }

                    next =
                        I.applyPreset p request
                in
                Expect.equal ( request.sourceId, request.impressionQuantities, request.pageOverrides ) ( next.sourceId, next.impressionQuantities, next.pageOverrides )
            )
        , test "Selecting repeat opens quantities in Sheet without advancing and reopening retains copies"
            (\_ ->
                let
                    r =
                        I.initial

                    before =
                        { initial | step = 1, request = { r | sourcePageCount = Just 2 } }

                    opened =
                        step (Field "mode" "repeat") before

                    edited =
                        opened |> step (Quantity 0 "7") |> step DoneDialog

                    reopened =
                        edited |> step (Field "mode" "unique") |> step (Field "mode" "repeat")
                in
                Expect.equal ( ( 1, "quantities", Just [ 1, 1 ] ), ( 1, "quantities", Just [ 7, 1 ] ) )
                    ( ( opened.step, opened.dialog, opened.request.impressionQuantities ), ( reopened.step, reopened.dialog, reopened.request.impressionQuantities ) )
            )
        , test "Repeat opens quantities for a single page and for duplex pairs"
            (\_ ->
                let
                    r =
                        I.initial

                    single =
                        step (Field "mode" "repeat") { initial | request = { r | sourcePageCount = Just 1 } }

                    duplex =
                        { initial | request = { r | sourcePageCount = Just 4 } }
                            |> step (Field "sides" "double")
                            |> step (Field "mode" "repeat")
                in
                Expect.equal ( ( "quantities", [ 1 ] ), ( "quantities", [ 1, 1 ] ) )
                    ( ( single.dialog, I.quantities single.request ), ( duplex.dialog, I.quantities duplex.request ) )
            )
        , test "Simplex and duplex quantity drafts survive mode changes"
            (\_ ->
                let
                    r =
                        I.initial

                    working =
                        { initial | request = { r | sourcePageCount = Just 4, impositionMode = A.ImpositionModeRepeat, impressionQuantities = Just [ 2, 0, 4, 1 ], quantityRequested = 7 } }

                    duplex =
                        step (Field "sides" "double") working

                    changed =
                        step (Quantity 0 "3") duplex

                    simplex =
                        step (Field "sides" "single") changed

                    again =
                        step (Field "sides" "double") simplex
                in
                Expect.equal ( Just [ 2, 0, 4, 1 ], Just [ 3, 1 ] ) ( simplex.request.impressionQuantities, again.request.impressionQuantities )
            )
        , test "An invalid quantity rejects an outstanding layout response"
            (\_ ->
                case layout of
                    Nothing ->
                        Expect.fail "Missing Rust layout fixture"

                    Just l ->
                        let
                            current =
                                { initial | operation = Impose, revision = 4 }

                            invalid =
                                step (Quantity 0 "-") current

                            late =
                                step (LaidOut 4 (Ok l)) invalid
                        in
                        Expect.equal ( Nothing, False ) ( late.layout, late.layoutReady )
            )
        , test "Text job parser preserves equals inside filenames and error details"
            (\_ ->
                let
                    job =
                        Job.parse "status=done\npercent=100\nstage=Ready\nfilename=a=b.pdf\nerror=a=b"
                in
                Expect.equal ( ( "done", 100 ), ( "a=b.pdf", "a=b" ) ) ( ( job.state, job.percent ), ( job.filename, job.error ) )
            )
        , test "Selecting artwork on another page keeps an invalid shared dimension"
            (\_ ->
                let
                    r =
                        initial.request

                    invalid =
                        step (Field "finished-width" "4.") { initial | operation = Impose, request = { r | sourcePageCount = Just 2 } }

                    changed =
                        step (SelectImpression 1 2) invalid
                in
                Expect.equal ( Just "4.", False, 2 ) ( Dict.get "finished-width" changed.drafts, Main.validSetup changed, changed.selectedPage )
            )
        , test "Unknown setup fields change nothing"
            (\_ ->
                let
                    r =
                        initial.request

                    before =
                        { initial | operation = Impose, request = { r | manual = Just { rows = 2, columns = 2, rotationDegrees = 0, margins = Just { top = 1, right = 1, bottom = 1, left = 1 } } } }
                in
                Expect.all (List.map (\key -> \_ -> Expect.equal before (step (Field key "3") before)) [ "margin-lft", "artwork-width", "crop-x", "page", "orientation", "artwork-rotation" ]) ()
            )
        , test "Cancelling copy quantity edits restores the copies the dialog opened with"
            (\_ ->
                let
                    r =
                        initial.request

                    opened =
                        step (OpenDialog "quantities") { initial | operation = Impose, request = { r | sourcePageCount = Just 3, impositionMode = A.ImpositionModeRepeat, impressionQuantities = Just [ 2, 3, 4 ], quantityRequested = 9 } }

                    edited =
                        opened |> step (Quantity 0 "9") |> step (Quantity 1 "abc")

                    escaped =
                        step (BrowserEvent (E.object [ ( "action", E.string "closeDialog" ) ])) edited

                    done =
                        opened |> step (Quantity 0 "9") |> step DoneDialog

                    blocked =
                        step DoneDialog edited
                in
                Expect.all
                    [ \_ -> Expect.equal ( Just [ 2, 3, 4 ], Dict.empty, "" ) ( (step CloseDialog edited).request.impressionQuantities, (step CloseDialog edited).quantityDrafts, (step CloseDialog edited).dialog )
                    , \_ -> Expect.equal ( Just [ 2, 3, 4 ], True ) ( escaped.request.impressionQuantities, Main.validSetup { escaped | chosenWidth = True, chosenHeight = True } )
                    , \_ -> Expect.equal ( Just [ 9, 3, 4 ], "" ) ( done.request.impressionQuantities, done.dialog )
                    , \_ -> Expect.equal "quantities" blocked.dialog
                    , \_ -> Expect.equal (Just [ 9, 3, 4 ]) (done |> step (OpenDialog "quantities") |> step CloseDialog |> .request |> .impressionQuantities)
                    ]
                    ()
            )
        , test "Re-selecting the applied preset applies it again"
            (\_ ->
                case RustWire.cases |> List.filter (\( name, _ ) -> name == "GangUpPreset") |> List.head |> Maybe.andThen (Tuple.second >> D.decodeString A.gangUpPresetDecoder >> Result.toMaybe) of
                    Nothing ->
                        Expect.fail "Missing production preset fixture"

                    Just p ->
                        let
                            choose =
                                step (DropdownChanged "apply-preset" "" { state = Dropdown.initial, value = p.id })

                            applied =
                                choose { initial | presets = [ p ] }

                            again =
                                applied |> step (Field "gutter-horizontal" "0.75") |> choose
                        in
                        Expect.equal applied.request.gutter again.request.gutter
            )
        , test "Server failures show readable messages and offer Retry only when it can help"
            (\_ ->
                Expect.all
                    [ \_ -> Expect.equal "Something went wrong on the server. Your files and settings are kept." (Failure.message (Rejected 500 "internal: panicked at src/main.rs"))
                    , \_ -> Expect.equal "The server could not use this file or setting." (Failure.message (Rejected 400 "could not read PDF: PdfiumLibraryInternalError( PasswordError, )"))
                    , \_ -> Expect.equal "The server is busy. Try again in a moment." (Failure.message (Rejected 503 "prepared source storage is full; try again later"))
                    , \_ -> Expect.equal [ "The file is too large to upload.", "The file is too large to upload." ] (List.map (Rejected 413 >> Failure.message) [ "", "Payload Too Large" ])
                    , \_ -> Expect.equal "a.pdf: This PDF is password-protected." (Failure.withFile (Just "a.pdf") (Rejected 400 "This PDF is password-protected."))
                    , \_ -> Expect.equal "a.pdf is empty." (Failure.withFile (Just "a.pdf") (Rejected 400 "a.pdf is empty."))
                    , \_ -> Expect.equal [ True, True, True, True, True, False, False ] (List.map Failure.retryable [ Unreachable, TimedOut, Rejected 429 "", Rejected 503 "", Rejected 500 "", Rejected 400 "", Rejected 413 "" ])
                    ]
                    ()
            )
        , test "Retry repeats the failed operation, or is not offered"
            (\_ ->
                let
                    rejected =
                        step (Catalog "presets" (Err (Rejected 400 "Bad catalog."))) initial

                    invalidExport =
                        step Submit initial

                    retried =
                        step Retry invalidExport

                    preparing =
                        { initial | busy = True, epoch = 3, retryKind = "prepare", jobKind = "prepare" }

                    failedPrepare =
                        step (Prepared 3 (Err (Rejected 502 ""))) preparing
                in
                Expect.all
                    [ \_ -> Expect.equal ( "Bad catalog.", Maybe.map .retry rejected.toast ) ( rejected.error, Just False )
                    , \_ -> Expect.equal ( "", Maybe.map .retry invalidExport.toast ) ( invalidExport.retryKind, Just False )
                    , \_ -> Expect.equal ( False, invalidExport.error ) ( retried.busy, retried.error )
                    , \_ -> Expect.equal ( "prepare", Maybe.map .retry failedPrepare.toast ) ( failedPrepare.retryKind, Just True )
                    ]
                    ()
            )
        , test "Cancelling the first file check returns home without Retry"
            (\_ ->
                let
                    cancelled =
                        step Cancel { initial | busy = True, phase = "Checking PDFs", retryKind = "inspection", jobKind = "inspection" }
                in
                Expect.equal ( "Cancelled.", "", Maybe.map .retry cancelled.toast ) ( cancelled.notice, cancelled.retryKind, Just False )
            )
        , test "Ending busy work returns lost focus to a rendered control"
            (\_ ->
                let
                    ( _, cmd ) =
                        Main.update Cancel { initial | busy = True }
                in
                Expect.notEqual Cmd.none cmd
            )
        , test "Late browser download errors cannot disturb a newer operation"
            (\_ ->
                let
                    working =
                        { initial | epoch = 5, busy = True }

                    late =
                        step (BrowserEvent (E.object [ ( "action", E.string "downloadError" ), ( "token", E.int 4 ), ( "message", E.string "old failure" ) ])) working
                in
                Expect.equal ( True, "" ) ( late.busy, late.error )
            )
        , test "A duplex preset selected from the dropdown retains simplex quantities and printing choices"
            (\_ ->
                case RustWire.cases |> List.filter (\( name, _ ) -> name == "GangUpPreset") |> List.head |> Maybe.andThen (Tuple.second >> D.decodeString A.gangUpPresetDecoder >> Result.toMaybe) of
                    Nothing ->
                        Expect.fail "Missing production preset fixture"

                    Just p ->
                        let
                            r =
                                I.initial

                            working =
                                { initial | presets = [ p ], request = { r | sourceId = Just "retained-source", sourcePageCount = Just 4, impositionMode = A.ImpositionModeRepeat, impressionQuantities = Just [ 2, 0, 4, 1 ], quantityRequested = 7 } }

                            applied =
                                step (DropdownChanged "apply-preset" "" { state = Dropdown.initial, value = p.id }) working

                            restored =
                                step (Field "sides" "single") applied
                        in
                        Expect.equal ( ( A.SidesDouble, Just "retained-source", Just [ 2, 0, 4, 1 ] ), working.dialog )
                            ( ( applied.request.sides, applied.request.sourceId, restored.request.impressionQuantities ), applied.dialog )
            )
        , test "Duplex preview pages use ordered pairs and stop at empty positions"
            (\_ ->
                case layout of
                    Nothing ->
                        Expect.fail "Missing layout fixture"

                    Just l ->
                        Expect.equal ( Just 1, Just 2, Nothing ) ( I.pageNumber l 0 False 0, I.pageNumber l 0 True 0, I.pageNumber l 0 False 3 )
            )
        ]
