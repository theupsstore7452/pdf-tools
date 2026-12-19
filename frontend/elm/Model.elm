module Model exposing (..)

import Api.Generated as A
import Bytes exposing (Bytes)
import Da.Dropdown as Dropdown
import Da.Reorderable as Reorderable
import Dict exposing (Dict)
import Failure exposing (Failure)
import File exposing (File)
import Http
import Imposition
import Json.Decode as D
import Time


type Operation
    = PdfImage
    | Split
    | Merge
    | ImagePdf
    | Impose
    | YardSign


type Connector
    = NotChecked
    | Checking
    | Available
    | Unavailable String


type YardDestination
    = Download
    | VersaWorks


type alias Selected =
    { id : Int, file : File, pages : Int }


type alias Display =
    { layout : A.LayoutResult, urls : Dict Int String, sheet : Int, back : Bool, source : String }


type alias Toast =
    { id : Int, message : String, kind : String, retry : Bool }


type alias YardProof =
    { session : Int, source : Maybe String, page : Int, token : Int, url : String, error : String }


emptyYardProof : YardProof
emptyYardProof =
    { session = 0, source = Nothing, page = 1, token = 0, url = "", error = "" }


type alias Model =
    { files : List Selected
    , attempted : List Selected
    , pending : List Selected
    , nextId : Int
    , operation : Operation
    , yardProof : YardProof
    , yardPreset : Maybe ( Int, Int )
    , yardWidth : String
    , yardHeight : String
    , yardMode : String
    , connector : Connector
    , connectorToken : Int
    , delivery : String
    , sending : Bool
    , preferredTool : Maybe Operation
    , busy : Bool
    , phase : String
    , progress : Int
    , error : String
    , notice : String
    , toast : Maybe Toast
    , nextToastId : Int
    , epoch : Int
    , job : Maybe String
    , jobKind : String
    , retryKind : String
    , target : String
    , quality : String
    , imagePages : String
    , extractPages : String
    , outputMode : String
    , chunk : String
    , request : A.LayoutRequest
    , pageOrder : List Int
    , pageDraft : List Int
    , pageOrganizer : Bool
    , pageSource : Maybe String
    , pageSourceOwned : Bool
    , pageSourceOrder : List Int
    , pageThumbnails : Dict Int String
    , pageBatch : Int
    , pageSelected : Int
    , pagePosition : String
    , pageToken : Int
    , pageLoading : Bool
    , pageError : String
    , pageOrderState : Reorderable.State
    , sizeNotice : String
    , source : Maybe A.PreparedSourceResponse
    , revision : Int
    , layout : Maybe A.LayoutResult
    , layoutReady : Bool
    , layoutError : String
    , display : Maybe Display
    , previewToken : Int
    , previewLoading : Bool
    , previewError : String
    , previewZoom : Int
    , previewGuides : Bool
    , sheet : Int
    , back : Bool
    , step : Int
    , rail : String
    , chosenWidth : Bool
    , chosenHeight : Bool
    , autoFinishedSize : Bool
    , drafts : Dict String String
    , quantityDrafts : Dict Int String
    , quantitySnapshot : Maybe QuantitySnapshot
    , repeatSingle : List Int
    , repeatDouble : List Int
    , selectedPage : Int
    , selectedImpression : Maybe Int
    , artworkMenu : Maybe Int
    , theme : String
    , dialog : String
    , rangeDraft : String
    , rangeChecked : Bool
    , bulkDraft : String
    , savedName : String
    , nameError : String
    , editingPreset : Maybe String
    , presets : List A.GangUpPreset
    , recent : List A.RecentGangUpJob
    , fileOrder : Reorderable.State
    , workspaceMenu : Bool
    , presetsOpen : Bool
    , dropdowns : Dict String Dropdown.State
    , focusAfter : String
    }


{-| Copy quantities as they were when the quantities dialog opened, restored
when the dialog is dismissed without Done.
-}
type alias QuantitySnapshot =
    { impressionQuantities : Maybe (List Int), quantityRequested : Int, drafts : Dict Int String }


type Msg
    = Uploaded Http.Progress
    | Discarded String (Result Failure A.PreparedSourceResponse)
    | OpenPages
    | ClosePages
    | ApplyPageOrder
    | PageBatch Int
    | PageCommand String
    | PageSelected Int
    | PagePosition String
    | MovePage
    | PageOrderChanged Reorderable.Change
    | YardSource Int (Result Failure String)
    | YardPage Int
    | RetryYardProof
    | WorkspacePrepared Int (Result Failure ( String, Int ))
    | OrderedSource Int (Result Failure A.PreparedSourceResponse)
    | WorkspaceDiscarded String (Result Failure String)
    | Browse Bool
    | Picked Bool File (List File)
    | Dropped (List File)
    | Inspected Int Int (Result Failure Int)
    | Remove Int
    | Reordered Reorderable.Change
    | SetWorkspaceMenu Bool
    | SetPresetsOpen Bool
    | WorkspaceAction String
    | Switch Operation
    | ChooseTool Operation
    | Field String String
    | DropdownChanged String String Dropdown.Change
    | Quantity Int String
    | RotateArtwork Int Int
    | SelectImpression Int Int
    | SetStep Int
    | SetRail String
    | Toggle String
    | OpenDialog String
    | CloseDialog
    | DoneDialog
    | ApplyDialog
    | CheckRange
    | Clear
    | Cancel
    | Retry
    | RetryPreview
    | Submit
    | CheckConnector
    | ConnectorStatus Int (Result Http.Error Bool)
    | SendYard
    | YardSent Int (Result Http.Error String)
    | YardExported Int YardDestination String (Result Failure Bytes)
    | Created Int String (Result Failure String)
    | Poll Int String
    | Polled Int String (Result Failure String)
    | Prepared Int (Result Failure A.PreparedSourceResponse)
    | LayoutDue Int
    | LaidOut Int (Result Failure A.LayoutResult)
    | BrowserEvent D.Value
    | Navigate Int Bool
    | SetPreviewZoom Int
    | FitPreview
    | TogglePreviewGuides
    | Lease Time.Posix
    | Catalog String (Result Failure D.Value)
    | ApplyPreset String
    | ApplySaved String String
    | Save String
    | DeleteSaved String String
    | Saved String (Result Failure D.Value)
    | DismissToast Int
    | NoOp


