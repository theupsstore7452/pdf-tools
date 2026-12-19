port module Main exposing (init, main, update, validSetup)

import Api.Generated as A
import Browser
import Bytes
import Bytes.Decode
import Da.Reorderable as Reorderable
import Dict
import Failure exposing (Failure)
import File
import File.Download
import File.Select
import Http
import Imposition as I
import Job
import Json.Decode as D
import Json.Encode as E
import Model exposing (..)
import Organizer as O
import Process
import Task
import Time
import Validation as V
import View


port resources : E.Value -> Cmd msg


port browserEvents : (D.Value -> msg) -> Sub msg


main : Program String Model Msg
main =
    Browser.element { init = init, update = update, view = View.view, subscriptions = subscriptions }


init : String -> ( Model, Cmd Msg )
init theme =
    ( { files = []
      , attempted = []
      , pending = []
      , nextId = 1
      , operation = PdfImage
      , yardProof = emptyYardProof
      , yardPreset = Just ( 24, 18 )
      , yardWidth = "24"
      , yardHeight = "18"
      , yardMode = "fit"
      , connector = NotChecked
      , connectorToken = 0
      , delivery = ""
      , sending = False
      , preferredTool = Nothing
      , busy = False
      , phase = ""
      , progress = 0
      , error = ""
      , notice = ""
      , toast = Nothing
      , nextToastId = 1
      , epoch = 0
      , job = Nothing
      , jobKind = ""
      , retryKind = ""
      , target = "png"
      , quality = "screen"
      , imagePages = "all"
      , extractPages = "all"
      , outputMode = "individual"
      , chunk = "10"
      , request = I.initial
      , pageOrder = []
      , pageDraft = []
      , pageOrganizer = False
      , pageSource = Nothing
      , pageSourceOwned = False
      , pageSourceOrder = []
      , pageThumbnails = Dict.empty
      , pageBatch = 0
      , pageSelected = 1
      , pagePosition = "1"
      , pageToken = 0
      , pageLoading = False
      , pageError = ""
      , pageOrderState = Reorderable.initial
      , sizeNotice = ""
      , source = Nothing
      , revision = 0
      , layout = Nothing
      , layoutReady = False
      , layoutError = ""
      , display = Nothing
      , previewToken = 0
      , previewLoading = False
      , previewError = ""
      , previewZoom = 100
      , previewGuides = True
      , sheet = 0
      , back = False
      , step = 0
      , rail = "setup"
      , chosenWidth = False
      , chosenHeight = False
      , autoFinishedSize = True
      , drafts = Dict.empty
      , quantityDrafts = Dict.empty
      , quantitySnapshot = Nothing
      , repeatSingle = []
      , repeatDouble = []
      , selectedPage = 1
      , selectedImpression = Nothing
      , artworkMenu = Nothing
      , theme = theme
      , dialog = ""
      , rangeDraft = "1"
      , rangeChecked = False
      , bulkDraft = "1"
      , savedName = ""
      , nameError = ""
      , editingPreset = Nothing
      , presets = []
      , recent = []
      , fileOrder = Reorderable.initial
      , workspaceMenu = False
      , presetsOpen = False
      , dropdowns = Dict.empty
      , focusAfter = ""
      }
    , Cmd.batch (List.map catalog [ "presets", "recent-jobs" ])
    )


subscriptions : Model -> Sub Msg
subscriptions m =
    Sub.batch [ browserEvents BrowserEvent, Time.every (10 * 60 * 1000) Lease, Http.track "job-upload" Uploaded, Http.track "inspection" Uploaded, View.dropdownSubscriptions m ]


bridge : String -> List ( String, E.Value ) -> Cmd Msg
bridge action args =
    resources (E.object (( "action", E.string action ) :: args))


{-| `focus` moves focus now; `restoreFocus` only when focus was lost to the
page body. A file row receives focus on its Remove action.
-}
focusCommand : String -> String -> Cmd Msg
focusCommand action id =
    bridge action
        (( "id", E.string id )
            :: (if String.startsWith "file-queue-item-" id then
                    [ ( "selector", E.string "button[aria-label^='Remove']" ) ]

                else
                    []
               )
        )


expect : (Result Failure a -> Msg) -> (String -> Result String a) -> Http.Expect Msg
expect tag parse =
    Http.expectStringResponse tag
        (\response ->
            case response of
                Http.BadUrl_ _ ->
                    Err Failure.Unreadable

                Http.Timeout_ ->
                    Err Failure.TimedOut

                Http.NetworkError_ ->
                    Err Failure.Unreachable

                Http.BadStatus_ metadata body ->
                    Err (Failure.Rejected metadata.statusCode body)

                Http.GoodStatus_ _ body ->
                    Result.mapError (\_ -> Failure.Unreadable) (parse body)
        )


{-| Report a failed request. Retry repeats `kind` and is offered only when
retrying can help; a rejected file or setting needs a different choice.
-}
failed : String -> Maybe String -> Failure -> Model -> Model
failed kind file failure m =
    { m
        | error = Failure.withFile file failure
        , retryKind =
            if Failure.retryable failure then
                kind

            else
                ""
    }


{-| Report something the person needs to correct; Retry cannot help.
-}
problem : String -> Model -> Model
problem message m =
    { m | error = message, retryKind = "" }


fileName : Model -> Int -> Maybe String
fileName m id =
    (m.pending ++ m.files ++ m.attempted) |> List.filter (\f -> f.id == id) |> List.head |> Maybe.map (.file >> File.name)


singleFileName : List Selected -> Maybe String
singleFileName files =
    case files of
        [ one ] ->
            Just (File.name one.file)

        _ ->
            Nothing


jsonExpect : (Result Failure a -> Msg) -> D.Decoder a -> Http.Expect Msg
jsonExpect tag decoder =
    expect tag (D.decodeString decoder >> Result.mapError D.errorToString)


request : String -> String -> Http.Body -> Http.Expect Msg -> Maybe String -> Cmd Msg
request method url body response tracker =
    Http.request
        { method = method
        , headers = []
        , url = url
        , body = body
        , expect = response
        , timeout =
            if tracker == Just "job-upload" || tracker == Just "inspection" then
                Nothing

            else
                Just 120000
        , tracker = tracker
        }


delete : String -> Cmd Msg
delete url =
    request "DELETE" url Http.emptyBody (expect (\_ -> NoOp) Ok) Nothing


deleteSource : String -> Cmd Msg
deleteSource id =
    delete ("gang-up/sources/" ++ id)


deleteSourceOf : Maybe A.PreparedSourceResponse -> Cmd Msg
deleteSourceOf =
    Maybe.map (.sourceId >> deleteSource) >> Maybe.withDefault Cmd.none


deleteJob : String -> Cmd Msg
deleteJob id =
    delete ("jobs/" ++ id)


deleteJobOf : Maybe String -> Cmd Msg
deleteJobOf =
    Maybe.map deleteJob >> Maybe.withDefault Cmd.none


{-| The organizer's own workspace source, when this model owns it.
-}
deleteOwnedPageSource : Model -> Cmd Msg
deleteOwnedPageSource m =
    if m.pageSourceOwned then
        Maybe.map deleteSource m.pageSource |> Maybe.withDefault Cmd.none

    else
        Cmd.none


{-| Settings changed into an invalid state: withdraw the pending layout and
preview so no stale result can be shown as current.
-}
invalidateLayout : Model -> ( Model, Cmd Msg )
invalidateLayout m =
    ( { m | revision = m.revision + 1, previewToken = m.previewToken + 1, previewLoading = False, layoutReady = False, layoutError = "" }
    , Cmd.batch [ Http.cancel "layout", bridge "cancelPreview" [] ]
    )


catalog : String -> Cmd Msg
catalog name =
    Http.get { url = "gang-up/" ++ name, expect = jsonExpect (Catalog name) D.value }


inspectNext : Model -> Cmd Msg
inspectNext m =
    case List.filter (\f -> isPdf f.file && f.pages == 0) m.pending |> List.head of
        Just f ->
            request "POST" "pdf/inspect" (Http.multipartBody [ Http.filePart "file" f.file ]) (jsonExpect (Inspected m.epoch f.id) (D.field "pageCount" D.int)) (Just "inspection")

        Nothing ->
            Cmd.none


intake : Bool -> List File.File -> Model -> ( Model, Cmd Msg )
intake append files m =
    if m.busy || List.isEmpty files then
        ( m, Cmd.none )

    else if m.operation == YardSign && (List.length files /= 1 || not (List.all isPdf files)) then
        ( problem "Choose one PDF for Yard Signs." m, Cmd.none )

    else if List.any (\f -> not (isPdf f || isImage f)) files then
        let
            rejected =
                List.filter (\f -> not (isPdf f || isImage f)) files |> List.map File.name

            named =
                case rejected of
                    [ one ] ->
                        one

                    first :: rest ->
                        first
                            ++ " and "
                            ++ String.fromInt (List.length rest)
                            ++ (if List.length rest == 1 then
                                    " other file"

                                else
                                    " other files"
                               )

                    [] ->
                        "This file"
        in
        ( problem (named ++ " can't be used. Choose PDF, PNG, or JPEG files.") m, Cmd.none )

    else if List.isEmpty m.files && (m.preferredTool |> Maybe.map (\op -> not (List.member op (operations (List.indexedMap (\i f -> { id = i, file = f, pages = 0 }) files))))) == Just True then
        ( problem
            (if m.preferredTool == Just Merge && List.length files < 2 && List.all isPdf files then
                "Choose at least two PDFs to combine, or select a different tool."

             else if m.preferredTool == Just ImagePdf then
                "Choose PNG or JPEG images for Images to PDF, or select a different tool."

             else if m.preferredTool == Just Split && List.length files /= 1 then
                "Choose one PDF to extract pages. To work with several PDFs, combine them first."

             else
                "Choose PDF files for this tool, or select Impose artwork to use PDFs and images together."
            )
            m
        , Cmd.none
        )

    else
        let
            selected =
                (if append then
                    m.files

                 else
                    []
                )
                    ++ List.indexedMap (\i f -> { id = m.nextId + i, file = f, pages = 0 }) files

            next =
                { m | pending = selected, attempted = selected, nextId = m.nextId + List.length files, epoch = m.epoch + 1, busy = True, progress = 0, error = "", notice = "", phase = "Checking PDFs", jobKind = "inspection", retryKind = "inspection", job = Nothing }
        in
        if List.any (\f -> isPdf f.file && f.pages == 0) selected then
            ( next, inspectNext next )

        else
            commitFiles next


{-| After a file is removed, focus moves to the next row (whose last action is
Remove), else the previous row, else Add files.
-}
removalFocus : Int -> List Selected -> String
removalFocus id files =
    let
        ids =
            List.map .id files

        position =
            ids |> List.indexedMap Tuple.pair |> List.filter (\( _, n ) -> n == id) |> List.head |> Maybe.map Tuple.first |> Maybe.withDefault -1

        neighbour =
            case List.drop (position + 1) ids |> List.head of
                Just next ->
                    Just next

                Nothing ->
                    List.drop (position - 1) ids
                        |> List.head
                        |> Maybe.andThen
                            (\previous ->
                                if position > 0 then
                                    Just previous

                                else
                                    Nothing
                            )
    in
    neighbour |> Maybe.map (\n -> "file-queue-item-" ++ String.fromInt n) |> Maybe.withDefault "add-files"


commitFiles : Model -> ( Model, Cmd Msg )
commitFiles m =
    let
        ( next, cmd ) =
            commitNewFiles m
    in
    ( next
    , Cmd.batch
        [ cmd
        , bridge "clearPageThumbnails" []
        , deleteOwnedPageSource m
        ]
    )


commitNewFiles : Model -> ( Model, Cmd Msg )
commitNewFiles m =
    let
        available =
            operations m.pending

        op =
            if (not (List.isEmpty m.files) || m.preferredTool /= Nothing) && List.member m.operation available then
                m.operation

            else
                Maybe.withDefault Impose (List.head available)

        next =
            { m | files = m.pending, pending = [], busy = False, phase = "", error = "", operation = op, pageOrder = [], pageSource = Nothing, pageThumbnails = Dict.empty, pageOrganizer = False, pageSourceOwned = False, pageLoading = False, sizeNotice = "", pageToken = m.pageToken + 1 }
    in
    if op == Impose then
        prepare
            { next
                | files =
                    if List.isEmpty m.files then
                        m.pending

                    else
                        m.files
                , pending = m.pending
                , pageOrder = m.pageOrder
            }

    else
        ( { next
            | source = Nothing
            , display = Nothing
            , layout = Nothing
            , layoutReady = False
            , pageSource = Nothing
          }
        , Cmd.batch [ deleteSourceOf m.source, bridge "clearPreviews" [] ]
        )


prepare : Model -> ( Model, Cmd Msg )
prepare m =
    let
        next =
            { m | epoch = m.epoch + 1, busy = True, phase = "Preparing artwork", progress = 0, jobKind = "prepare", retryKind = "prepare", error = "", job = Nothing, layoutReady = False }
    in
    ( next
    , request "POST"
        "gang-up/sources"
        (Http.multipartBody
            ((if List.isEmpty m.pending then
                pageOrderParts m

              else
                []
             )
                ++ List.map (\f -> Http.filePart "file" f.file)
                    (if List.isEmpty m.pending then
                        m.files

                     else
                        m.pending
                    )
            )
        )
        (expect (Created next.epoch "prepare") Ok)
        (Just "job-upload")
    )


schedule : Model -> ( Model, Cmd Msg )
schedule m =
    let
        next =
            { m | revision = m.revision + 1, layoutReady = False, layoutError = "", error = "", previewError = "", previewLoading = False, previewToken = m.previewToken + 1 }
    in
    ( next, Cmd.batch [ Http.cancel "layout", bridge "cancelPreview" [], Process.sleep 180 |> Task.perform (\_ -> LayoutDue next.revision) ] )


preview : Model -> ( Model, Cmd Msg )
preview m =
    case ( m.source, m.layout ) of
        ( Just source, Just layout ) ->
            let
                token =
                    m.previewToken + 1

                pages =
                    (I.pagesForSheet layout m.sheet m.back
                        ++ (if layout.duplex /= Nothing then
                                [ False, True ] |> List.filterMap (\back -> I.pageNumber layout m.sheet back (Maybe.withDefault 0 m.selectedImpression))

                            else
                                []
                           )
                    )
                        |> (\xs ->
                                if List.member m.selectedPage xs then
                                    xs

                                else
                                    xs ++ [ m.selectedPage ]
                           )
                        |> List.foldl
                            (\page xs ->
                                if List.member page xs then
                                    xs

                                else
                                    xs ++ [ page ]
                            )
                            []
            in
            ( { m | previewToken = token, previewLoading = True, previewError = "" }
            , bridge "preview" [ ( "token", E.int token ), ( "source", E.string source.sourceId ), ( "pages", E.list E.int pages ), ( "bleed", Maybe.map E.float layout.sourceBleedOverride |> Maybe.withDefault E.null ) ]
            )

        _ ->
            ( m, Cmd.none )


validSetup : Model -> Bool
validSetup m =
    m.chosenWidth && m.chosenHeight && Dict.isEmpty (Dict.filter (\k value -> String.startsWith "invalid:" k && value /= "") m.drafts) && quantitiesValid m


{-| A numeric setup field: its accepted range and how a parsed value changes
the layout request.
-}
type alias NumberField =
    { parse : String -> Result String Float, apply : Float -> A.LayoutRequest }


numberField : String -> A.LayoutRequest -> Maybe NumberField
numberField key r =
    let
        decimal low high apply =
            Just { parse = V.number low high, apply = apply }

        wholeNumber low high apply =
            Just { parse = V.whole low high >> Result.map toFloat, apply = apply }

        cut =
            r.finishedCutSize

        sheet =
            r.parentSheetSize

        gutter =
            r.gutter

        manual =
            Maybe.withDefault { rows = 1, columns = 1, rotationDegrees = 0, margins = Nothing } r.manual

        margins =
            Maybe.withDefault { top = 0, right = 0, bottom = 0, left = 0 } manual.margins

        withMargins next =
            { r | manual = Just { manual | margins = Just next } }
    in
    case key of
        "finished-width" ->
            decimal 0.01 100 (\n -> { r | finishedCutSize = { cut | width = n }, finishedSizeMode = A.FinishedSizeModeCommon })

        "finished-height" ->
            decimal 0.01 100 (\n -> { r | finishedCutSize = { cut | height = n }, finishedSizeMode = A.FinishedSizeModeCommon })

        "sheet-width" ->
            decimal 0.01 100 (\n -> { r | parentSheetSize = { sheet | width = n } })

        "sheet-height" ->
            decimal 0.01 100 (\n -> { r | parentSheetSize = { sheet | height = n } })

        "gutter-horizontal" ->
            decimal 0 100 (\n -> { r | gutter = { gutter | horizontal = n } })

        "gutter-vertical" ->
            decimal 0 100 (\n -> { r | gutter = { gutter | vertical = n } })

        "margin-top" ->
            decimal 0 100 (\n -> withMargins { margins | top = n })

        "margin-right" ->
            decimal 0 100 (\n -> withMargins { margins | right = n })

        "margin-bottom" ->
            decimal 0 100 (\n -> withMargins { margins | bottom = n })

        "margin-left" ->
            decimal 0 100 (\n -> withMargins { margins | left = n })

        "created-bleed" ->
            decimal 0.001 1 (\n -> { r | createdBleedAmount = n })

        "source-bleed" ->
            decimal 0.001 1 (\n -> { r | sourceBleedOverride = Just n })

        "rows" ->
            wholeNumber 1 100 (\n -> { r | manual = Just { manual | rows = round n } })

        "columns" ->
            wholeNumber 1 100 (\n -> { r | manual = Just { manual | columns = round n } })

        "copies" ->
            wholeNumber 1 10000 (\n -> withQuantities (List.repeat (List.length (I.quantities r)) (round n)) r)

        _ ->
            Nothing


{-| Unknown keys are ignored, so a misspelled field cannot change another
setting.
-}
setNumber : String -> String -> Model -> ( Model, Cmd Msg )
setNumber key draft m =
    case numberField key m.request of
        Nothing ->
            ( m, Cmd.none )

        Just spec ->
            let
                drafts =
                    Dict.insert key draft m.drafts

                finished =
                    List.member key [ "finished-width", "finished-height" ]
            in
            case spec.parse draft of
                Err issue ->
                    invalidateLayout { m | drafts = Dict.insert ("invalid:" ++ key) issue drafts }

                Ok n ->
                    schedule
                        { m
                            | request = spec.apply n
                            , sizeNotice =
                                if finished then
                                    ""

                                else
                                    m.sizeNotice
                            , drafts = Dict.remove ("invalid:" ++ key) drafts
                            , chosenWidth = m.chosenWidth || key == "finished-width"
                            , chosenHeight = m.chosenHeight || key == "finished-height"
                        }


withQuantities : List Int -> A.LayoutRequest -> A.LayoutRequest
withQuantities qs r =
    { r | impressionQuantities = Just qs, quantityRequested = List.sum qs }


currentFit : Model -> A.ArtworkFit
currentFit m =
    Maybe.withDefault { mode = A.ArtworkFitModeContain, position = { x = 0.5, y = 0.5 } } m.request.artworkFit


updateOverride : Model -> (A.PageOverride -> A.PageOverride) -> A.LayoutRequest
updateOverride m change =
    let
        r =
            m.request

        old =
            List.filter (\p -> p.pageNumber == m.selectedPage) r.pageOverrides |> List.head |> Maybe.withDefault { pageNumber = m.selectedPage, rotationDegrees = 0, finishedCutSize = Nothing, artworkFit = Nothing }
    in
    { r | pageOverrides = List.filter (\p -> p.pageNumber /= m.selectedPage) r.pageOverrides ++ [ change old ] }


update : Msg -> Model -> ( Model, Cmd Msg )
update msg before =
    let
        ( next, cmd ) =
            updateTool msg before
    in
    if before.busy && not next.busy then
        -- Busy controls are natively disabled, so a focused control loses focus
        -- when work starts. Return it to a rendered control when work ends.
        ( { next | focusAfter = "" }, Cmd.batch [ cmd, focusCommand "restoreFocus" (focusTarget before next) ] )

    else
        ( next, cmd )


{-| Where keyboard focus belongs after work ends, if the focused control
disappeared or was disabled while busy.
-}
focusTarget : Model -> Model -> String
focusTarget before m =
    if m.focusAfter /= "" then
        m.focusAfter

    else if List.isEmpty m.files then
        "browse-files"

    else if m.pageOrganizer then
        "page-organizer-title"

    else
        case m.operation of
            Impose ->
                if m.source == Nothing then
                    if m.error /= "" && m.retryKind == "" then
                        "choose-different-files"

                    else
                        "retry-preparation"

                else if before.jobKind == "export" && m.step == 2 then
                    "download-imposed-pdf"

                else
                    "setup-tab-" ++ String.fromInt m.step

            YardSign ->
                if before.jobKind == "export" then
                    "yard-download"

                else
                    "replace-pdf"

            _ ->
                if before.jobKind == "export" then
                    "export-submit"

                else
                    "add-files"


updateTool : Msg -> Model -> ( Model, Cmd Msg )
updateTool msg before =
    let
        ( after, cmd ) =
            updateWorkflow msg before

        ( next, proofCmd ) =
            syncYardProof msg before after
    in
    if before.operation /= YardSign && next.operation == YardSign then
        let
            ( checked, statusCmd ) =
                checkConnector next
        in
        ( checked, Cmd.batch [ cmd, proofCmd, statusCmd ] )

    else if next.operation /= YardSign then
        ( { next | connector = NotChecked, connectorToken = before.connectorToken, delivery = "" }, Cmd.batch [ cmd, proofCmd ] )

    else if next.delivery /= "" && (List.map .id next.files /= List.map .id before.files || yardDimensions next /= yardDimensions before || next.yardMode /= before.yardMode) then
        ( { next | delivery = "" }, Cmd.batch [ cmd, proofCmd ] )

    else
        ( next, Cmd.batch [ cmd, proofCmd ] )