operationLabel : Operation -> String
operationLabel op =
    case op of
        PdfImage ->
            "PDF to images"

        Split ->
            "Extract pages"

        Merge ->
            "Combine PDFs"

        ImagePdf ->
            "Images to PDF"

        YardSign ->
            "Yard Signs"

        Impose ->
            "Impose artwork"


isPdf : File -> Bool
isPdf f =
    String.endsWith ".pdf" (String.toLower (File.name f)) || File.mime f == "application/pdf"


isImage : File -> Bool
isImage f =
    List.member (File.mime f) [ "image/png", "image/jpeg" ] || List.any (\suffix -> String.endsWith suffix (String.toLower (File.name f))) [ ".png", ".jpg", ".jpeg" ]


operations : List Selected -> List Operation
operations files =
    if List.all (.file >> isPdf) files then
        if List.length files > 1 then
            [ Merge, PdfImage, Impose ]

        else
            [ PdfImage, Split, Impose, YardSign ]

    else if List.all (.file >> isImage) files then
        [ ImagePdf, Impose ]

    else
        [ Impose ]


{-| Plain decimal inches such as 24, 14.25 or .5. Surrounding spaces are
ignored; exponents, signs and a trailing decimal point are not accepted.
-}
parseYardDimension : String -> Maybe Float
parseYardDimension draft =
    let
        trimmed =
            String.trim draft

        digits part =
            part /= "" && String.all Char.isDigit part

        wellFormed =
            case String.split "." trimmed of
                [ whole ] ->
                    digits whole

                [ whole, fraction ] ->
                    (whole == "" || digits whole) && digits fraction

                _ ->
                    False
    in
    if wellFormed then
        String.toFloat trimmed
            |> Maybe.andThen
                (\n ->
                    if n > 0 && n <= 199.5 then
                        Just n

                    else
                        Nothing
                )

    else
        Nothing


validYardDimension : String -> Bool
validYardDimension draft =
    parseYardDimension draft /= Nothing


yardPresets : List ( Int, Int )
yardPresets =
    [ ( 18, 24 ), ( 24, 18 ), ( 24, 36 ), ( 36, 24 ) ]


yardPresetKey : ( Int, Int ) -> String
yardPresetKey ( w, h ) =
    String.fromInt w ++ "x" ++ String.fromInt h


yardDimensions : Model -> ( String, String )
yardDimensions m =
    case m.yardPreset of
        Just ( w, h ) ->
            ( String.fromInt w, String.fromInt h )

        Nothing ->
            ( normalizedYardDimension m.yardWidth, normalizedYardDimension m.yardHeight )


{-| A valid custom dimension in canonical form (" 12.50 " becomes "12.5"), so
only parsed numbers reach SVG attributes and export requests.
-}
normalizedYardDimension : String -> String
normalizedYardDimension draft =
    parseYardDimension draft |> Maybe.map String.fromFloat |> Maybe.withDefault (String.trim draft)


validYardSettings : Model -> Bool
validYardSettings m =
    let
        ( w, h ) =
            yardDimensions m
    in
    validYardDimension w && validYardDimension h && List.member m.yardMode [ "fit", "fill", "stretch" ]


canSendYard : Model -> Bool
canSendYard m =
    case m.files of
        [ selected ] ->
            m.operation == YardSign && m.connector == Available && not m.busy && isPdf selected.file && validYardSettings m

        _ ->
            False


{-| Why a finished size the person chose (typed, from a preset or a saved
setup) cannot be laid out on the current sheet. Such a size is never changed
automatically.
-}
sizeOverflow : Model -> Maybe String
sizeOverflow m =
    let
        r =
            m.request

        fitted =
            Imposition.fitToSheet r
    in
    if m.autoFinishedSize || not (m.chosenWidth && m.chosenHeight) || fitted.finishedCutSize == r.finishedCutSize then
        Nothing

    else
        Just
            (Imposition.dimensions r.finishedCutSize
                ++ " doesn't fit this "
                ++ Imposition.dimensions r.parentSheetSize
                ++ " sheet. Enter a smaller size or choose a larger sheet. The largest that fits is "
                ++ Imposition.dimensions fitted.finishedCutSize
                ++ "."
            )