connectorRequest : String -> String -> Http.Body -> Http.Expect Msg -> Float -> Cmd Msg
connectorRequest method path body response timeout =
    Http.request { method = method, url = "http://127.0.0.1:43127" ++ path, headers = [ Http.header "X-Pdf-Tools" "versaworks" ], body = body, expect = response, timeout = Just timeout, tracker = Nothing }


checkConnector : Model -> ( Model, Cmd Msg )
checkConnector m =
    let
        token =
            m.connectorToken + 1
    in
    ( { m | connector = Checking, connectorToken = token }, connectorRequest "GET" "/status" Http.emptyBody (Http.expectJson (ConnectorStatus token) (D.field "available" D.bool)) 4000 )


syncYardProof : Msg -> Model -> Model -> ( Model, Cmd Msg )
syncYardProof msg before after =
    let
        file m =
            if m.operation == YardSign then
                List.head m.files

            else
                Nothing

        old =
            before.yardProof

        proof =
            after.yardProof

        token =
            old.token + 1

        retry =
            case msg of
                RetryYardProof ->
                    True

                _ ->
                    False
    in
    if Maybe.map .id (file before) /= Maybe.map .id (file after) || retry then
        ( { after
            | yardProof =
                { emptyYardProof
                    | session = token
                    , token = token
                    , page =
                        if retry then
                            old.page

                        else
                            1
                }
          }
        , Cmd.batch
            [ bridge "resetYardProof" []
            , Maybe.map deleteSource old.source |> Maybe.withDefault Cmd.none
            , file after |> Maybe.map (\f -> request "POST" "api/yard-sign/sources" (Http.multipartBody [ Http.filePart "file" f.file ]) (jsonExpect (YardSource token) (D.field "sourceId" D.string)) Nothing) |> Maybe.withDefault Cmd.none
            ]
        )

    else if after.operation == YardSign && (proof.source /= old.source || proof.page /= old.page || yardDimensions before /= yardDimensions after || before.yardMode /= after.yardMode) then
        let
            ( w, h ) =
                yardDimensions after

            render id =
                bridge "yardPreview" [ ( "source", E.string id ), ( "pages", E.list E.int [ proof.page ] ), ( "token", E.int token ), ( "settings", E.object [ ( "width", E.string w ), ( "height", E.string h ), ( "mode", E.string after.yardMode ) ] ) ]
        in
        ( { after
            | yardProof =
                { proof
                    | token = token
                    , url = ""
                    , error =
                        if proof.source == Nothing then
                            proof.error

                        else
                            ""
                }
          }
        , if validYardSettings after then
            Maybe.map render proof.source |> Maybe.withDefault Cmd.none

          else
            bridge "cancelPreview" []
        )

    else
        ( after, Cmd.none )


updateWorkflow : Msg -> Model -> ( Model, Cmd Msg )
updateWorkflow msg m =
    let
        ( updated, updateCmd ) =
            updateInternal msg m

        ( next, toastCmd ) =
            notify msg m updated

        cmd =
            Cmd.batch [ updateCmd, toastCmd ]
    in
    ( next
    , if next.epoch /= m.epoch then
        Cmd.batch [ bridge "identity" [ ( "token", E.int next.epoch ) ], cmd ]

      else
        cmd
    )


notify : Msg -> Model -> Model -> ( Model, Cmd Msg )
notify msg before next =
    let
        newFeedback =
            case msg of
                Saved _ _ ->
                    True

                Submit ->
                    True

                Save _ ->
                    True

                ApplySaved _ _ ->
                    True

                Cancel ->
                    True

                _ ->
                    False

        changed =
            if next.error /= "" && (next.error /= before.error || newFeedback) then
                Just ( "error", next.error )

            else if next.previewError /= "" && next.previewError /= before.previewError then
                Just ( "preview", next.previewError )

            else if next.notice /= "" && (next.notice /= before.notice || newFeedback) then
                Just
                    ( if String.startsWith "Cancelled" next.notice then
                        "cancel"

                      else
                        "notice"
                    , next.notice
                    )

            else
                Nothing
    in
    case changed of
        Just ( kind, message ) ->
            ( { next | toast = Just { id = next.nextToastId, message = message, kind = kind, retry = kind /= "notice" && next.retryKind /= "" }, nextToastId = next.nextToastId + 1 }
            , if kind == "notice" then
                Process.sleep 6000 |> Task.perform (\_ -> DismissToast next.nextToastId)

              else
                Cmd.none
            )

        Nothing ->
            ( { next
                | toast =
                    next.toast
                        |> Maybe.andThen
                            (\toast ->
                                if (toast.kind == "error" && next.error == "") || (toast.kind == "preview" && next.previewError == "") || (List.member toast.kind [ "notice", "cancel" ] && next.notice == "") then
                                    Nothing

                                else
                                    Just toast
                            )
              }
            , Cmd.none
            )


updateInternal : Msg -> Model -> ( Model, Cmd Msg )
updateInternal msg m =
    case msg of
        DismissToast id ->
            ( { m
                | toast =
                    m.toast
                        |> Maybe.andThen
                            (\toast ->
                                if toast.id == id then
                                    Nothing

                                else
                                    Just toast
                            )
              }
            , Cmd.none
            )

        Uploaded progress ->
            if m.busy then
                case progress of
                    Http.Sending info ->
                        ( { m | progress = min 20 (round (20 * toFloat info.sent / toFloat (max 1 info.size))) }, Cmd.none )

                    _ ->
                        ( m, Cmd.none )

            else
                ( m, Cmd.none )

        Discarded id result ->
            ( m, Cmd.batch [ deleteJob id, deleteSourceOf (Result.toMaybe result) ] )

        NoOp ->
            ( m, Cmd.none )

        Browse append ->
            if m.busy then
                ( m, Cmd.none )

            else if m.operation == YardSign then
                ( m, File.Select.file [ "application/pdf" ] (\file -> Picked False file []) )

            else
                ( m
                , File.Select.files
                    (if List.isEmpty m.files && m.preferredTool /= Nothing then
                        case m.operation of
                            ImagePdf ->
                                [ "image/png", "image/jpeg" ]

                            Impose ->
                                [ "application/pdf", "image/png", "image/jpeg" ]

                            _ ->
                                [ "application/pdf" ]

                     else
                        [ "application/pdf", "image/png", "image/jpeg" ]
                    )
                    (Picked append)
                )

        OpenPages ->
            openPages m

        ClosePages ->
            let
                ( next, cmd ) =
                    if m.busy then
                        updateWorkflow Cancel m

                    else
                        ( m, Cmd.none )

                closed =
                    { next | pageOrganizer = False, pageThumbnails = Dict.empty, pageToken = m.pageToken + 1, pageLoading = False, pageError = "" }

                ( restored, layoutCommand ) =
                    if closed.operation == Impose && closed.source /= Nothing && not closed.layoutReady then
                        schedule closed

                    else
                        ( closed, Cmd.none )
            in
            ( restored
            , Cmd.batch
                [ cmd
                , layoutCommand
                , bridge "clearPageThumbnails" []
                , bridge "focus"
                    [ ( "id"
                      , E.string
                            (if m.operation == Impose then
                                "organize-toolbar"

                             else
                                "organize-files"
                            )
                      )
                    ]
                ]
            )

        ApplyPageOrder ->
            applyPageOrder m

        PageBatch batch ->
            pageThumbnails { m | pageBatch = clamp 0 (max 0 ((O.count m - 1) // 12)) batch }

        PagePosition value ->
            ( { m | pagePosition = value }, Cmd.none )

        PageSelected page ->
            ( { m | pageSelected = page, pagePosition = m.pageDraft |> List.indexedMap Tuple.pair |> List.filter (\( _, p ) -> p == page) |> List.head |> Maybe.map (Tuple.first >> (+) 1 >> String.fromInt) |> Maybe.withDefault "1" }, Cmd.none )

        MovePage ->
            case String.toInt m.pagePosition of
                Just position ->
                    if position < 1 || position > O.count m || m.busy then
                        ( m, Cmd.none )

                    else
                        let
                            without =
                                List.filter ((/=) m.pageSelected) m.pageDraft
                        in
                        let
                            ( next, cmd ) =
                                pageThumbnails { m | pageDraft = List.take (position - 1) without ++ [ m.pageSelected ] ++ List.drop (position - 1) without, pageBatch = (position - 1) // 12 }
                        in
                        ( next, Cmd.batch [ cmd, bridge "focus" [ ( "id", E.string ("organized-pages-item-" ++ String.fromInt m.pageSelected) ) ] ] )

                Nothing ->
                    ( m, Cmd.none )

        PageCommand action ->
            if m.busy then
                ( m, Cmd.none )

            else
                pageThumbnails
                    { m
                        | pageDraft =
                            if action == "reverse" then
                                List.reverse m.pageDraft

                            else
                                O.identity m
                        , pageBatch = 0
                        , pageOrderState = Reorderable.initial
                    }

        PageOrderChanged change ->
            let
                result =
                    Reorderable.apply change m.pageOrderState
            in
            case result.order of
                Nothing ->
                    ( { m | pageOrderState = result.state }, Cmd.none )

                Just ids ->
                    let
                        moved =
                            List.filterMap String.toInt ids
                    in
                    if m.busy || List.sort moved /= List.sort (O.visible m) then
                        ( m, Cmd.none )

                    else
                        let
                            ( next, cmd ) =
                                pageThumbnails { m | pageDraft = List.take (m.pageBatch * 12) m.pageDraft ++ moved ++ List.drop ((m.pageBatch + 1) * 12) m.pageDraft, pageOrderState = result.state }
                        in
                        ( next, Cmd.batch [ cmd, Reorderable.focus "organized-pages" change (\_ -> NoOp) ] )

        RetryYardProof ->
            ( m, Cmd.none )

        YardPage page ->
            let
                proof =
                    m.yardProof
            in
            ( { m | yardProof = { proof | page = clamp 1 (max 1 (O.count m)) page } }, Cmd.none )

        YardSource session result ->
            let
                proof =
                    m.yardProof
            in
            if m.operation /= YardSign || proof.session /= session then
                ( m, Result.toMaybe result |> Maybe.map deleteSource |> Maybe.withDefault Cmd.none )

            else
                case result of
                    Ok id ->
                        ( { m | yardProof = { proof | source = Just id } }, bridge "yardSource" [ ( "id", E.string id ) ] )

                    Err err ->
                        ( { m | yardProof = { proof | error = Failure.withFile (singleFileName m.files) err } }, Cmd.none )

        WorkspacePrepared epoch result ->
            case result of
                Ok ( id, count ) ->
                    if epoch /= m.epoch || not m.pageOrganizer then
                        ( m, deleteSource id )

                    else if count /= O.count m then
                        ( { m | busy = False, pageError = "The page count changed. Replace the files and try again." }, deleteSource id )

                    else
                        let
                            ( next, cmd ) =
                                pageThumbnails { m | pageSource = Just id, pageSourceOwned = True, pageSourceOrder = O.identity m, busy = False, phase = "", job = Nothing, error = "" }
                        in
                        ( next, Cmd.batch [ cmd, deleteJobOf m.job ] )

                Err err ->
                    if epoch /= m.epoch then
                        ( m, Cmd.none )

                    else
                        ( { m | busy = False, pageLoading = False, pageError = Failure.message err }, Cmd.none )

        OrderedSource epoch result ->
            case result of
                Ok source ->
                    if epoch /= m.epoch then
                        ( m, deleteSource source.sourceId )

                    else
                        let
                            r =
                                O.remapRequest (O.order m) m.pageDraft m.request |> I.bindSource source

                            ( next, cmd ) =
                                schedule { m | source = Just source, request = r, pageOrder = m.pageDraft, autoFinishedSize = False, pageOrganizer = False, pageSource = Nothing, pageThumbnails = Dict.empty, busy = False, job = Nothing, phase = "", selectedPage = 1, selectedImpression = Nothing, sheet = 0, back = False, quantityDrafts = Dict.empty, repeatSingle = [], repeatDouble = [], notice = "Page order updated for all tools.", retryKind = "" }
                        in
                        ( next, Cmd.batch [ cmd, bridge "clearPageThumbnails" [], bridge "focus" [ ( "id", E.string "organize-toolbar" ) ], bridge "source" [ ( "id", E.string source.sourceId ) ], deleteSourceOf m.source ] )

                Err err ->
                    if epoch /= m.epoch then
                        ( m, Cmd.none )

                    else
                        ( { m | busy = False, pageError = Failure.message err, phase = "" }, Cmd.none )

        WorkspaceDiscarded id result ->
            ( m, Cmd.batch [ deleteJob id, Result.toMaybe result |> Maybe.map deleteSource |> Maybe.withDefault Cmd.none ] )

        SetWorkspaceMenu open ->
            ( { m | workspaceMenu = open }, Cmd.none )

        SetPresetsOpen open ->
            ( { m | presetsOpen = open, dropdowns = Dict.empty }, Cmd.none )

        WorkspaceAction action ->
            let
                next =
                    { m | workspaceMenu = False }
            in
            case action of
                "add" ->
                    updateWorkflow (Browse True) next

                "replace" ->
                    updateWorkflow (Browse False) next

                "pages" ->
                    updateWorkflow OpenPages next

                "clear" ->
                    if m.busy then
                        ( next, Cmd.none )

                    else
                        updateWorkflow (OpenDialog "clear") next

                _ ->
                    ( next, Cmd.none )

        Picked append first rest ->
            intake append (first :: rest) m

        Dropped files ->
            intake (m.operation /= YardSign && not (List.isEmpty m.files)) files m

        Inspected epoch id result ->
            if epoch /= m.epoch then
                ( m, Cmd.none )

            else
                case result of
                    Err err ->
                        ( failed "inspection" (fileName m id) err { m | busy = False, phase = "" }, Cmd.none )

                    Ok count ->
                        let
                            next =
                                { m
                                    | pending =
                                        List.map
                                            (\f ->
                                                if f.id == id then
                                                    { f | pages = count }

                                                else
                                                    f
                                            )
                                            m.pending
                                }
                        in
                        if List.any (\f -> isPdf f.file && f.pages == 0) next.pending then
                            ( next, inspectNext next )

                        else
                            commitFiles next

        Remove id ->
            let
                files =
                    List.filter (\f -> f.id /= id) m.files
            in
            if m.busy then
                ( m, Cmd.none )

            else if List.isEmpty files then
                updateWorkflow Clear m

            else
                let
                    neighbour =
                        removalFocus id m.files

                    ( next, cmd ) =
                        commitFiles { m | pending = files, attempted = files }
                in
                if next.busy then
                    ( { next | focusAfter = neighbour }, cmd )

                else
                    ( next, Cmd.batch [ cmd, focusCommand "focus" neighbour ] )

        Reordered change ->
            if m.busy then
                ( m, Cmd.none )

            else
                let
                    result =
                        Reorderable.apply change m.fileOrder
                in
                case result.order of
                    Nothing ->
                        ( { m | fileOrder = result.state }, Cmd.none )

                    Just order ->
                        if List.sort order /= List.sort (List.map (.id >> String.fromInt) m.files) then
                            ( m, Cmd.none )

                        else
                            let
                                files =
                                    List.concatMap (\id -> List.filter (\f -> String.fromInt f.id == id) m.files) order

                                ( next, cmd ) =
                                    commitFiles { m | pending = files, attempted = files, fileOrder = result.state }
                            in
                            ( next, Cmd.batch [ cmd, Reorderable.focus "file-queue" change (\_ -> NoOp) ] )

        ChooseTool op ->
            if List.isEmpty m.files && not m.busy then
                ( { m | operation = op, preferredTool = Just op, error = "", toast = Nothing }, bridge "focus" [ ( "id", E.string "browse-files" ) ] )

            else
                ( m, Cmd.none )

        Switch op ->
            if m.busy || m.pageOrganizer || op == m.operation then
                ( m, Cmd.none )

            else
                let
                    next =
                        { m | operation = op, presetsOpen = False, dropdowns = Dict.empty, error = "", notice = "", epoch = m.epoch + 1, revision = m.revision + 1, previewToken = m.previewToken + 1, selectedImpression = Nothing }

                    ( updated, cmd ) =
                        if op == Impose then
                            prepare next

                        else
                            ( { next
                                | source = Nothing
                                , display = Nothing
                                , layout = Nothing
                                , layoutReady = False
                                , pageSource =
                                    if m.pageSourceOwned then
                                        m.pageSource

                                    else
                                        Nothing
                              }
                            , Cmd.batch
                                [ Http.cancel "layout"
                                , bridge "clearPreviews" []
                                , bridge "clearPageThumbnails" []
                                , deleteSourceOf m.source
                                ]
                            )
                in
                ( updated, Cmd.batch [ bridge "workspaceTransition" [], cmd ] )

        Field key value ->
            field key value m

        DropdownChanged key previous change ->
            let
                next =
                    { m | dropdowns = Dict.singleton key change.state }

                ( updated, command ) =
                    if change.value == previous then
                        ( next, Cmd.none )

                    else if key == "tool" then
                        operations m.files
                            |> List.filter (\op -> operationLabel op == change.value)
                            |> List.head
                            |> Maybe.map (\op -> updateInternal (Switch op) { next | dropdowns = Dict.empty })
                            |> Maybe.withDefault ( next, Cmd.none )

                    else if key == "apply-preset" then
                        updateInternal (ApplyPreset change.value) next

                    else
                        field key change.value next
            in
            ( updated, Cmd.batch [ command, View.revealDropdown key updated ] )

        SelectImpression index page ->
            if m.operation == Impose && page >= 1 && page <= Maybe.withDefault 0 m.request.sourcePageCount then
                let
                    next =
                        { m | selectedPage = page, selectedImpression = Just index }

                    missingPair =
                        case ( m.layout, m.display ) of
                            ( Just l, Just display ) ->
                                l.duplex
                                    /= Nothing
                                    && ([ False, True ] |> List.filterMap (\back -> I.pageNumber l m.sheet back index) |> List.any (\n -> not (Dict.member n display.urls)))

                            _ ->
                                False
                in
                if missingPair then
                    preview next

                else
                    ( next, Cmd.none )

            else
                ( m, Cmd.none )

        RotateArtwork page rotation ->
            if m.busy || m.operation /= Impose || page < 1 || page > Maybe.withDefault 0 m.request.sourcePageCount || not (List.member rotation [ 0, 90, 180, 270 ]) then
                ( m, Cmd.none )

            else
                let
                    ( next, cmd ) =
                        schedule { m | request = updateOverride { m | selectedPage = page } (\p -> { p | rotationDegrees = rotation }), artworkMenu = Nothing }
                in
                ( next, Cmd.batch [ cmd, bridge "closeArtworkMenu" [] ] )

        Quantity index value ->
            let
                drafts =
                    Dict.insert index value m.quantityDrafts

                qs =
                    I.quantities m.request
                        |> List.indexedMap
                            (\i n ->
                                if i == index then
                                    String.toInt value |> Maybe.withDefault n

                                else
                                    n
                            )
            in
            if Result.toMaybe (V.whole 0 10000 value) == Nothing then
                invalidateLayout { m | quantityDrafts = drafts }

            else
                schedule { m | quantityDrafts = drafts, request = withQuantities qs m.request }

        SetStep step ->
            if step >= 0 && step <= 2 then
                ( { m | step = step, rail = "setup", dropdowns = Dict.empty }, bridge "focus" [ ( "id", E.string ("setup-tab-" ++ String.fromInt step) ) ] )

            else
                ( m, Cmd.none )

        SetRail rail ->
            if List.member rail [ "setup", "preview" ] then
                ( { m | rail = rail, dropdowns = Dict.empty }, bridge "focus" [ ( "id", E.string ("gang-" ++ rail ++ "-tab") ) ] )

            else
                ( m, Cmd.none )

        Toggle key ->
            toggle key m

        OpenDialog name ->
            ( { m
                | dialog = name
                , rangeChecked = False
                , rangeDraft =
                    if name == "range" then
                        (if m.operation == Split then
                            m.extractPages

                         else
                            m.imagePages
                        )
                            |> (\v ->
                                    if v == "all" then
                                        "1"

                                    else
                                        v
                               )

                    else
                        m.rangeDraft
                , quantitySnapshot =
                    if name == "quantities" then
                        Just { impressionQuantities = m.request.impressionQuantities, quantityRequested = m.request.quantityRequested, drafts = m.quantityDrafts }

                    else
                        Nothing
              }
            , bridge "dialog" [ ( "id", E.string "workspace-dialog" ) ]
            )

        CheckRange ->
            ( { m | rangeChecked = True }, Cmd.none )

        CloseDialog ->
            dismissDialog m

        DoneDialog ->
            if m.dialog == "quantities" && not (Dict.isEmpty (Dict.filter (\_ v -> Result.toMaybe (V.whole 0 10000 v) == Nothing) m.quantityDrafts)) then
                ( m, Cmd.none )

            else
                ( { m | dialog = "", quantitySnapshot = Nothing }, bridge "closeDialog" [] )

        ApplyDialog ->
            applyDialog m

        Clear ->
            let
                ( fresh, _ ) =
                    init m.theme
            in
            ( { fresh | yardProof = { emptyYardProof | token = m.yardProof.token }, epoch = m.epoch + 1, revision = m.revision + 1, previewToken = m.previewToken + 1, presets = m.presets, recent = m.recent, nextToastId = m.nextToastId }
            , Cmd.batch
                [ Http.cancel "inspection"
                , Http.cancel "layout"
                , bridge "clearPreviews" []
                , bridge "clearPageThumbnails" []
                , deleteOwnedPageSource m
                , deleteSourceOf m.source
                ]
            )

        Cancel ->
            if m.sending then
                ( m, Cmd.none )

            else
                let
                    firstCheck =
                        List.isEmpty m.files
                in
                ( { m
                    | epoch = m.epoch + 1
                    , revision = m.revision + 1
                    , previewToken = m.previewToken + 1
                    , previewLoading = False
                    , pageToken = m.pageToken + 1
                    , pageLoading = False
                    , busy = False
                    , job = Nothing
                    , phase = ""
                    , notice =
                        if firstCheck then
                            "Cancelled."

                        else
                            "Cancelled. Your files and settings are retained."
                    , retryKind =
                        if firstCheck then
                            ""

                        else
                            m.retryKind
                  }
                , Cmd.batch [ Http.cancel "inspection", Http.cancel "job-upload", Http.cancel "layout", bridge "cancelPreview" [], Maybe.map (discardJob m.jobKind) m.job |> Maybe.withDefault Cmd.none ]
                )

        Retry ->
            if m.retryKind == "rename" then
                updateWorkflow (Save "rename-preset") m

            else if String.startsWith "catalog:" m.retryKind then
                ( { m | error = "", retryKind = "" }, catalog (String.dropLeft 8 m.retryKind) )

            else if String.startsWith "save:" m.retryKind then
                save (String.dropLeft 5 m.retryKind) m

            else if m.retryKind == "inspection" then
                let
                    next =
                        { m | pending = m.attempted, epoch = m.epoch + 1, busy = True, progress = 0, phase = "Checking PDFs", jobKind = "inspection", error = "" }
                in
                if List.any (\f -> isPdf f.file && f.pages == 0) next.pending then
                    ( next, inspectNext next )

                else
                    commitFiles next

            else if m.retryKind == "pages" then
                openPages { m | pageSource = Nothing }

            else if m.retryKind == "page-order" then
                updateWorkflow ApplyPageOrder m

            else if m.retryKind == "prepare" then
                prepare m

            else if m.retryKind == "preview" then
                preview m

            else if m.retryKind == "layout" then
                schedule m

            else if m.retryKind == "export" then
                submit m

            else if m.operation == Impose && m.source == Nothing && not m.busy && not (List.isEmpty m.files) then
                -- The Retry preparation action in an unprepared Impose workspace.
                prepare m

            else
                ( m, Cmd.none )

        RetryPreview ->
            if m.busy then
                ( m, Cmd.none )

            else
                preview m

        CheckConnector ->
            if m.operation == YardSign && m.connector /= Checking && not m.busy then
                checkConnector m

            else
                ( m, Cmd.none )

        ConnectorStatus token result ->
            if m.operation /= YardSign || token /= m.connectorToken || m.connector /= Checking then
                ( m, Cmd.none )

            else
                ( { m
                    | connector =
                        case result of
                            Ok True ->
                                Available

                            Ok False ->
                                Unavailable "VersaWorks input folder unavailable. Check the printer setup."

                            Err _ ->
                                Unavailable "Cannot confirm VersaWorks availability. Check that the local connector is running."
                  }
                , Cmd.none
                )

        SendYard ->
            if canSendYard m then
                submitTo VersaWorks m

            else
                ( m, Cmd.none )

        YardSent epoch result ->
            if epoch /= m.epoch || not m.sending then
                ( m, Cmd.none )

            else
                case result of
                    Ok filename ->
                        ( { m | busy = False, sending = False, phase = "", delivery = "Sent to VersaWorks: " ++ filename }, Cmd.none )

                    Err _ ->
                        ( { m | busy = False, sending = False, phase = "", connector = Unavailable "VersaWorks didn't confirm the job. Check its queue, then retry detection.", delivery = "Delivery not confirmed. Check the VersaWorks queue before sending again." }, Cmd.none )

        YardExported epoch destination name result ->
            if epoch /= m.epoch || not m.busy || m.sending || m.operation /= YardSign then
                ( m, Cmd.none )

            else
                case result of
                    Err e ->
                        if destination == VersaWorks then
                            ( { m | busy = False, phase = "", delivery = "PDF export failed. Nothing was sent. " ++ Failure.withFile (singleFileName m.files) e }, Cmd.none )

                        else
                            ( failed "export" (singleFileName m.files) e { m | busy = False, phase = "" }, Cmd.none )

                    Ok bytes ->
                        if destination == VersaWorks then
                            ( { m | sending = True, phase = "Sending to VersaWorks" }, connectorRequest "POST" "/jobs" (Http.bytesBody "application/pdf" bytes) (Http.expectJson (YardSent epoch) (D.field "filename" D.string)) 60000 )

                        else
                            ( { m | busy = False, phase = "", notice = name ++ " was sent to your browser." }, File.Download.bytes name "application/pdf" bytes )

        Submit ->
            submit m

        Created epoch kind result ->
            case result of
                Ok id ->
                    if epoch /= m.epoch then
                        ( m, discardJob kind (String.trim id) )

                    else
                        ( { m | job = Just (String.trim id), jobKind = kind }, Task.perform (\_ -> Poll epoch (String.trim id)) (Task.succeed ()) )

                Err err ->
                    if epoch == m.epoch then
                        ( failed m.retryKind (singleFileName (jobFiles m)) err { m | busy = False, phase = "" }, Cmd.none )

                    else
                        ( m, Cmd.none )

        Poll epoch id ->
            if epoch /= m.epoch then
                ( m, Cmd.none )

            else
                ( m, Http.get { url = "jobs/" ++ id, expect = expect (Polled epoch id) Ok } )

        Polled epoch id result ->
            if epoch /= m.epoch then
                ( m, Cmd.none )

            else
                case result of
                    Err err ->
                        ( failed m.retryKind Nothing err { m | busy = False, job = Nothing }, deleteJob id )

                    Ok raw ->
                        let
                            status =
                                Job.parse raw
                        in
                        if status.state == "done" then
                            if m.jobKind == "prepare" then
                                ( m, Http.get { url = "jobs/" ++ id ++ "/download", expect = jsonExpect (Prepared epoch) A.preparedSourceResponseDecoder } )

                            else if m.jobKind == "pages" then
                                ( m, Http.get { url = "jobs/" ++ id ++ "/download", expect = jsonExpect (WorkspacePrepared epoch) workspaceDecoder } )

                            else
                                ( { m | progress = 100, phase = "Downloading", error = "" }
                                , bridge "download" [ ( "token", E.int m.epoch ), ( "url", E.string ("jobs/" ++ id ++ "/download") ), ( "filename", E.string status.filename ) ]
                                )

                        else if status.state == "error" then
                            ( { m
                                | busy = False
                                , error = Failure.job status.error
                                , retryKind =
                                    -- A job that explains its failure failed on the input; an
                                    -- unexplained failure may succeed when repeated.
                                    if String.trim status.error == "" then
                                        m.retryKind

                                    else
                                        ""
                                , job = Nothing
                              }
                            , deleteJob id
                            )

                        else if not (List.member status.state [ "queued", "running" ]) then
                            ( failed m.retryKind Nothing Failure.Unreadable { m | busy = False, job = Nothing }, deleteJob id )

                        else
                            ( { m | progress = status.percent, phase = status.stage }, Process.sleep 300 |> Task.perform (\_ -> Poll epoch id) )

        Prepared epoch result ->
            case result of
                Ok source ->
                    if epoch /= m.epoch then
                        ( m, deleteSource source.sourceId )

                    else
                        let
                            r =
                                I.bindSource source m.request

                            autoWidth =
                                m.autoFinishedSize || (not m.chosenWidth && not (Dict.member "finished-width" m.drafts))

                            autoHeight =
                                m.autoFinishedSize || (not m.chosenHeight && not (Dict.member "finished-height" m.drafts))

                            detectedSize =
                                I.detectedFinishedSize source.analysis

                            size =
                                { width =
                                    if autoWidth then
                                        detectedSize.width

                                    else
                                        r.finishedCutSize.width
                                , height =
                                    if autoHeight then
                                        detectedSize.height

                                    else
                                        r.finishedCutSize.height
                                }

                            next =
                                { m
                                    | files =
                                        if List.isEmpty m.pending then
                                            m.files

                                        else
                                            m.pending
                                    , pageOrder =
                                        if List.isEmpty m.pending then
                                            m.pageOrder

                                        else
                                            []
                                    , pending = []
                                    , source = Just source
                                    , request = { r | finishedCutSize = size }
                                    , chosenWidth = m.chosenWidth || autoWidth
                                    , chosenHeight = m.chosenHeight || autoHeight
                                    , busy = False
                                    , error = ""
                                    , job = Nothing
                                    , selectedPage = 1
                                    , selectedImpression = Nothing
                                    , sheet = 0
                                    , back = False
                                    , quantityDrafts = Dict.empty
                                }

                            ( scheduled, cmd ) =
                                schedule next
                        in
                        ( scheduled, Cmd.batch [ cmd, bridge "source" [ ( "id", E.string source.sourceId ) ], deleteJobOf m.job, deleteSourceOf m.source ] )

                Err err ->
                    if epoch == m.epoch then
                        ( failed "prepare" Nothing err { m | busy = False }, Cmd.none )

                    else
                        ( m, Cmd.none )

        LayoutDue revision ->
            if revision /= m.revision || m.operation /= Impose || m.source == Nothing || not (Dict.isEmpty (Dict.filter (\key _ -> String.startsWith "invalid:" key) m.drafts)) || not (quantitiesValid m) then
                ( m, Cmd.none )

            else
                let
                    sized =
                        automaticSize m
                in
                case sizeOverflow sized of
                    Just reason ->
                        -- A chosen size larger than the sheet is kept as entered;
                        -- the Size panel and summary explain it instead of a layout.
                        ( { sized | layoutError = reason }, Cmd.none )

                    Nothing ->
                        ( sized, request "POST" "gang-up/layout" (Http.jsonBody (A.layoutRequestEncoder sized.request)) (jsonExpect (LaidOut revision) A.layoutResultDecoder) (Just "layout") )

        LaidOut revision result ->
            if revision /= m.revision || m.operation /= Impose then
                ( m, Cmd.none )

            else
                case result of
                    Err err ->
                        case sizeOverflow m of
                            Just reason ->
                                -- The Size panel and summary already explain this rejection.
                                ( { m | layoutReady = False, layoutError = reason }, Cmd.none )

                            Nothing ->
                                let
                                    reported =
                                        failed "layout" Nothing err m
                                in
                                ( { reported | layoutReady = False, layoutError = "The print layout could not be prepared. " ++ reported.error }, Cmd.none )

                    Ok layout ->
                        preview { m | layout = Just layout, layoutReady = True, layoutError = "", error = "", sheet = min m.sheet (max 0 (layout.sheetsRequired - 1)), retryKind = "" }

        BrowserEvent event ->
            browserEvent event m

        Navigate sheet back ->
            preview { m | sheet = max 0 sheet, back = back, selectedImpression = Nothing }

        SetPreviewZoom zoom ->
            ( { m | previewZoom = clamp 100 300 zoom }, Cmd.none )

        FitPreview ->
            ( { m | previewZoom = 100 }, Cmd.none )

        TogglePreviewGuides ->
            ( { m | previewGuides = not m.previewGuides }, Cmd.none )

        Lease _ ->
            ( m, Cmd.batch ([ Maybe.map .sourceId m.source, m.pageSource, m.yardProof.source ] |> List.filterMap identity |> List.map (\id -> request "PUT" ("gang-up/sources/" ++ id ++ "/lease") Http.emptyBody (expect (\_ -> NoOp) Ok) Nothing)) )

        Catalog name result ->
            case result of
                Err err ->
                    ( failed ("catalog:" ++ name) Nothing err m, Cmd.none )

                Ok value ->
                    let
                        decoded =
                            case name of
                                "presets" ->
                                    D.decodeValue (D.list A.gangUpPresetDecoder) value |> Result.map (\xs -> { m | presets = xs })

                                "recent-jobs" ->
                                    D.decodeValue (D.list A.recentGangUpJobDecoder) value |> Result.map (\xs -> { m | recent = xs })

                                _ ->
                                    D.decodeValue (D.fail "Unknown saved-work catalog.") value
                    in
                    case decoded of
                        Ok next ->
                            ( next, Cmd.none )

                        Err _ ->
                            ( { m | error = "Could not read saved work. Your files and settings are kept.", retryKind = "catalog:" ++ name }, Cmd.none )

        ApplyPreset id ->
            case List.filter (\p -> p.id == id) m.presets |> List.head of
                Nothing ->
                    ( m, Cmd.none )

                Just p ->
                    let
                        ( sided, _ ) =
                            field "sides"
                                (if p.sides == A.SidesDouble then
                                    "double"

                                 else
                                    "single"
                                )
                                m

                        ( moded, _ ) =
                            field "mode"
                                (if p.impositionMode == A.ImpositionModeRepeat then
                                    "repeat"

                                 else
                                    "unique"
                                )
                                sided

                        presetRequest =
                            I.applyPreset p moded.request
                    in
                    schedule
                        { moded
                            | request =
                                { presetRequest
                                    | duplex =
                                        if moded.request.sides == A.SidesDouble then
                                            p.duplex

                                        else
                                            Nothing
                                }
                            , dialog = m.dialog
                            , drafts = Dict.empty
                            , chosenWidth = True
                            , chosenHeight = True
                            , autoFinishedSize = False
                            , error = ""
                            , editingPreset =
                                if p.builtIn then
                                    Nothing

                                else
                                    Just p.id
                            , savedName = p.name
                        }

        ApplySaved kind id ->
            let
                saved =
                    if kind == "recent-jobs" then
                        List.filter (\p -> p.id == id) m.recent |> List.head |> Maybe.map .request

                    else
                        Nothing
            in
            case ( saved, m.source ) of
                ( Just r, Just source ) ->
                    schedule { m | request = I.bindSource source { r | sourceId = Nothing }, drafts = Dict.empty, quantityDrafts = Dict.empty, chosenWidth = True, chosenHeight = True, autoFinishedSize = False, sheet = 0 }

                _ ->
                    ( problem "Choose artwork before restoring a saved setup." m, Cmd.none )

        Save kind ->
            if kind == "new-preset" then
                save "presets" { m | editingPreset = Nothing }

            else if kind == "rename-preset" then
                case List.filter (\p -> Just p.id == m.editingPreset && not p.builtIn) m.presets |> List.head of
                    Just p ->
                        if String.trim m.savedName == "" then
                            ( { m | nameError = "Enter a preset name." }, bridge "focus" [ ( "id", E.string "setup-name" ) ] )

                        else
                            ( { m | retryKind = "rename" }, request "PUT" ("gang-up/presets/" ++ p.id) (Http.jsonBody (A.presetInputEncoder { id = Just p.id, name = m.savedName, finishedCutSize = p.finishedCutSize, parentSheetSize = p.parentSheetSize, impositionMode = p.impositionMode, finishedSizeMode = p.finishedSizeMode, artworkFit = p.artworkFit, sourceBleedOverride = p.sourceBleedOverride, bleedHandling = p.bleedHandling, createdBleedAmount = p.createdBleedAmount, gutter = p.gutter, orientationPreference = p.orientationPreference, sides = p.sides, layoutPreference = p.layoutPreference, manual = p.manual, duplex = p.duplex, outputPreference = Just p.outputPreference })) (jsonExpect (Saved "presets") D.value) Nothing )

                    Nothing ->
                        ( problem "Choose a custom preset to rename." m, Cmd.none )

            else
                save kind m

        DeleteSaved kind id ->
            ( { m
                | editingPreset =
                    if kind == "presets" && m.editingPreset == Just id then
                        Nothing

                    else
                        m.editingPreset
              }
            , request "DELETE" ("gang-up/" ++ kind ++ "/" ++ id) Http.emptyBody (expect (\result -> Saved ("deleted:" ++ kind) (Result.map (\_ -> E.null) result)) Ok) Nothing
            )

        Saved action result ->
            let
                deleted =
                    String.startsWith "deleted:" action

                kind =
                    if deleted then
                        String.dropLeft 8 action

                    else
                        action

                subject =
                    if kind == "presets" then
                        "Preset"

                    else
                        "Recent job"
            in
            case result of
                Err err ->
                    ( failed
                        (if not deleted && (String.startsWith "save:" m.retryKind || m.retryKind == "rename") then
                            m.retryKind

                         else
                            "catalog:" ++ kind
                        )
                        Nothing
                        err
                        m
                    , Cmd.none
                    )

                Ok value ->
                    ( { m
                        | notice =
                            if deleted then
                                subject ++ " deleted."

                            else if m.retryKind == "rename" then
                                "Preset renamed."

                            else if kind == "presets" && m.editingPreset /= Nothing then
                                "Preset updated."

                            else
                                subject ++ " saved."
                        , error = ""
                        , retryKind = ""
                        , nameError = ""
                        , editingPreset =
                            if kind == "presets" then
                                D.decodeValue A.gangUpPresetDecoder value
                                    |> Result.toMaybe
                                    |> Maybe.map .id
                                    |> (\found ->
                                            if found == Nothing then
                                                m.editingPreset

                                            else
                                                found
                                       )

                            else
                                m.editingPreset
                      }
                    , catalog kind
                    )


field : String -> String -> Model -> ( Model, Cmd Msg )
field key value m =
    let
        r =
            m.request

        fit =
            currentFit m

        manual =
            Maybe.withDefault { rows = 1, columns = 1, rotationDegrees = 0, margins = Nothing } r.manual

        duplex =
            Maybe.withDefault { flipEdge = A.DuplexFlipEdgeLongEdge, rotateBack180 = False, backAlignment = "" } r.duplex
    in
    case key of
        "yard-size" ->
            if value == "custom" then
                ( { m | yardPreset = Nothing }, Cmd.none )

            else
                case List.filter (yardPresetKey >> (==) value) yardPresets of
                    preset :: _ ->
                        ( { m | yardPreset = Just preset }, Cmd.none )

                    [] ->
                        ( m, Cmd.none )

        "yard-width" ->
            ( { m | yardWidth = value }, Cmd.none )

        "yard-height" ->
            ( { m | yardHeight = value }, Cmd.none )

        "yard-mode" ->
            ( { m | yardMode = value }, Cmd.none )

        "target" ->
            ( { m | target = value }, Cmd.none )

        "quality" ->
            ( { m | quality = value }, Cmd.none )

        "finished-orientation" ->
            if m.chosenWidth && m.chosenHeight then
                let
                    cut =
                        r.finishedCutSize

                    shorter =
                        min cut.width cut.height

                    longer =
                        max cut.width cut.height

                    next =
                        if value == "landscape" then
                            { width = longer, height = shorter }

                        else
                            { width = shorter, height = longer }
                in
                schedule
                    { m
                        | request =
                            { r
                                | finishedCutSize = next
                                , orientationPreference = A.OrientationPreferenceUpright
                                , manual = Maybe.map (\grid -> { grid | rotationDegrees = 0 }) r.manual
                            }
                        , drafts = Dict.remove "finished-width" (Dict.remove "finished-height" m.drafts)
                        , autoFinishedSize = False
                        , sizeNotice = ""
                    }

            else
                ( m, Cmd.none )

        "pages" ->
            if m.operation == Split then
                ( { m | extractPages = value }, Cmd.none )

            else
                ( { m | imagePages = value }, Cmd.none )

        "output" ->
            ( { m | outputMode = value }, Cmd.none )

        "chunk" ->
            ( { m | chunk = value }, Cmd.none )

        "range" ->
            ( { m | rangeDraft = value }, Cmd.none )

        "bulk" ->
            ( { m | bulkDraft = value }, Cmd.none )

        "name" ->
            ( { m | savedName = value, nameError = "" }, Cmd.none )

        "sheet" ->
            let
                size =
                    case value of
                        "8.5x11" ->
                            { width = 8.5, height = 11 }

                        "11x17" ->
                            { width = 11, height = 17 }

                        "13x19" ->
                            { width = 13, height = 19 }

                        _ ->
                            { width = 12, height = 18 }
            in
            if value == "custom" then
                ( { m | drafts = Dict.insert "sheet-custom" "true" m.drafts }, Cmd.none )

            else
                schedule { m | request = { r | parentSheetSize = size }, drafts = Dict.remove "sheet-custom" m.drafts }

        "mode" ->
            let
                single =
                    if r.impositionMode == A.ImpositionModeRepeat && r.sides == A.SidesSingle then
                        I.quantities r

                    else
                        m.repeatSingle

                double =
                    if r.impositionMode == A.ImpositionModeRepeat && r.sides == A.SidesDouble then
                        I.quantities r

                    else
                        m.repeatDouble

                next =
                    I.setMode
                        (if value == "repeat" then
                            A.ImpositionModeRepeat

                         else
                            A.ImpositionModeUnique
                        )
                        r

                qs =
                    if r.sides == A.SidesDouble then
                        double

                    else
                        single

                ( changed, command ) =
                    schedule
                        { m
                            | request =
                                if value == "repeat" && not (List.isEmpty qs) then
                                    withQuantities qs next

                                else
                                    next
                            , repeatSingle = single
                            , repeatDouble = double
                            , quantityDrafts = Dict.empty
                        }
            in
            if value == "repeat" then
                let
                    ( opened, dialogCommand ) =
                        updateWorkflow (OpenDialog "quantities") changed
                in
                ( opened, Cmd.batch [ command, dialogCommand ] )

            else
                ( changed, command )

        "sides" ->
            let
                sides =
                    if value == "double" && modBy 2 (Maybe.withDefault 1 r.sourcePageCount) == 0 then
                        A.SidesDouble

                    else
                        A.SidesSingle

                single =
                    if r.sides == A.SidesSingle && r.impositionMode == A.ImpositionModeRepeat then
                        I.quantities r

                    else
                        m.repeatSingle

                double =
                    if r.sides == A.SidesDouble && r.impositionMode == A.ImpositionModeRepeat then
                        I.quantities r

                    else
                        m.repeatDouble

                next =
                    I.setSides sides { r | impressionQuantities = Nothing }

                qs =
                    if sides == A.SidesDouble then
                        double

                    else
                        single
            in
            schedule
                { m
                    | request =
                        if r.impositionMode == A.ImpositionModeRepeat && not (List.isEmpty qs) then
                            withQuantities qs next

                        else
                            next
                    , repeatSingle = single
                    , repeatDouble = double
                    , quantityDrafts = Dict.empty
                    , back = False
                }

        "layout" ->
            let
                seed =
                    case m.layout of
                        Just l ->
                            { manual | rows = l.rows, columns = l.columns, rotationDegrees = l.rotationDegrees }

                        Nothing ->
                            manual
            in
            schedule
                { m
                    | request =
                        { r
                            | layoutMode =
                                if value == "manual" then
                                    A.LayoutModeManual

                                else
                                    A.LayoutModeMaxPieces
                            , manual =
                                if value == "manual" then
                                    Just seed

                                else
                                    Nothing
                        }
                }

        "fit" ->
            schedule
                { m
                    | request =
                        { r
                            | artworkFit =
                                Just
                                    { fit
                                        | mode =
                                            case value of
                                                "cover" ->
                                                    A.ArtworkFitModeCover

                                                "stretch" ->
                                                    A.ArtworkFitModeStretch

                                                _ ->
                                                    A.ArtworkFitModeContain
                                    }
                        }
                }

        "bleed" ->
            schedule
                { m
                    | request =
                        { r
                            | bleedOption =
                                if value == "scaleToBleed" then
                                    A.BleedOptionScaleToBleed

                                else
                                    A.BleedOptionUseAsIs
                        }
                }

        "flip" ->
            schedule
                { m
                    | request =
                        { r
                            | duplex =
                                Just
                                    { duplex
                                        | flipEdge =
                                            if value == "shortEdge" then
                                                A.DuplexFlipEdgeShortEdge

                                            else
                                                A.DuplexFlipEdgeLongEdge
                                    }
                        }
                }

        _ ->
            setNumber key value { m | autoFinishedSize = m.autoFinishedSize && not (List.member key [ "finished-width", "finished-height" ]) }


toggle : String -> Model -> ( Model, Cmd Msg )
toggle key m =
    let
        r =
            m.request

        manual =
            Maybe.withDefault { rows = 1, columns = 1, rotationDegrees = 0, margins = Nothing } r.manual

        duplex =
            Maybe.withDefault { flipEdge = A.DuplexFlipEdgeLongEdge, rotateBack180 = False, backAlignment = "" } r.duplex
    in
    case key of
        "theme" ->
            let
                theme =
                    if m.theme == "dark" then
                        "light"

                    else
                        "dark"
            in
            ( { m | theme = theme }
            , bridge "theme" [ ( "value", E.string theme ) ]
            )

        "clear-bleed" ->
            schedule { m | request = { r | sourceBleedOverride = Nothing }, drafts = Dict.remove "source-bleed" (Dict.remove "invalid:source-bleed" m.drafts) }

        "rotate-back" ->
            schedule { m | request = { r | duplex = Just { duplex | rotateBack180 = not duplex.rotateBack180 } } }

        "center" ->
            schedule
                { m
                    | request =
                        { r
                            | manual =
                                Just
                                    { manual
                                        | margins =
                                            if manual.margins == Nothing then
                                                Just (Maybe.map .margins m.layout |> Maybe.withDefault { top = 0, right = 0, bottom = 0, left = 0 })

                                            else
                                                Nothing
                                    }
                        }
                }

        _ ->
            ( m, Cmd.none )


applyDialog : Model -> ( Model, Cmd Msg )
applyDialog m =
    case m.dialog of
        "clear" ->
            updateWorkflow Clear m

        "range" ->
            let
                count =
                    List.sum (List.map .pages m.files)
            in
            case V.pages count m.rangeDraft of
                Err _ ->
                    ( { m | rangeChecked = True }, Cmd.none )

                Ok _ ->
                    let
                        ( next, cmd ) =
                            field "pages" (V.normalizePages m.rangeDraft) m
                    in
                    ( { next | dialog = "" }, Cmd.batch [ cmd, bridge "closeDialog" [] ] )

        "quantities" ->
            case V.whole 1 10000 m.bulkDraft of
                Err _ ->
                    ( m, Cmd.none )

                Ok n ->
                    let
                        ( next, cmd ) =
                            schedule { m | request = withQuantities (List.repeat (List.length (I.quantities m.request)) n) m.request, quantityDrafts = Dict.empty, drafts = Dict.remove "copies" (Dict.remove "invalid:copies" m.drafts), dialog = "", quantitySnapshot = Nothing }
                    in
                    ( next, Cmd.batch [ cmd, bridge "closeDialog" [] ] )

        _ ->
            ( m, Cmd.none )


submit : Model -> ( Model, Cmd Msg )
submit =
    submitTo Download


submitTo : YardDestination -> Model -> ( Model, Cmd Msg )
submitTo destination m =
    if m.busy then
        ( m, Cmd.none )

    else
        let
            pages =
                if m.operation == Split then
                    m.extractPages

                else
                    m.imagePages

            count =
                List.sum (List.map .pages m.files)

            rangeValid =
                not (List.member m.operation [ PdfImage, Split ]) || pages == "all" || Result.toMaybe (V.pages count pages) /= Nothing

            chunkValid =
                m.operation /= Split || m.outputMode /= "chunks" || Result.toMaybe (V.whole 1 1000 m.chunk) /= Nothing

            dpi =
                case m.quality of
                    "print" ->
                        "300"

                    "high" ->
                        "600"

                    _ ->
                        "144"

            quality =
                case m.quality of
                    "print" ->
                        "92"

                    "high" ->
                        "95"

                    _ ->
                        "80"

            fields =
                case m.operation of
                    PdfImage ->
                        [ ( "action", "convert" ), ( "target", m.target ), ( "pages", pages ), ( "dpi", dpi ), ( "jpegQuality", quality ) ]

                    Split ->
                        [ ( "action", "split" ), ( "pages", pages ), ( "outputMode", m.outputMode ) ]
                            ++ (if m.outputMode == "chunks" then
                                    [ ( "chunkSize", m.chunk ) ]

                                else
                                    []
                               )

                    YardSign ->
                        let
                            ( w, h ) =
                                yardDimensions m
                        in
                        [ ( "width", w ), ( "height", h ), ( "mode", m.yardMode ) ]

                    Merge ->
                        [ ( "action", "merge" ) ]

                    ImagePdf ->
                        [ ( "action", "convert" ), ( "target", "pdf" ) ]

                    Impose ->
                        [ ( "action", "gang-up-export-source" ), ( "sourceId", Maybe.map .sourceId m.source |> Maybe.withDefault "" ), ( "layoutRequest", E.encode 0 (A.layoutRequestEncoder m.request) ) ]

            parts =
                List.map (\( k, v ) -> Http.stringPart k v) fields
                    ++ (if m.operation /= Impose && m.operation /= YardSign then
                            pageOrderParts m

                        else
                            []
                       )
                    ++ (if m.operation == Impose then
                            []

                        else
                            List.map (\f -> Http.filePart "file" f.file) m.files
                       )

            next =
                { m | epoch = m.epoch + 1, busy = True, phase = "Uploading", progress = 0, error = "", notice = "", jobKind = "export", retryKind = "export", job = Nothing }
        in
        if List.isEmpty m.files || not rangeValid || not chunkValid || (m.operation == Impose && (not (validSetup m) || not m.layoutReady)) then
            ( problem "Correct the highlighted settings before exporting." m, Cmd.none )

        else if m.operation == YardSign then
            case m.files of
                [ selected ] ->
                    if validYardSettings m && isPdf selected.file then
                        let
                            name =
                                File.name selected.file

                            stem =
                                if String.endsWith ".pdf" (String.toLower name) then
                                    String.dropRight 4 name

                                else
                                    name

                            response =
                                Http.expectBytesResponse (YardExported next.epoch destination (stem ++ "-yard-sign.pdf"))
                                    (\res ->
                                        case res of
                                            Http.BadUrl_ _ ->
                                                Err Failure.Unreadable

                                            Http.Timeout_ ->
                                                Err Failure.TimedOut

                                            Http.NetworkError_ ->
                                                Err Failure.Unreachable

                                            Http.BadStatus_ meta body ->
                                                Err (Failure.Rejected meta.statusCode (bytesText body))

                                            Http.GoodStatus_ _ bytes ->
                                                Ok bytes
                                    )
                        in
                        ( { next | delivery = "" }, request "POST" "api/yard-sign" (Http.multipartBody parts) response (Just "job-upload") )

                    else
                        ( problem "Choose a PDF and correct the sign settings." m, Cmd.none )

                _ ->
                    ( problem "Choose one PDF for Yard Signs." m, Cmd.none )

        else
            ( next, request "POST" "jobs" (Http.multipartBody parts) (expect (Created next.epoch "export") Ok) (Just "job-upload") )


browserEvent : D.Value -> Model -> ( Model, Cmd Msg )
browserEvent event m =
    let
        get key decoder fallback =
            D.decodeValue (D.field key decoder) event |> Result.withDefault fallback

        action =
            get "action" D.string ""

        token =
            get "token" D.int -1

        bridgeFailure () =
            Failure.fromBridge (get "status" D.int -1) (get "message" D.string "")
    in
    case action of
        "yardPreview" ->
            let
                proof =
                    m.yardProof
            in
            if m.operation /= YardSign || get "source" D.string "" /= Maybe.withDefault "" proof.source || token /= proof.token then
                ( m, Cmd.none )

            else
                ( { m
                    | yardProof =
                        { proof
                            | url = get "url" D.string ""
                            , error =
                                if get "error" D.bool False then
                                    Failure.withFile (singleFileName m.files) (bridgeFailure ())

                                else
                                    ""
                        }
                  }
                , Cmd.none
                )

        "pageThumbnails" ->
            if token /= m.pageToken || not m.pageOrganizer then
                ( m, Cmd.none )

            else
                let
                    urls =
                        get "urls" (D.list (D.map2 Tuple.pair (D.field "page" D.int) (D.field "url" D.string))) []

                    items =
                        urls |> List.filterMap (\( page, url ) -> m.pageSourceOrder |> List.drop (page - 1) |> List.head |> Maybe.map (\original -> ( original, url )))
                in
                ( { m | pageThumbnails = Dict.fromList items, pageLoading = False, pageError = "" }, Cmd.none )

        "pageThumbnailsError" ->
            if token /= m.pageToken || not m.pageOrganizer then
                ( m, Cmd.none )

            else
                ( { m | pageLoading = False, pageError = "Could not load thumbnails. You can still organize pages by their labels. " ++ Failure.message (bridgeFailure ()) }, Cmd.none )

        "preview" ->
            if token /= m.previewToken || m.operation /= Impose then
                ( m, Cmd.none )

            else
                case ( m.layout, m.source ) of
                    ( Just layout, Just source ) ->
                        let
                            urls =
                                get "urls" (D.list (D.map2 Tuple.pair (D.field "page" D.int) (D.field "url" D.string))) [] |> Dict.fromList
                        in
                        ( { m | display = Just { layout = layout, urls = urls, sheet = m.sheet, back = m.back, source = source.sourceId }, previewLoading = False, previewError = "" }, bridge "commitPreview" [ ( "source", E.string source.sourceId ), ( "urls", E.list E.string (Dict.values urls) ) ] )

                    _ ->
                        ( m, Cmd.none )

        "previewError" ->
            if token == m.previewToken then
                let
                    failure =
                        bridgeFailure ()
                in
                ( { m
                    | previewLoading = False
                    , previewError = "The sheet preview could not be shown. " ++ Failure.message failure
                    , retryKind =
                        if Failure.retryable failure then
                            "preview"

                        else
                            ""
                  }
                , Cmd.none
                )

            else
                ( m, Cmd.none )

        "downloadError" ->
            if token == m.epoch then
                ( failed "export" Nothing (bridgeFailure ()) { m | busy = False, job = Nothing, notice = "" }, deleteJobOf m.job )

            else
                ( m, Cmd.none )

        "downloadDone" ->
            if token == m.epoch then
                ( { m | busy = False, job = Nothing, notice = get "filename" D.string "Download" ++ " was sent to your browser." }, Cmd.none )

            else
                ( m, Cmd.none )

        "visible" ->
            updateWorkflow (Lease (Time.millisToPosix 0)) m

        "theme" ->
            ( { m | theme = get "value" D.string m.theme }, Cmd.none )

        "themeStorageError" ->
            ( { m | notice = "Theme changed for this tab. Your browser could not save the preference." }, Cmd.none )

        "artworkMenu" ->
            let
                page =
                    get "page" D.int 0
            in
            if m.operation == Impose && not m.busy && m.layoutReady && not m.previewLoading && page >= 1 && page <= Maybe.withDefault 0 m.request.sourcePageCount then
                ( { m | selectedPage = page, selectedImpression = Just (get "index" D.int 0), artworkMenu = Just page }
                , bridge "artworkMenu" [ ( "x", E.float (get "x" D.float 0) ), ( "y", E.float (get "y" D.float 0) ), ( "trigger", E.string (get "trigger" D.string "") ) ]
                )

            else
                ( m, Cmd.none )

        "closeArtworkMenu" ->
            ( { m | artworkMenu = Nothing }, Cmd.none )

        "closeDialog" ->
            dismissDialog m

        _ ->
            ( m, Cmd.none )


save : String -> Model -> ( Model, Cmd Msg )
save kind m =
    if String.isEmpty (String.trim m.savedName) then
        -- A missing name is shown on the name field itself; Retry cannot help.
        ( { m
            | nameError =
                if kind == "presets" then
                    "Enter a preset name."

                else
                    "Enter a name for this job."
          }
        , bridge "focus" [ ( "id", E.string "setup-name" ) ]
        )

    else if not (validSetup m) || (kind /= "presets" && not m.layoutReady) then
        ( problem "Complete a valid setup before saving." m, Cmd.none )

    else
        let
            r =
                m.request

            payload =
                if kind == "presets" then
                    A.presetInputEncoder { id = m.editingPreset, name = m.savedName, finishedCutSize = r.finishedCutSize, parentSheetSize = r.parentSheetSize, impositionMode = r.impositionMode, finishedSizeMode = r.finishedSizeMode, artworkFit = r.artworkFit, sourceBleedOverride = r.sourceBleedOverride, bleedHandling = r.bleedOption, createdBleedAmount = r.createdBleedAmount, gutter = r.gutter, orientationPreference = r.orientationPreference, sides = r.sides, layoutPreference = r.layoutMode, manual = r.manual, duplex = r.duplex, outputPreference = Just A.OutputPreferenceCleanPdf }

                else
                    A.recentGangUpJobInputEncoder { name = Just m.savedName, sourceFilename = List.head m.files |> Maybe.map (.file >> File.name), request = r, layoutSummary = Maybe.map I.summary m.layout }

            ( method, url ) =
                if kind == "presets" then
                    case m.editingPreset of
                        Just id ->
                            ( "PUT", "gang-up/presets/" ++ id )

                        Nothing ->
                            ( "POST", "gang-up/presets" )

                else
                    ( "POST", "gang-up/recent-jobs" )
        in
        ( { m | retryKind = "save:" ++ kind, error = "", notice = "" }, request method url (Http.jsonBody payload) (jsonExpect (Saved kind) D.value) Nothing )


discardJob : String -> String -> Cmd Msg
discardJob kind id =
    if kind == "prepare" then
        Http.get { url = "jobs/" ++ id ++ "/download", expect = jsonExpect (Discarded id) A.preparedSourceResponseDecoder }

    else if kind == "pages" then
        Http.get { url = "jobs/" ++ id ++ "/download", expect = jsonExpect (WorkspaceDiscarded id) (D.field "sourceId" D.string) }

    else
        deleteJob id


pageOrderParts : Model -> List Http.Part
pageOrderParts m =
    if List.isEmpty m.pageOrder || m.pageOrder == O.identity m then
        []

    else
        [ Http.stringPart "pageOrder" (E.encode 0 (E.list E.int m.pageOrder)) ]


workspaceDecoder : D.Decoder ( String, Int )
workspaceDecoder =
    D.map2 Tuple.pair (D.field "sourceId" D.string) (D.oneOf [ D.field "pageCount" D.int, D.at [ "analysis", "pageCount" ] D.int ])


openPages : Model -> ( Model, Cmd Msg )
openPages original =
    let
        ( next, cmd ) =
            openPagesInternal original
    in
    ( next, Cmd.batch [ cmd, bridge "focus" [ ( "id", E.string "page-organizer-title" ) ] ] )


openPagesInternal : Model -> ( Model, Cmd Msg )
openPagesInternal m =
    if m.busy || List.isEmpty m.files then
        ( m, Cmd.none )

    else
        let
            base =
                { m | pageOrganizer = True, pageDraft = O.order m, pageSelected = O.order m |> List.head |> Maybe.withDefault 1, pagePosition = "1", pageBatch = 0, pageError = "", pageThumbnails = Dict.empty, pending = [], error = "", retryKind = "", dropdowns = Dict.empty, presetsOpen = False, workspaceMenu = False, pageOrderState = Reorderable.initial }
        in
        case m.source of
            Just source ->
                let
                    ( next, cmd ) =
                        pageThumbnails { base | pageSource = Just source.sourceId, pageSourceOwned = False, pageSourceOrder = O.order m }
                in
                ( next
                , Cmd.batch
                    [ cmd
                    , deleteOwnedPageSource m
                    ]
                )

            Nothing ->
                case m.pageSource of
                    Just _ ->
                        pageThumbnails base

                    Nothing ->
                        let
                            next =
                                { base | epoch = m.epoch + 1, busy = True, phase = "Preparing pages", jobKind = "pages", retryKind = "pages", progress = 0, job = Nothing }
                        in
                        ( next, request "POST" "pdf/workspaces" (Http.multipartBody (List.map (\f -> Http.filePart "file" f.file) m.files)) (expect (Created next.epoch "pages") Ok) (Just "job-upload") )


pageThumbnails : Model -> ( Model, Cmd Msg )
pageThumbnails m =
    case m.pageSource of
        Nothing ->
            ( m, Cmd.none )

        Just id ->
            let
                token =
                    m.pageToken + 1

                pageNumber original =
                    m.pageSourceOrder |> List.indexedMap Tuple.pair |> List.filter (\( _, n ) -> original == n) |> List.head |> Maybe.map (Tuple.first >> (+) 1)

                pages =
                    O.visible m |> List.filterMap pageNumber
            in
            ( { m | pageToken = token, pageLoading = True, pageError = "" }
            , bridge "pageThumbnails" [ ( "source", E.string id ), ( "pages", E.list E.int pages ), ( "token", E.int token ), ( "owned", E.bool m.pageSourceOwned ) ]
            )


applyPageOrder : Model -> ( Model, Cmd Msg )
applyPageOrder m =
    if m.busy || List.sort m.pageDraft /= O.identity m then
        ( m, Cmd.none )

    else if m.pageDraft == O.order m then
        updateWorkflow ClosePages m

    else if m.operation /= Impose then
        ( { m | pageOrder = m.pageDraft, request = O.remapRequest (O.order m) m.pageDraft m.request, repeatSingle = [], repeatDouble = [], pageThumbnails = Dict.empty, pageOrganizer = False, pageLoading = False, pageToken = m.pageToken + 1, notice = "Page order updated for all tools." }, Cmd.batch [ bridge "clearPageThumbnails" [], bridge "focus" [ ( "id", E.string "organize-files" ) ] ] )

    else
        case m.source of
            Nothing ->
                ( m, Cmd.none )

            Just source ->
                let
                    relative original =
                        O.order m |> List.indexedMap Tuple.pair |> List.filter (\( _, n ) -> n == original) |> List.head |> Maybe.map (Tuple.first >> (+) 1)

                    next =
                        { m | epoch = m.epoch + 1, busy = True, phase = "Applying page order", retryKind = "page-order", progress = 0 }
                in
                ( next, request "POST" ("gang-up/sources/" ++ source.sourceId ++ "/order") (Http.jsonBody (E.object [ ( "pageOrder", E.list E.int (List.filterMap relative m.pageDraft) ) ])) (jsonExpect (OrderedSource next.epoch) A.preparedSourceResponseDecoder) Nothing )


{-| The automatic finished size is the detected artwork size, reduced
proportionally when it is larger than the current sheet. It is recomputed from
the artwork every time, so it follows the sheet back up when the sheet grows.
A size the person entered, or one from a preset or saved setup, is never
changed here; `sizeOverflow` explains when it does not fit.
-}
automaticSize : Model -> Model
automaticSize m =
    case ( m.autoFinishedSize, m.source ) of
        ( True, Just source ) ->
            let
                r =
                    m.request

                detected =
                    I.detectedFinishedSize source.analysis

                fitted =
                    I.fitToSheet { r | finishedCutSize = detected }
            in
            { m
                | request = fitted
                , drafts =
                    if fitted.finishedCutSize == r.finishedCutSize then
                        m.drafts

                    else
                        m.drafts |> Dict.remove "finished-width" |> Dict.remove "finished-height"
                , sizeNotice =
                    if fitted.finishedCutSize == detected then
                        ""

                    else
                        I.dimensions detected ++ " doesn't fit this sheet. Reduced to " ++ I.dimensions fitted.finishedCutSize ++ "."
            }

        _ ->
            { m | sizeNotice = "" }


quantitiesValid : Model -> Bool
quantitiesValid m =
    Dict.isEmpty (Dict.filter (\_ v -> Result.toMaybe (V.whole 0 10000 v) == Nothing) m.quantityDrafts) && m.request.quantityRequested > 0 && m.request.quantityRequested <= 10000


{-| Closing the quantities dialog without Done (Cancel, Escape or ×) restores
the copies it opened with.
-}
dismissDialog : Model -> ( Model, Cmd Msg )
dismissDialog m =
    case ( m.dialog, m.quantitySnapshot ) of
        ( "quantities", Just snapshot ) ->
            let
                r =
                    m.request

                restored =
                    { m | dialog = "", quantitySnapshot = Nothing, quantityDrafts = snapshot.drafts, request = { r | impressionQuantities = snapshot.impressionQuantities, quantityRequested = snapshot.quantityRequested } }

                ( next, cmd ) =
                    if restored.request == m.request && restored.quantityDrafts == m.quantityDrafts then
                        ( restored, Cmd.none )

                    else
                        schedule restored
            in
            ( next, Cmd.batch [ cmd, bridge "closeDialog" [] ] )

        _ ->
            ( { m | dialog = "", quantitySnapshot = Nothing }, bridge "closeDialog" [] )


jobFiles : Model -> List Selected
jobFiles m =
    if List.isEmpty m.pending then
        m.files

    else
        m.pending


bytesText : Bytes.Bytes -> String
bytesText bytes =
    Bytes.Decode.decode (Bytes.Decode.string (Bytes.width bytes)) bytes |> Maybe.withDefault ""
