module View exposing (dropdownSubscriptions, revealDropdown, view)

import Api.Generated as A
import Da.Button as Button
import Da.Card as Card
import Da.Dialog as Dialog
import Da.Dropdown as Dropdown
import Da.Feedback as Feedback
import Da.Field as DaField
import Da.Menu as Menu
import Da.Popover as Popover
import Da.Reorderable as Reorderable
import Da.Theme as Theme
import Da.ThemeToggle as ThemeToggle
import Dict
import File
import FileName
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Html.Keyed as Keyed
import Imposition as I
import Json.Decode as D
import Model exposing (..)
import Organizer
import OutputSummary
import Preview
import Svg
import Svg.Attributes as SA
import Validation as V


toolSelector : Model -> Html Msg
toolSelector m =
    nav [ class "app-brand app-tool-selector", attribute "aria-label" "Tools" ]
        [ DaField.present DaField.Compact [] (dropdownView (toolDropdown m)) ]


btn : String -> Msg -> Html Msg
btn title message =
    Button.content [] { variant = Button.Secondary, disabled = False, busy = False, className = "ghost-button" } [ text title ] message


primary : String -> Msg -> Bool -> Html Msg
primary title message blocked =
    Button.content [] { variant = Button.Primary, disabled = blocked, busy = False, className = "primary-button" } [ text title ] message


setupArrow : Bool -> Html Msg
setupArrow forward =
    Svg.svg [ SA.viewBox "0 0 24 24", SA.width "20", SA.height "20", attribute "aria-hidden" "true", attribute "focusable" "false" ]
        [ Svg.path
            [ SA.d
                (if forward then
                    "M5 12h14m-6-6 6 6-6 6"

                 else
                    "M19 12H5m6-6-6 6 6 6"
                )
            , SA.fill "none"
            , SA.stroke "currentColor"
            , SA.strokeWidth "2"
            , SA.strokeLinecap "round"
            , SA.strokeLinejoin "round"
            ]
            []
        ]


choices : String -> String -> String -> List ( String, String ) -> Html Msg
choices title key selected options =
    DaField.segmented []
        (DaField.config key title)
        { value = selected, onSelect = Field key, options = fieldOptions options }


fieldOptions : List ( String, String ) -> List DaField.SelectOption
fieldOptions =
    List.map (\( value, title ) -> { value = value, label = title, disabled = False })


dropdownControl : Model -> DaField.Config -> String -> List ( String, String ) -> ( DaField.Config, Dropdown.Control Msg )
dropdownControl m config selected options =
    ( config
    , { value = selected
      , state = Dict.get config.id m.dropdowns |> Maybe.withDefault Dropdown.initial
      , options = fieldOptions options
      , onChange = DropdownChanged config.id selected
      }
    )


toolDropdown : Model -> ( DaField.Config, Dropdown.Control Msg )
toolDropdown m =
    let
        config =
            DaField.config "tool" "Tool"
    in
    dropdownControl m { config | disabled = m.busy || m.pageOrganizer } (operationLabel m.operation) (List.map (\op -> ( operationLabel op, operationLabel op )) (operations m.files))


orientationDropdown : Model -> ( DaField.Config, Dropdown.Control Msg )
orientationDropdown m =
    let
        config =
            DaField.config "finished-orientation" "Finished orientation"

        r =
            m.request

        selected =
            if r.finishedCutSize.width > r.finishedCutSize.height then
                "landscape"

            else
                "portrait"
    in
    dropdownControl m
        { config | disabled = m.busy || not (m.chosenWidth && m.chosenHeight) || Dict.member "invalid:finished-width" m.drafts || Dict.member "invalid:finished-height" m.drafts }
        selected
        [ ( "portrait", "Portrait" ), ( "landscape", "Landscape" ) ]


sheetDropdown : Model -> ( DaField.Config, Dropdown.Control Msg )
sheetDropdown m =
    dropdownControl m
        (DaField.config "sheet" "Print sheet size")
        (if Dict.member "sheet-custom" m.drafts then
            "custom"

         else
            sheetName m.request.parentSheetSize
        )
        [ ( "12x18", "12 × 18 in" ), ( "8.5x11", "8.5 × 11 in" ), ( "11x17", "11 × 17 in" ), ( "13x19", "13 × 19 in" ), ( "custom", "Custom size" ) ]


printingDropdown : Model -> ( DaField.Config, Dropdown.Control Msg )
printingDropdown m =
    let
        ( config, control ) =
            dropdownControl m
                (DaField.config "sides" "Printing")
                (if m.request.sides == A.SidesDouble then
                    "double"

                 else
                    "single"
                )
                [ ( "single", "Single-sided" ), ( "double", "Double-sided" ) ]
    in
    ( config
    , { control | options = List.map (\option -> { option | disabled = option.value == "double" && modBy 2 (Maybe.withDefault 1 m.request.sourcePageCount) /= 0 }) control.options }
    )


flipDropdown : Model -> ( DaField.Config, Dropdown.Control Msg )
flipDropdown m =
    dropdownControl m
        (DaField.config "flip" "Duplex flip edge")
        (if Maybe.map .flipEdge m.request.duplex == Just A.DuplexFlipEdgeShortEdge then
            "shortEdge"

         else
            "longEdge"
        )
        [ ( "longEdge", "Long edge" ), ( "shortEdge", "Short edge" ) ]


{-| Always shows the neutral placeholder, so choosing any preset, including the
one applied last, applies it.
-}
presetDropdown : Model -> ( DaField.Config, Dropdown.Control Msg )
presetDropdown m =
    dropdownControl m
        (DaField.config "apply-preset" "Apply preset")
        ""
        (( "", "Choose a preset" ) :: List.map (\preset -> ( preset.id, preset.name )) m.presets)


dropdownView : ( DaField.Config, Dropdown.Control Msg ) -> Html Msg
dropdownView ( config, control ) =
    Dropdown.view [] config control


visibleDropdowns : Model -> List ( DaField.Config, Dropdown.Control Msg )
visibleDropdowns m =
    if List.isEmpty m.files then
        []

    else
        toolDropdown m
            :: (if m.operation == Impose && m.source /= Nothing then
                    (if m.presetsOpen then
                        [ presetDropdown m ]

                     else
                        []
                    )
                        ++ (if m.rail == "preview" then
                                []

                            else if m.step == 0 then
                                [ orientationDropdown m ]

                            else if m.step == 1 then
                                [ sheetDropdown m, printingDropdown m ]
                                    ++ (if m.request.sides == A.SidesDouble then
                                            [ flipDropdown m ]

                                        else
                                            []
                                       )

                            else
                                []
                           )

                else
                    []
               )


dropdownSubscriptions : Model -> Sub Msg
dropdownSubscriptions m =
    visibleDropdowns m |> List.map (\( config, control ) -> Dropdown.subscriptions config control) |> Sub.batch


revealDropdown : String -> Model -> Cmd Msg
revealDropdown key m =
    visibleDropdowns m
        |> List.filter (\( config, _ ) -> config.id == key)
        |> List.map (\( config, control ) -> Dropdown.reveal config.id control (\_ -> NoOp))
        |> Cmd.batch


check : String -> String -> Bool -> Html Msg
check title key state =
    DaField.checkbox []
        (DaField.config key title)
        { checked = state, onCheck = \_ -> Toggle key }


numberField : Model -> String -> String -> Float -> Html Msg
numberField m title key n =
    let
        config =
            DaField.config key title

        draft =
            Dict.get key m.drafts
                |> Maybe.withDefault
                    (if (key == "finished-width" && not m.chosenWidth) || (key == "finished-height" && not m.chosenHeight) then
                        ""

                     else
                        String.fromFloat n
                    )
    in
    DaField.input []
        { config | error = Dict.get ("invalid:" ++ key) m.drafts }
        { value = draft, onInput = Field key, kind = DaField.Decimal }


textField : String -> String -> String -> String -> (String -> Msg) -> Html Msg
textField key title issue draft change =
    let
        config =
            DaField.config key title
    in
    DaField.input []
        { config
            | error =
                if issue == "" then
                    Nothing

                else
                    Just issue
        }
        { value = draft, onInput = change, kind = DaField.Text }


view : Model -> Html Msg
view m =
    Theme.root
        (if m.theme == "dark" then
            Theme.Dark

         else
            Theme.Light
        )
        [ id "pdf-ui" ]
        [ appView m ]


appView : Model -> Html Msg
appView m =
    main_ [ classList [ ( "shell", True ), ( "elm-shell", True ), ( "empty-shell", List.isEmpty m.files ), ( "generic-shell", m.operation /= Impose && not m.pageOrganizer ) ], preventDefaultOn "dragover" (D.succeed ( NoOp, True )), on "elm-files" (D.map Dropped (D.field "detail" (D.list File.decoder))) ]
        [ if List.isEmpty m.files then
            text ""

          else
            headerView m
        , if List.isEmpty m.files then
            emptyView m

          else
            section [ classList [ ( "ready-shell", True ), ( "generic-ready", m.operation /= Impose && not m.pageOrganizer ), ( "page-organizing", m.pageOrganizer ) ] ]
                [ -- The tool selector shows the tool's name; the organizer has its own visible title.
                  if m.pageOrganizer then
                    text ""

                  else
                    h1 [ class "visually-hidden" ] [ text (operationLabel m.operation) ]
                , section [ classList [ ( "ready-card", True ), ( "imposing", m.operation == Impose ) ] ]
                    [ if m.pageOrganizer then
                        Organizer.view m

                      else if m.operation == Impose then
                        imposeView m

                      else if m.operation == YardSign then
                        yardView m

                      else
                        genericView m
                    ]
                ]
        , statusView m
        , liveRegions m
        , if m.dialog == "" then
            text ""

          else
            dialogView m
        ]


headerView : Model -> Html Msg
headerView m =
    header [ class "app-header" ]
        [ toolSelector m
        , workspaceActions m
        ]


workspaceActions : Model -> Html Msg
workspaceActions m =
    let
        base =
            Menu.config "workspace-actions" "Workspace actions" "workspace-actions-trigger" (SetWorkspaceMenu False)

        config =
            { base | open = m.workspaceMenu }

        fileLabel =
            if m.operation == Impose then
                "artwork"

            else
                "files"
    in
    div [ class "app-header-actions" ]
        [ div [ class "app-workspace-selector" ]
            [ Menu.dropdownTrigger [] config "Workspace" (SetWorkspaceMenu (not m.workspaceMenu)) ]
        , themeToggle m
        , Menu.view []
            config
            -- Yard Signs uses one PDF and its pages as they are, so adding
            -- files and organizing pages are left out rather than shown
            -- disabled without a reason.
            ((if m.operation == YardSign then
                [ { id = "replace", label = "Replace PDF", disabled = m.busy || m.pageOrganizer, onSelect = WorkspaceAction "replace" } ]

              else
                [ { id = "add", label = "Add " ++ fileLabel, disabled = m.busy || m.pageOrganizer, onSelect = WorkspaceAction "add" }
                , { id = "replace", label = "Replace " ++ fileLabel, disabled = m.busy || m.pageOrganizer, onSelect = WorkspaceAction "replace" }
                , { id = "pages", label = "Organize pages", disabled = m.busy || m.pageOrganizer, onSelect = WorkspaceAction "pages" }
                ]
             )
                ++ [ { id = "clear", label = "Clear workspace", disabled = m.busy || m.pageOrganizer, onSelect = WorkspaceAction "clear" } ]
            )
        ]


themeToggle : Model -> Html Msg
themeToggle m =
    ThemeToggle.view
        [ attribute "role" "switch"
        , attribute "aria-checked"
            (if m.theme == "dark" then
                "true"

             else
                "false"
            )
        ]
        { mode =
            if m.theme == "dark" then
                Theme.Dark

            else
                Theme.Light
        , label = "Dark mode"
        , onChange = \_ -> Toggle "theme"
        }


{-| What a toast means, for styling: error, success, info or progress.
-}
toastKind : Toast -> String
toastKind toast =
    if List.member toast.kind [ "error", "preview" ] then
        "error"

    else if toast.kind == "notice" && not (String.startsWith "Theme changed" toast.message) then
        "success"

    else
        "info"


largeFileMessage : Model -> Maybe String
largeFileMessage m =
    if
        (if List.isEmpty m.pending then
            m.files

         else
            m.pending
        )
            |> List.map (.file >> File.size)
            |> List.sum
            |> (\bytes -> bytes >= 50 * 1024 * 1024)
    then
        Just
            (if m.job == Nothing then
                "Loading large file… This may take a few minutes. Keep this tab open."

             else
                "Processing large file… This may take a few minutes. Keep this tab open."
            )

    else
        Nothing


{-| Two live regions that are always present, so assistive technology hears
each new message: a polite one for progress phases and confirmations, and an
assertive one for errors. Each message is a new keyed child of its region; the
visible toasts are not live regions themselves. Progress is announced when its
phase changes, never per percent.
-}
liveRegions : Model -> Html Msg
liveRegions m =
    let
        polite =
            case m.toast of
                Just toast ->
                    if toastKind toast /= "error" then
                        [ ( "toast-" ++ String.fromInt toast.id, text toast.message ) ]

                    else
                        []

                Nothing ->
                    []

        phase =
            if m.busy && m.phase /= "" then
                [ ( "phase-" ++ announcedPhase m.phase ++ (largeFileMessage m |> Maybe.withDefault "")
                  , text (announcedPhase m.phase ++ (largeFileMessage m |> Maybe.map (\message -> ". " ++ message) |> Maybe.withDefault ""))
                  )
                ]

            else
                []

        alert =
            case m.toast of
                Just toast ->
                    if toastKind toast == "error" then
                        [ ( "toast-" ++ String.fromInt toast.id, text toast.message ) ]

                    else
                        []

                Nothing ->
                    []

        -- Only added children are announced, so a confirmation that stays
        -- while new work runs is not repeated when a phase changes.
        region role entries =
            Keyed.node "div" [ attribute "role" role, attribute "aria-atomic" "false", class ("live-" ++ role) ] (List.map (\( key, content ) -> ( key, span [] [ content ] )) entries)
    in
    div [ class "live-announcer visually-hidden" ]
        [ region "status" (polite ++ phase)
        , region "alert" alert
        ]


statusView : Model -> Html Msg
statusView m =
    Keyed.node "aside"
        [ class "toast-region", attribute "aria-label" "Notifications" ]
        ([ if m.busy then
            Just
                ( "progress"
                , div [ class "toast toast-progress", attribute "data-kind" "progress" ]
                    [ div [ class "toast-progress-label", attribute "aria-hidden" "true" ]
                        [ span [] [ text m.phase ], span [] [ text (String.fromInt m.progress ++ "%") ] ]
                    , Feedback.progress [] { label = m.phase, value = Just m.progress }
                    , case largeFileMessage m of
                        Just message ->
                            p [ class "large-file-status" ] [ text message ]

                        Nothing ->
                            text ""
                    , Button.content []
                        { variant = Button.Secondary, disabled = m.sending, busy = False, className = "toast-action" }
                        [ text
                            (if m.phase == "Checking PDFs" then
                                "Cancel inspection"

                             else
                                "Cancel"
                            )
                        ]
                        Cancel
                    ]
                )

           else
            Nothing
         , m.toast
            |> Maybe.map
                (\toast ->
                    ( String.fromInt toast.id
                    , div [ class "toast", attribute "data-kind" (toastKind toast) ]
                        [ p [] [ text toast.message ]
                        , div [ class "toast-actions" ]
                            [ if toast.retry && List.member toast.kind [ "error", "cancel", "preview" ] && not (preparationFailed m) then
                                Button.content []
                                    { variant = Button.Secondary, disabled = m.busy, busy = False, className = "toast-action" }
                                    [ text
                                        (if toast.kind == "preview" then
                                            "Retry preview"

                                         else
                                            "Retry"
                                        )
                                    ]
                                    (if toast.kind == "preview" then
                                        RetryPreview

                                     else
                                        Retry
                                    )

                              else
                                text ""
                            , Button.content [ attribute "aria-label" "Dismiss notification" ] { variant = Button.Quiet, disabled = False, busy = False, className = "toast-dismiss" } [ text "×" ] (DismissToast toast.id)
                            ]
                        ]
                    )
                )
         ]
            |> List.filterMap identity
        )


emptyView : Model -> Html Msg
emptyView m =
    let
        description op =
            case op of
                PdfImage ->
                    "Save PDF pages as PNG or JPEG images."

                Split ->
                    "Save selected pages as one PDF or separate files."

                Merge ->
                    "Combine two or more PDFs in your chosen order."

                ImagePdf ->
                    "Turn PNG or JPEG images into a PDF."

                YardSign ->
                    "Size PDF artwork for a finished sign with bleed."

                Impose ->
                    "Arrange artwork on print sheets with bleed and duplex options."

        formats =
            case m.preferredTool of
                Just ImagePdf ->
                    "PNG or JPEG. One image per PDF page."

                Just Merge ->
                    "Two or more PDFs."

                Just PdfImage ->
                    "One or more PDFs."

                Just YardSign ->
                    "One PDF. Each page becomes a sign."

                Just Split ->
                    "One PDF. Choose which pages to keep after upload."

                Just Impose ->
                    "PDF, PNG or JPEG artwork."

                _ ->
                    "PDF, PNG, and JPEG supported"
    in
    div [ class "home-view" ]
        [ div [ class "home-content" ]
            [ header [ class "home-header" ] [ h1 [] [ text "PDF Tools" ], themeToggle m ]
            , Card.view [ id "upload-card", attribute "role" "region", attribute "aria-label" "Upload files" ]
                [ div [ class "empty-state-content" ]
                    [ div [ class "empty-intro" ]
                        [ h2 [] [ text (Maybe.map operationLabel m.preferredTool |> Maybe.withDefault "Drop files here") ]
                        , p [ id "empty-state-description", class "empty-formats" ] [ text formats ]
                        ]
                    , Button.content [ id "browse-files", attribute "aria-describedby" "empty-state-description" ] { variant = Button.Primary, disabled = m.busy, busy = False, className = "primary-button" } [ text "Browse files" ] (Browse False)
                    , if m.preferredTool /= Nothing then
                        p [ class "upload-drop-hint" ] [ text "Or drop files here" ]

                      else
                        text ""
                    , if m.preferredTool == Just YardSign then
                        connectorPanel m

                      else
                        text ""
                    ]
                ]
            , section [ class "home-tools", attribute "aria-labelledby" "home-tools-title" ]
                [ h2 [ id "home-tools-title" ] [ text "Choose a tool" ]
                , div [ class "home-tool-list", attribute "role" "group", attribute "aria-label" "Choose a PDF tool" ]
                    (List.map
                        (\op ->
                            Button.content
                                [ attribute "aria-pressed"
                                    (if m.preferredTool == Just op then
                                        "true"

                                     else
                                        "false"
                                    )
                                ]
                                { variant = Button.Secondary, disabled = m.busy, busy = False, className = "home-tool-choice" }
                                [ span [ class "home-tool-name" ] [ span [] [ text (operationLabel op) ], setupArrow True ]
                                , span [ class "home-tool-description" ] [ text (description op) ]
                                ]
                                (ChooseTool op)
                        )
                        [ PdfImage, Split, Merge, ImagePdf, Impose, YardSign ]
                    )
                ]
            ]
        ]


connectorPanel : Model -> Html Msg
connectorPanel m =
    let
        status =
            case m.connector of
                Available ->
                    "VersaWorks is available."

                Checking ->
                    "Checking for VersaWorks…"

                Unavailable reason ->
                    reason

                NotChecked ->
                    ""
    in
    Html.details [ class "yard-connector" ]
        [ Html.summary [] [ text "VersaWorks" ]
        , div [ class "yard-connector-content" ]
            [ p [ class "field-help", attribute "role" "status" ] [ text status ]
            , case m.connector of
                Unavailable _ ->
                    Button.view [] { variant = Button.Secondary, disabled = m.busy, busy = False, className = "" } "Retry detection" CheckConnector

                _ ->
                    text ""
            , if List.isEmpty m.files then
                text ""

              else
                Button.view [] { variant = Button.Secondary, disabled = not (canSendYard m), busy = False, className = "" } "Send to VersaWorks" SendYard
            ]
        ]


yardSizeSelector : Model -> Html Msg
yardSizeSelector m =
    let
        optionFor (( w, h ) as size) =
            ( yardPresetKey size
            , String.fromInt w
                ++ " × "
                ++ String.fromInt h
                ++ (if w < h then
                        " portrait"

                    else
                        " landscape"
                   )
            )
    in
    DaField.select [] (DaField.config "yard-size" "Finished size (in)") { value = Maybe.map yardPresetKey m.yardPreset |> Maybe.withDefault "custom", onInput = Field "yard-size", options = fieldOptions (List.map optionFor yardPresets ++ [ ( "custom", "Custom" ) ]) }


yardDimension : String -> String -> String -> Html Msg
yardDimension key dimensionLabel draft =
    let
        config =
            DaField.config ("yard-" ++ key) (dimensionLabel ++ " (in)")
    in
    DaField.input []
        { config
            | error =
                if validYardDimension draft then
                    Nothing

                else
                    Just
                        (if String.contains "," draft then
                            "Use a point for decimals, like 12.5."

                         else
                            V.numberRange 0.01 199.5
                        )
        }
        { value = draft, onInput = Field ("yard-" ++ key), kind = DaField.Decimal }


queueView : Model -> Html Msg
queueView m =
    section [ classList [ ( "file-queue", True ), ( "single-file", List.length m.files == 1 ) ], attribute "aria-label" "Selected files" ]
        [ div [ class "file-queue-head" ]
            [ div [ class "queue-heading" ] [ h2 [] [ text "Files" ], span [ class "count-badge" ] [ text (String.fromInt (List.length m.files)) ] ]
            , div [ class "file-queue-actions" ]
                [ Button.view [ id "add-files" ] { variant = Button.Secondary, disabled = m.busy, busy = False, className = "" } "Add files" (Browse True)
                , if m.operation /= Impose then
                    Button.view [ id "organize-files" ] { variant = Button.Quiet, disabled = m.busy, busy = False, className = "" } "Organize pages" OpenPages

                  else
                    text ""
                ]
            ]
        , fileList m
        ]


{-| Da.FileList's rows, with file names that truncate in the middle so the end
of each name and its extension stay visible.
-}
fileList : Model -> Html Msg
fileList m =
    let
        danger =
            Button.danger

        item f =
            let
                name =
                    File.name f.file
            in
            { id = String.fromInt f.id
            , label = name
            , content =
                div [ class "da-file-list__meta" ]
                    [ span [ class "da-file-list__name middle-truncate", title name ] (FileName.parts name)
                    , small [ class "da-file-list__detail" ]
                        [ text
                            (if isPdf f.file then
                                String.fromInt f.pages
                                    ++ (if f.pages == 1 then
                                            " page"

                                        else
                                            " pages"
                                       )

                             else
                                "300 DPI"
                            )
                        ]
                    ]
            }

        remove entry =
            [ Button.icon [] { danger | disabled = m.busy } ("Remove: " ++ entry.label) (text "×") (String.toInt entry.id |> Maybe.map Remove |> Maybe.withDefault NoOp) ]
    in
    div [ class "da-file-list" ]
        [ if List.length m.files > 1 then
            p [ class "field-help file-queue-help" ] [ text "Drag files to change their order, or use the arrow buttons. On a focused row, Alt with the up or down arrow key also moves it." ]

          else
            text ""
        , Reorderable.viewWithActions []
            { id = "file-queue", label = "Selected files", moveUp = "Move up", moveDown = "Move down" }
            remove
            { items = List.map item m.files, state = m.fileOrder, disabled = m.busy, onChange = Reordered }
        ]


pageChoices : Model -> Html Msg
pageChoices m =
    let
        current =
            if m.operation == Split then
                m.extractPages

            else
                m.imagePages
    in
    div [ class "page-selection" ]
        [ if m.pageOrder /= [] && m.pageOrder /= Organizer.identity m then
            p [ class "page-order-note" ] [ text "Using your custom page order. Page ranges refer to the new positions." ]

          else
            text ""
        , fieldset [ class "field page-choice" ]
            [ legend [] [ text "Pages" ]
            , div [ class "page-selection-actions" ]
                [ Button.content
                    [ attribute "aria-pressed"
                        (if current == "all" then
                            "true"

                         else
                            "false"
                        )
                    ]
                    { variant = Button.Secondary, disabled = False, busy = False, className = "" }
                    [ text "All pages" ]
                    (Field "pages" "all")
                , Button.content
                    [ id "range-trigger"
                    , attribute "aria-haspopup" "dialog"
                    , attribute "aria-pressed"
                        (if current /= "all" then
                            "true"

                         else
                            "false"
                        )
                    ]
                    { variant = Button.Secondary, disabled = False, busy = False, className = "" }
                    [ text "Page range" ]
                    (OpenDialog "range")
                ]
            , if current /= "all" then
                small [] [ text current ]

              else
                text ""
            ]
        ]


genericView : Model -> Html Msg
genericView m =
    let
        current =
            if m.operation == Split then
                m.extractPages

            else
                m.imagePages

        validPages =
            not (List.member m.operation [ PdfImage, Split ]) || current == "all" || Result.toMaybe (V.pages (List.sum (List.map .pages m.files)) current) /= Nothing

        validChunk =
            m.operation /= Split || m.outputMode /= "chunks" || Result.toMaybe (V.whole 1 1000 m.chunk) /= Nothing

        fields =
            case m.operation of
                PdfImage ->
                    [ pageChoices m
                    , choices "Image format" "target" m.target [ ( "png", "PNG" ), ( "jpeg", "JPEG" ) ]
                    , choices "Quality" "quality" m.quality [ ( "screen", "Screen" ), ( "print", "Standard" ), ( "high", "High" ) ]
                    , small [ class "field-help" ]
                        [ text
                            (case m.quality of
                                "print" ->
                                    "300 DPI · print quality"

                                "high" ->
                                    "600 DPI · high quality"

                                _ ->
                                    "144 DPI · screen quality"
                            )
                        ]
                    ]

                Split ->
                    [ pageChoices m
                    , choices "Output" "output" m.outputMode [ ( "individual", "One PDF per page" ), ( "combined", "One PDF" ), ( "chunks", "Page groups" ) ]
                    , if m.outputMode == "chunks" then
                        let
                            config =
                                DaField.config "extract-chunk-size" "Pages per chunk"
                        in
                        DaField.input []
                            { config
                                | description = Just "Consecutive groups of selected pages."
                                , error =
                                    if validChunk then
                                        Nothing

                                    else
                                        Just (V.wholeRange 1 1000)
                            }
                            { value = m.chunk, onInput = Field "chunk", kind = DaField.Integer }

                      else
                        text ""
                    ]

                ImagePdf ->
                    [ p [ class "field-help" ] [ text "Each page matches its image at 300 DPI. One image per page." ] ]

                _ ->
                    [ p [ class "field-help" ] [ text "Put PDFs in order and combine them into one file." ] ]

        action =
            case m.operation of
                PdfImage ->
                    "Download images"

                Split ->
                    if m.outputMode == "combined" then
                        "Download PDF"

                    else
                        "Download ZIP"

                ImagePdf ->
                    "Create PDF"

                _ ->
                    "Download PDF"
    in
    div [ classList [ ( "workspace-grid ordered-files", True ), ( "file-action-workspace", List.member m.operation [ Merge, ImagePdf ] ) ] ]
        [ queueView m
        , Html.form [ class "tool-form", attribute "aria-label" (Model.operationLabel m.operation ++ " settings"), onSubmit Submit ]
            [ fieldset [ class "tool-form-fields", disabled m.busy ] fields
            , p [ class "output-summary", attribute "role" "status", attribute "aria-atomic" "true" ] [ text (OutputSummary.generic m) ]
            , div [ class "submit-row" ] [ Button.submitContent [ id "export-submit" ] { variant = Button.Primary, disabled = m.busy || not validPages || not validChunk, busy = False, className = "primary-button" } [ text action ] ]
            ]
        ]


yardView : Model -> Html Msg
yardView m =
    let
        scaling =
            DaField.config "yard-mode" "Artwork fit"

        scalingHelp =
            case m.yardMode of
                "fill" ->
                    "Keeps proportions. Edges may be cropped."

                "stretch" ->
                    "Fills the sign. Proportions may change."

                _ ->
                    "Keeps all artwork in proportion. Margins may remain."
    in
    div [ class "yard-workspace" ]
        [ case List.head m.files of
            Just file ->
                section [ class "yard-source", attribute "aria-label" "Selected PDF" ]
                    [ p [ class "yard-source-name" ] [ text (File.name file.file) ]
                    , div [ class "yard-source-actions" ]
                        [ Button.view [ id "replace-pdf" ] { variant = Button.Secondary, disabled = m.busy, busy = False, className = "" } "Replace PDF" (Browse False)
                        , Button.content [ attribute "aria-label" "Remove PDF" ] { variant = Button.Quiet, disabled = m.busy, busy = False, className = "" } [ text "Remove" ] (Remove file.id)
                        ]
                    ]

            Nothing ->
                text ""
        , Html.form [ class "yard-form", attribute "aria-label" "Yard Signs settings", onSubmit Submit ]
            [ fieldset [ class "tool-form-fields yard-settings", disabled m.busy ]
                [ yardSizeSelector m
                , if m.yardPreset == Nothing then
                    div [ class "yard-dimensions" ] [ yardDimension "width" "Width" m.yardWidth, yardDimension "height" "Height" m.yardHeight ]

                  else
                    text ""
                , DaField.segmented []
                    { scaling | description = Just scalingHelp }
                    { value = m.yardMode, onSelect = Field "yard-mode", options = fieldOptions [ ( "fit", "Fit" ), ( "fill", "Fill" ), ( "stretch", "Stretch" ) ] }
                ]
            , div [ class "yard-export" ]
                [ Button.submit [ id "yard-download" ] { variant = Button.Primary, disabled = m.busy || not (validYardSettings m), busy = False, className = "primary-button" } "Download PDF"
                , connectorPanel m
                , p [ class "yard-delivery field-help", attribute "role" "status" ] [ text m.delivery ]
                ]

            -- After the export actions, so keyboard order follows the visual
            -- order: settings and export on the left, then the proof.
            , yardProofView m
            ]
        ]


yardProofView : Model -> Html Msg
yardProofView m =
    let
        proof =
            m.yardProof

        count =
            Organizer.count m

        ( w, h ) =
            yardDimensions m

        full dimension =
            String.toFloat dimension |> Maybe.withDefault 0 |> (+) 0.5 |> String.fromFloat

        pageButton label forward page =
            Button.icon []
                { variant = Button.Secondary, disabled = page < 1 || page > count, busy = False, className = "" }
                label
                (setupArrow forward)
                (YardPage page)

        message value_ =
            p [ attribute "role" "status" ] [ text value_ ]
    in
    section [ class "yard-proof", attribute "aria-labelledby" "yard-proof-title" ]
        [ div [ class "yard-proof-heading" ]
            [ h2 [ id "yard-proof-title" ] [ text "Sign proof" ]
            , if count > 1 then
                div [ class "yard-proof-pages", attribute "role" "group", attribute "aria-label" "Proof pages" ]
                    [ pageButton "Previous page" False (proof.page - 1)
                    , span [ attribute "role" "status" ] [ text ("Page " ++ String.fromInt proof.page ++ " of " ++ String.fromInt count) ]
                    , pageButton "Next page" True (proof.page + 1)
                    ]

              else
                text ""
            ]
        , div [ class "sheet-stage yard-proof-stage" ]
            [ if not (validYardSettings m) then
                message "Enter a valid finished size to see the proof."

              else if proof.error /= "" then
                div [ class "yard-proof-feedback" ] [ message ("Proof unavailable. " ++ proof.error), btn "Retry proof" RetryYardProof ]

              else if proof.url == "" then
                message "Rendering sign proof…"

              else
                Svg.svg [ SA.viewBox ("0 0 " ++ full w ++ " " ++ full h), attribute "role" "img", attribute "aria-label" ("Output proof, page " ++ String.fromInt proof.page) ]
                    [ Svg.rect [ SA.width (full w), SA.height (full h), SA.fill "white" ] []
                    , Svg.image [ attribute "href" proof.url, SA.width (full w), SA.height (full h), SA.preserveAspectRatio "none" ] []
                    , Svg.rect [ SA.class "yard-trim", SA.x "0.25", SA.y "0.25", SA.width w, SA.height h, SA.fill "none", attribute "vector-effect" "non-scaling-stroke" ] []
                    ]
            ]
        , if validYardSettings m then
            div [ class "yard-proof-footer" ]
                [ small [] [ text (OutputSummary.generic m) ]
                , if proof.url /= "" then
                    small [ class "yard-trim-label" ] [ text "Trim line" ]

                  else
                    text ""
                ]

          else
            text ""
        ]


setupValid : Model -> Bool
setupValid m =
    m.chosenWidth && m.chosenHeight && m.request.quantityRequested > 0 && m.request.quantityRequested <= 10000 && Dict.isEmpty (Dict.filter (\k _ -> String.startsWith "invalid:" k) m.drafts) && Dict.isEmpty (Dict.filter (\_ v -> Result.toMaybe (V.whole 0 10000 v) == Nothing) m.quantityDrafts)


imposeView : Model -> Html Msg
imposeView m =
    section
        [ classList [ ( "gang-workspace embedded compact has-layout", True ), ( "elm-impose-busy", m.busy ) ]
        , attribute "data-layout-state"
            (if not (setupValid m) then
                "invalid"

             else if m.layoutReady then
                "ready"

             else if m.error /= "" || m.layoutError /= "" then
                "error"

             else
                "pending"
            )
        ]
        [ if m.source == Nothing then
            preparationView m

          else
            div [ classList [ ( "gang-grid", True ), ( "elm-impose-grid", True ), ( "elm-preview-active", m.rail == "preview" ) ] ]
                [ div [ class "gang-rail-switcher", attribute "role" "tablist", attribute "aria-label" "Imposition workspace sections" ]
                    [ Button.content
                        [ id "gang-setup-tab"
                        , attribute "role" "tab"
                        , attribute "aria-controls" "gang-setup-panel"
                        , tabindex
                            (if m.rail == "preview" then
                                -1

                             else
                                0
                            )
                        , preventDefaultOn "keydown" (railTabKey "setup")
                        , attribute "aria-selected"
                            (if m.rail /= "preview" then
                                "true"

                             else
                                "false"
                            )
                        ]
                        { variant = Button.Secondary, disabled = False, busy = False, className = "" }
                        [ text "Setup" ]
                        (SetRail "setup")
                    , Button.content
                        [ id "gang-preview-tab"
                        , attribute "role" "tab"
                        , attribute "aria-controls" "gang-preview-panel"
                        , tabindex
                            (if m.rail == "preview" then
                                0

                             else
                                -1
                            )
                        , preventDefaultOn "keydown" (railTabKey "preview")
                        , attribute "aria-selected"
                            (if m.rail == "preview" then
                                "true"

                             else
                                "false"
                            )
                        ]
                        { variant = Button.Secondary, disabled = False, busy = False, className = "" }
                        [ text "Preview" ]
                        (SetRail "preview")
                    ]
                , setupView m
                , toolbarView m
                , Preview.view m
                ]
        ]


railTabKey : String -> D.Decoder ( Msg, Bool )
railTabKey current =
    D.field "key" D.string
        |> D.andThen
            (\key ->
                case key of
                    "ArrowRight" ->
                        D.succeed
                            ( SetRail
                                (if current == "setup" then
                                    "preview"

                                 else
                                    "setup"
                                )
                            , True
                            )

                    "ArrowLeft" ->
                        D.succeed
                            ( SetRail
                                (if current == "setup" then
                                    "preview"

                                 else
                                    "setup"
                                )
                            , True
                            )

                    "Home" ->
                        D.succeed ( SetRail "setup", True )

                    "End" ->
                        D.succeed ( SetRail "preview", True )

                    _ ->
                        D.fail "Not a workspace tab navigation key"
            )


setupTabKey : Int -> D.Decoder ( Msg, Bool )
setupTabKey index =
    D.field "key" D.string
        |> D.andThen
            (\key ->
                case key of
                    "ArrowRight" ->
                        D.succeed ( SetStep (modBy 3 (index + 1)), True )

                    "ArrowLeft" ->
                        D.succeed ( SetStep (modBy 3 (index - 1)), True )

                    "Home" ->
                        D.succeed ( SetStep 0, True )

                    "End" ->
                        D.succeed ( SetStep 2, True )

                    _ ->
                        D.fail "Not a setup tab navigation key"
            )


setupView : Model -> Html Msg
setupView m =
    let
        r =
            m.request

        manual =
            Maybe.withDefault { rows = 1, columns = 1, rotationDegrees = 0, margins = Nothing } r.manual

        duplex =
            Maybe.withDefault { flipEdge = A.DuplexFlipEdgeLongEdge, rotateBack180 = False, backAlignment = "" } r.duplex

        source =
            Maybe.map .analysis m.source

        detectedBleed =
            source |> Maybe.map .likelyBleed

        hasDetectedBleed =
            detectedBleed |> Maybe.map .detected |> Maybe.withDefault False

        detectedAmount =
            detectedBleed |> Maybe.map .amountPerSide |> Maybe.withDefault 0

        bleedAmount =
            Maybe.withDefault detectedAmount r.sourceBleedOverride

        controls =
            case m.step of
                0 ->
                    [ h2 [] [ text "Finished piece size" ]
                    , p [ class "field-help setup-intro" ] [ text "The size of each piece after cutting. We start with the size detected in your artwork." ]
                    , div [ class "field-grid two" ] [ numberField m "Width (in)" "finished-width" r.finishedCutSize.width, numberField m "Height (in)" "finished-height" r.finishedCutSize.height ]
                    , sizeNoticeView m
                    , details
                        (class "setup-options size-layout-options"
                            :: (if r.layoutMode == A.LayoutModeManual then
                                    [ attribute "open" "" ]

                                else
                                    []
                               )
                        )
                        [ summary [] [ text "Orientation and layout" ]
                        , div [ class "setup-options-content" ]
                            [ dropdownView (orientationDropdown m)
                            , choices "Sheet arrangements"
                                "layout"
                                (if r.layoutMode == A.LayoutModeManual then
                                    "manual"

                                 else
                                    "maxPieces"
                                )
                                [ ( "maxPieces", "Max per sheet" ), ( "manual", "Custom grid" ) ]
                            , if r.layoutMode == A.LayoutModeManual then
                                div [ class "field-grid two" ] [ numberField m "Rows" "rows" (toFloat manual.rows), numberField m "Columns" "columns" (toFloat manual.columns) ]

                              else
                                p [ class "field-help" ] [ text "We arrange as many pieces as will fit on each sheet. Choose Custom grid to set rows and columns yourself." ]
                            ]
                        ]
                    , if not m.chosenWidth || not m.chosenHeight then
                        p [ class "field-help" ] [ text "Choose both finished dimensions or apply a preset." ]

                      else
                        text ""
                    , section [ class "impose-artwork-files", attribute "aria-label" "Artwork files" ]
                        [ div [ class "artwork-files-heading" ]
                            [ h3 [] [ text "Artwork files" ]
                            , p [ class "field-help" ]
                                [ text
                                    (String.fromInt (Maybe.withDefault 0 r.sourcePageCount)
                                        ++ (if r.sourcePageCount == Just 1 then
                                                " page of artwork"

                                            else
                                                " pages of artwork"
                                           )
                                    )
                                ]
                            ]
                        , queueView m
                        ]
                    ]

                1 ->
                    [ h2 [] [ text "Quantity and sheet" ]
                    , choices "How should these pages print?"
                        "mode"
                        (if r.impositionMode == A.ImpositionModeRepeat then
                            "repeat"

                         else
                            "unique"
                        )
                        [ ( "unique", "Use each page once" ), ( "repeat", "Repeat pages" ) ]
                    , if r.impositionMode == A.ImpositionModeRepeat then
                        if List.length (I.quantities r) == 1 then
                            numberField m "Copies" "copies" (toFloat r.quantityRequested)

                        else
                            div [ class "repeat-quantity-section", attribute "role" "group", attribute "aria-label" "Copy quantities" ]
                                [ span [ class "quantity-summary-label" ] [ text "Copy quantities" ]
                                , strong [ class "quantity-summary-total" ] [ text (String.fromInt r.quantityRequested ++ " total copies") ]
                                , p [ class "quantity-summary-detail" ]
                                    [ text
                                        (I.quantities r
                                            |> List.take 4
                                            |> List.indexedMap
                                                (\i n ->
                                                    (if r.sides == A.SidesDouble then
                                                        "Pages " ++ String.fromInt (i * 2 + 1) ++ "–" ++ String.fromInt (i * 2 + 2)

                                                     else
                                                        "Page " ++ String.fromInt (i + 1)
                                                    )
                                                        ++ ": "
                                                        ++ String.fromInt n
                                                )
                                            |> String.join " · "
                                        )
                                    , if List.length (I.quantities r) > 4 then
                                        text (" · +" ++ String.fromInt (List.length (I.quantities r) - 4) ++ " more")

                                      else
                                        text ""
                                    ]
                                , Button.content [ id "edit-copy-quantities", attribute "aria-label" "Edit copy quantities", attribute "aria-haspopup" "dialog" ] { variant = Button.Quiet, disabled = False, busy = False, className = "quantity-summary-edit" } [ text "Edit" ] (OpenDialog "quantities")
                                ]

                      else
                        text ""
                    , dropdownView (sheetDropdown m)
                    , if Dict.member "sheet-custom" m.drafts || sheetName r.parentSheetSize == "custom" then
                        div [ class "field-grid two" ] [ numberField m "Sheet width (in)" "sheet-width" r.parentSheetSize.width, numberField m "Sheet height (in)" "sheet-height" r.parentSheetSize.height ]

                      else
                        text ""
                    , sizeNoticeView m
                    , dropdownView (printingDropdown m)
                    , if modBy 2 (Maybe.withDefault 1 r.sourcePageCount) /= 0 then
                        p [ class "field-help" ] [ text "Double-sided printing needs an even number of artwork pages: one front and one back per pair." ]

                      else
                        text ""
                    , if r.sides == A.SidesDouble then
                        div [ class "duplex-setup" ]
                            [ dropdownView (flipDropdown m)
                            , p [ class "field-help" ] [ text "Match this to the printer’s duplex setting. Artwork turns automatically so the cut pieces have matching tops." ]
                            ]

                      else
                        text ""
                    , details
                        (class "setup-options"
                            :: (if Dict.keys m.drafts |> List.any (\key -> List.member key [ "invalid:gutter-horizontal", "invalid:gutter-vertical", "invalid:margin-top", "invalid:margin-right", "invalid:margin-bottom", "invalid:margin-left" ]) then
                                    [ attribute "open" "" ]

                                else
                                    []
                               )
                        )
                        [ summary [] [ text "Advanced sheet settings" ]
                        , div [ class "field-grid two" ] [ numberField m "Horizontal gutter (in)" "gutter-horizontal" r.gutter.horizontal, numberField m "Vertical gutter (in)" "gutter-vertical" r.gutter.vertical ]
                        , if r.sides == A.SidesDouble then
                            div []
                                [ check "Rotate back side 180°" "rotate-back" duplex.rotateBack180
                                , p [ class "field-help" ] [ text "Rotates the entire back sheet, including positions. This changes the required printer flip edge; check the print instructions above the preview." ]
                                ]

                          else
                            text ""
                        , if r.layoutMode == A.LayoutModeManual then
                            div []
                                [ check "Center grid automatically" "center" (manual.margins == Nothing)
                                , case manual.margins of
                                    Nothing ->
                                        text ""

                                    Just margins ->
                                        div [ class "field-grid two" ] [ numberField m "Top margin (in)" "margin-top" margins.top, numberField m "Right margin (in)" "margin-right" margins.right, numberField m "Bottom margin (in)" "margin-bottom" margins.bottom, numberField m "Left margin (in)" "margin-left" margins.left ]
                                ]

                          else
                            text ""
                        ]
                    ]

                _ ->
                    [ h2 [] [ text "Review your PDF" ]
                    , p [ class "setup-intro field-help" ] [ text "Check the sheet preview, then download your PDF for printing." ]
                    , p [ class "output-summary", attribute "role" "status", attribute "aria-atomic" "true" ] [ text (OutputSummary.imposed m) ]
                    , if (Dict.keys m.drafts |> List.any (\key -> List.member key [ "invalid:finished-width", "invalid:finished-height", "invalid:rows", "invalid:columns" ])) || sizeOverflow m /= Nothing then
                        btn "Check piece size and layout" (SetStep 0)

                      else
                        text ""
                    , if (Dict.keys m.drafts |> List.any (\key -> String.startsWith "invalid:" key && not (List.member key [ "invalid:finished-width", "invalid:finished-height", "invalid:rows", "invalid:columns", "invalid:source-bleed", "invalid:created-bleed" ]))) || not (Dict.isEmpty (Dict.filter (\_ draft -> Result.toMaybe (V.whole 0 10000 draft) == Nothing) m.quantityDrafts)) then
                        btn "Check sheet settings and copies" (SetStep 1)

                      else
                        text ""
                    , dl [ class "review-settings" ]
                        [ dt []
                            [ text
                                (if List.any (\override -> override.finishedCutSize /= Nothing) r.pageOverrides then
                                    "Default piece size"

                                 else
                                    "Finished piece"
                                )
                            ]
                        , dd [] [ text (I.dimensions r.finishedCutSize) ]
                        , dt [] [ text "Artwork" ]
                        , dd []
                            [ text
                                (String.fromInt (Maybe.withDefault 0 r.sourcePageCount)
                                    ++ (if r.sourcePageCount == Just 1 then
                                            " page"

                                        else
                                            " pages"
                                       )
                                )
                            ]
                        , dt [] [ text "Print size" ]
                        , dd [] [ text "Actual size (100%) in your printer settings" ]
                        ]
                    , details
                        (class "setup-options trim-options"
                            :: (if r.sourceBleedOverride /= Nothing || r.bleedOption == A.BleedOptionScaleToBleed || Dict.member "invalid:source-bleed" m.drafts || Dict.member "invalid:created-bleed" m.drafts then
                                    [ attribute "open" "" ]

                                else
                                    []
                               )
                        )
                        [ summary [] [ text "Trim and bleed options" ]
                        , div [ class "setup-options-content" ]
                            [ details
                                (class "bleed-source-setting"
                                    :: (if r.sourceBleedOverride /= Nothing || Dict.member "invalid:source-bleed" m.drafts then
                                            [ attribute "open" "" ]

                                        else
                                            []
                                       )
                                )
                                [ summary [ class "bleed-status" ]
                                    [ if hasDetectedBleed && r.sourceBleedOverride == Nothing then
                                        span [ class "bleed-detected-check", attribute "aria-hidden" "true" ] [ text "✓" ]

                                      else
                                        text ""
                                    , span [ class "bleed-status-copy" ]
                                        [ strong []
                                            [ text
                                                (if r.sourceBleedOverride /= Nothing then
                                                    "Manual PDF bleed"

                                                 else if hasDetectedBleed then
                                                    "PDF bleed detected"

                                                 else
                                                    "No uniform bleed detected"
                                                )
                                            ]
                                        , if hasDetectedBleed || r.sourceBleedOverride /= Nothing then
                                            span [] [ text (String.fromFloat bleedAmount ++ " in per side") ]

                                          else
                                            text ""
                                        ]
                                    , span [ class "bleed-edit-label" ]
                                        [ text
                                            (if hasDetectedBleed || r.sourceBleedOverride /= Nothing then
                                                "Edit"

                                             else
                                                "Enter manually"
                                            )
                                        ]
                                    ]
                                , numberField m "PDF bleed per side (in)" "source-bleed" bleedAmount
                                , if r.sourceBleedOverride /= Nothing then
                                    btn "Use auto-detected bleed" (Toggle "clear-bleed")

                                  else
                                    text ""
                                ]
                            , choices "Artwork at the cut line"
                                "bleed"
                                (if r.bleedOption == A.BleedOptionScaleToBleed then
                                    "scaleToBleed"

                                 else
                                    "useAsIs"
                                )
                                [ ( "useAsIs", "Keep fitted placement" ), ( "scaleToBleed", "Scale to add bleed" ) ]
                            , if r.bleedOption == A.BleedOptionScaleToBleed then
                                numberField m "Extend per side (in)" "created-bleed" r.createdBleedAmount

                              else
                                text ""
                            , p [ class "field-help" ] [ text "Bleed extends artwork beyond the cut line to help avoid white edges after trimming." ]
                            ]
                        ]
                    , div [ class "production-notes", attribute "role" "group", attribute "aria-label" "Print warnings" ] (Maybe.map (.warnings >> List.map (\w -> p [ class "field-help" ] [ text (w.problem ++ " " ++ w.impact ++ " " ++ w.fix) ])) m.layout |> Maybe.withDefault [])
                    ]
    in
    Keyed.node "section"
        [ id "gang-setup-panel", class "gang-panel gang-setup elm-setup", attribute "role" "tabpanel", attribute "aria-labelledby" "gang-setup-tab" ]
        [ ( "tabs"
          , nav [ class "setup-stepper", attribute "aria-label" "Print setup" ]
                [ ol [ attribute "role" "tablist", attribute "aria-label" "Print setup options" ]
                    (List.indexedMap
                        (\i t ->
                            li [ attribute "role" "presentation" ]
                                [ Button.content
                                    [ id ("setup-tab-" ++ String.fromInt i)
                                    , attribute "role" "tab"
                                    , attribute "aria-controls" "setup-tab-panel"
                                    , attribute "aria-selected"
                                        (if i == m.step then
                                            "true"

                                         else
                                            "false"
                                        )
                                    , tabindex
                                        (if i == m.step then
                                            0

                                         else
                                            -1
                                        )
                                    , preventDefaultOn "keydown" (setupTabKey i)
                                    ]
                                    { variant = Button.Secondary, disabled = False, busy = False, className = "" }
                                    [ span [ class "setup-step-label" ] [ text t ] ]
                                    (SetStep i)
                                ]
                        )
                        [ "Size", "Sheet", "Review" ]
                    )
                ]
          )
        , ( "fields-" ++ String.fromInt m.step
          , fieldset [ class "gang-setup-fields", disabled m.busy ]
                [ div [ id "setup-tab-panel", class "setup-step-panel", attribute "role" "tabpanel", attribute "aria-labelledby" ("setup-tab-" ++ String.fromInt m.step), tabindex 0 ]
                    (p [ class "setup-progress" ]
                        [ text
                            ("Step "
                                ++ String.fromInt (m.step + 1)
                                ++ " of 3 · "
                                ++ (if m.step == 2 then
                                        "Review and download"

                                    else
                                        "Set up your print sheet"
                                   )
                            )
                        ]
                        :: controls
                    )
                ]
          )
        , ( "actions"
          , div [ class "setup-step-actions elm-setup-actions" ]
                [ if m.step > 0 then
                    Button.content []
                        { variant = Button.Secondary, disabled = m.busy, busy = False, className = "ghost-button setup-back-button" }
                        [ setupArrow False
                        , text
                            (if m.step == 1 then
                                "Back: Size"

                             else
                                "Back: Sheet"
                            )
                        ]
                        (SetStep (m.step - 1))

                  else
                    text ""
                , if m.step == 2 then
                    Button.content [ id "download-imposed-pdf" ] { variant = Button.Primary, disabled = not (setupValid m) || m.busy || not m.layoutReady, busy = False, className = "primary-button setup-download-button" } [ text "Download imposed PDF" ] Submit

                  else
                    Button.content []
                        { variant = Button.Primary, disabled = m.busy, busy = False, className = "primary-button setup-continue-button" }
                        [ text
                            (if m.step == 0 then
                                "Next: Sheet"

                             else
                                "Next: Review"
                            )
                        , setupArrow True
                        ]
                        (SetStep (m.step + 1))
                ]
          )
        ]


{-| The automatic size's reduction, or why a chosen size does not fit. Neither
changes what the person entered.
-}
sizeNoticeView : Model -> Html Msg
sizeNoticeView m =
    case sizeOverflow m of
        Just reason ->
            p [ class "size-fit-notice", attribute "role" "status" ] [ text reason ]

        Nothing ->
            if m.sizeNotice /= "" then
                p [ class "size-fit-notice", attribute "role" "status" ] [ text m.sizeNotice ]

            else
                text ""


sheetName : A.SizeInches -> String
sheetName s =
    if s.width == 12 && s.height == 18 then
        "12x18"

    else if s.width == 8.5 && s.height == 11 then
        "8.5x11"

    else if s.width == 11 && s.height == 17 then
        "11x17"

    else if s.width == 13 && s.height == 19 then
        "13x19"

    else
        "custom"


toolbarView : Model -> Html Msg
toolbarView m =
    let
        sheetCount =
            Maybe.map .sheetsRequired m.layout |> Maybe.withDefault 1

        fit =
            Maybe.withDefault { mode = A.ArtworkFitModeContain, position = { x = 0.5, y = 0.5 } } m.request.artworkFit

        base =
            Popover.config "impose-presets" "Saved impose settings" "impose-presets-trigger" (SetPresetsOpen False)

        presets =
            { base | open = m.presetsOpen }

        fitting =
            DaField.config "fit" "Artwork fit"

        fittingDescription =
            "Fit keeps proportions and shows all artwork. Fill keeps proportions and crops to fill the finished size. Stretch scales width and height independently; this can distort artwork."
    in
    section [ class "impose-workspace-toolbar elm-toolbar", attribute "aria-label" "Artwork and sheet preview controls" ]
        [ div [ class "artwork-fitting", Html.Attributes.title fittingDescription ]
            [ DaField.segmented []
                { fitting | disabled = m.busy, description = Just fittingDescription }
                { value =
                    case fit.mode of
                        A.ArtworkFitModeContain ->
                            "contain"

                        A.ArtworkFitModeCover ->
                            "cover"

                        A.ArtworkFitModeStretch ->
                            "stretch"
                , onSelect = Field "fit"
                , options = fieldOptions [ ( "contain", "Fit" ), ( "cover", "Fill" ), ( "stretch", "Stretch" ) ]
                }
            ]
        , details [ class "toolbar-more" ]
            [ summary [] [ text "Artwork tools" ]
            , div [ class "toolbar-more-actions" ]
                [ Button.view [ id "organize-toolbar" ] { variant = Button.Secondary, disabled = m.busy, busy = False, className = "" } "Organize pages" OpenPages
                , div [ class "elm-presets-menu" ]
                    [ Popover.trigger [] presets "Presets" (SetPresetsOpen (not m.presetsOpen))
                    , Popover.view [] presets [ savedView m ]
                    ]
                , p [ class "field-help" ] [ text fittingDescription ]
                ]
            ]
        , div [ class "preview-side-controls", attribute "role" "group", attribute "aria-label" "Preview side" ]
            [ if m.request.sides == A.SidesDouble then
                btn
                    (if m.back then
                        "Show front"

                     else
                        "Show back"
                    )
                    (Navigate m.sheet (not m.back))

              else
                text ""
            ]
        , div [ class "elm-preview-controls" ]
            [ div [ class "sheet-preview-nav" ]
                [ span [ class "sheet-nav-status", attribute "role" "status" ]
                    [ text
                        (if sheetCount == 1 then
                            "1 print sheet"

                         else
                            "Sheet " ++ String.fromInt (m.sheet + 1) ++ " of " ++ String.fromInt sheetCount
                        )
                    ]
                , if sheetCount > 1 then
                    Button.content [ attribute "aria-label" "Previous sheet" ] { variant = Button.Secondary, disabled = m.sheet == 0, busy = False, className = "ghost-button sheet-nav-button previous" } [ span [ class "sheet-nav-label" ] [ text "Previous sheet" ] ] (Navigate (Basics.max 0 (m.sheet - 1)) m.back)

                  else
                    text ""
                , if sheetCount > 1 then
                    Button.content [ attribute "aria-label" "Next sheet" ] { variant = Button.Secondary, disabled = m.sheet + 1 >= sheetCount, busy = False, className = "ghost-button sheet-nav-button next" } [ span [ class "sheet-nav-label" ] [ text "Next sheet" ] ] (Navigate (m.sheet + 1) m.back)

                  else
                    text ""
                ]
            ]
        ]


savedView : Model -> Html Msg
savedView m =
    div [ class "elm-saved" ]
        [ dropdownView (presetDropdown m)
        , textField "setup-name" "Setup name" m.nameError m.savedName (Field "name")
        , div [ class "elm-button-row" ]
            [ btn
                (if m.editingPreset == Nothing then
                    "Save preset"

                 else
                    "Update preset"
                )
                (Save "presets")
            , btn "Save as new preset" (Save "new-preset")
            , Button.content [] { variant = Button.Secondary, disabled = m.editingPreset == Nothing, busy = False, className = "ghost-button" } [ text "Rename" ] (Save "rename-preset")
            , btn "Save recent job" (Save "recent-jobs")
            ]
        , details []
            [ summary [] [ text "Manage presets" ]
            , ul []
                (List.map
                    (\p ->
                        li []
                            [ text p.name
                            , btn "Apply" (ApplyPreset p.id)
                            , if p.builtIn then
                                text ""

                              else
                                btn "Delete" (DeleteSaved "presets" p.id)
                            ]
                    )
                    m.presets
                )
            ]
        , details [] [ summary [] [ text "Recent jobs" ], ul [] (List.map (\p -> li [] [ text p.name, btn "Restore setup" (ApplySaved "recent-jobs" p.id), btn "Delete" (DeleteSaved "recent-jobs" p.id) ]) m.recent) ]
        ]


dialogView : Model -> Html Msg
dialogView m =
    let
        title =
            case m.dialog of
                "range" ->
                    "Choose a page range"

                "quantities" ->
                    "Edit copy quantities"

                _ ->
                    "Clear all files?"

        count =
            List.sum (List.map .pages m.files)

        subject =
            if List.length m.files > 1 then
                "These PDFs have"

            else
                "This PDF has"

        issue =
            case V.pagesIn subject count m.rangeDraft of
                Ok _ ->
                    Nothing

                Err reason ->
                    Just reason

        content =
            case m.dialog of
                "range" ->
                    let
                        range =
                            DaField.config "range-input" "Pages"
                    in
                    [ DaField.input [ onBlur CheckRange ]
                        { range
                            | description =
                                Just
                                    (subject
                                        ++ " "
                                        ++ String.fromInt count
                                        ++ (if count == 1 then
                                                " page."

                                            else
                                                " pages."
                                           )
                                        ++ " Example: 1-3, 5, 8-10"
                                    )

                            -- The reason appears once the field is left or
                            -- applied, not while a range is still being typed.
                            , error =
                                if m.rangeChecked then
                                    issue

                                else
                                    Nothing
                        }
                        { value = m.rangeDraft, onInput = Field "range", kind = DaField.Text }
                    , primary "Apply range" ApplyDialog (issue /= Nothing)
                    ]

                "quantities" ->
                    [ p []
                        [ text
                            (if m.request.sides == A.SidesDouble then
                                "Copies apply per page pair."

                             else
                                "Set a default for every page, then adjust exceptions below."
                            )
                        ]
                    , let
                        bulk =
                            DaField.config "bulk-copy-quantity" "Copies for all"
                      in
                      DaField.input
                        [ preventDefaultOn "keydown"
                            (D.field "key" D.string
                                |> D.andThen
                                    (\key ->
                                        if key == "Enter" then
                                            D.succeed ( ApplyDialog, True )

                                        else
                                            D.fail "Not Enter"
                                    )
                            )
                        ]
                        { bulk
                            | error =
                                if Result.toMaybe (V.whole 1 10000 m.bulkDraft) == Nothing then
                                    Just (V.wholeRange 1 10000)

                                else
                                    Nothing
                        }
                        { value = m.bulkDraft, onInput = Field "bulk", kind = DaField.Integer }
                    , primary "Apply to all" ApplyDialog (Result.toMaybe (V.whole 1 10000 m.bulkDraft) == Nothing)
                    , div [ class "quantity-dialog-list" ]
                        (I.quantities m.request
                            |> List.indexedMap
                                (\i n ->
                                    let
                                        draft =
                                            Dict.get i m.quantityDrafts |> Maybe.withDefault (String.fromInt n)

                                        config =
                                            DaField.config ("page-copies-" ++ String.fromInt i)
                                                (if m.request.sides == A.SidesDouble then
                                                    "Pages " ++ String.fromInt (i * 2 + 1) ++ "–" ++ String.fromInt (i * 2 + 2) ++ " copies"

                                                 else
                                                    "Page " ++ String.fromInt (i + 1) ++ " copies"
                                                )
                                    in
                                    DaField.input []
                                        { config
                                            | error =
                                                if Result.toMaybe (V.whole 0 10000 draft) == Nothing then
                                                    Just (V.wholeRange 0 10000)

                                                else
                                                    Nothing
                                        }
                                        { value = draft, onInput = Quantity i, kind = DaField.Integer }
                                )
                        )
                    , primary "Done" DoneDialog (not (Dict.isEmpty (Dict.filter (\_ v -> Result.toMaybe (V.whole 0 10000 v) == Nothing) m.quantityDrafts)))
                    ]

                _ ->
                    [ p [] [ text "This removes every selected file and resets all tool settings." ], primary "Clear files" ApplyDialog False ]
    in
    let
        config =
            Dialog.config "workspace-dialog" title CloseDialog
    in
    Dialog.view []
        { config
            | open = True
            , initialFocus =
                Just
                    (if m.dialog == "range" then
                        "range-input"

                     else if m.dialog == "quantities" then
                        "bulk-copy-quantity"

                     else
                        "dialog-dismiss"
                    )
        }
        { body = [ Html.form [ class "elm-dialog-content", onSubmit ApplyDialog ] content ]
        , actions =
            [ Button.content [ id "dialog-dismiss" ]
                { variant = Button.Secondary, disabled = False, busy = False, className = "ghost-button" }
                [ text
                    (if m.dialog == "clear" then
                        "Keep working"

                     else
                        "Cancel"
                    )
                ]
                CloseDialog
            ]
        }


{-| Impose has no prepared artwork yet: preparation is running, failed, or was
stopped. Say which, name the files and why it failed, and offer Retry only when
retrying can help.
-}
preparationView : Model -> Html Msg
preparationView m =
    let
        files =
            if List.isEmpty m.pending then
                m.files

            else
                m.pending
    in
    div [ class "impose-preparation-region" ]
        [ if m.busy then
            p [] [ text "Preparing your artwork…" ]

          else
            div [ class "impose-preparation-failure" ]
                [ h2 [] [ text "The sheet couldn't open" ]
                , p [ class "impose-preparation-reason" ]
                    [ text
                        (if m.error /= "" then
                            m.error

                         else
                            "Artwork preparation stopped before the sheet opened."
                        )
                    ]
                , ul [ class "impose-preparation-files", attribute "aria-label" "Artwork files" ]
                    (List.map (\f -> li [ class "middle-truncate", title (File.name f.file) ] (FileName.parts (File.name f.file))) files)
                , div [ class "impose-preparation-actions" ]
                    [ if preparationRetry m then
                        Button.content [ id "retry-preparation" ] { variant = Button.Primary, disabled = False, busy = False, className = "primary-button" } [ text "Retry preparation" ] Retry

                      else
                        text ""
                    , Button.content [ id "choose-different-files" ]
                        { variant =
                            if preparationRetry m then
                                Button.Secondary

                            else
                                Button.Primary
                        , disabled = False
                        , busy = False
                        , className = ""
                        }
                        [ text "Choose different files" ]
                        (Browse False)
                    ]
                ]
        ]


{-| Retrying preparation can help after a transient failure or a stop, not
after the server rejected the artwork.
-}
preparationRetry : Model -> Bool
preparationRetry m =
    m.error == "" || m.retryKind /= ""


{-| The failed-preparation panel shows its own Retry, so its toast does not
repeat it.
-}
preparationFailed : Model -> Bool
preparationFailed m =
    m.operation == Impose && m.source == Nothing && not m.pageOrganizer && not (List.isEmpty m.files)


{-| A progress phase without its running counts, so "Rendering page 4" and
"Rendering page 5" are one announcement: "Rendering pages".
-}
announcedPhase : String -> String
announcedPhase phase =
    let
        words =
            String.words phase
                |> List.foldl
                    (\word ( kept, stopped ) ->
                        if stopped || String.any Char.isDigit word then
                            ( kept, True )

                        else
                            ( kept ++ [ word ], False )
                    )
                    ( [], False )
                |> Tuple.first
    in
    case List.reverse words of
        [] ->
            phase

        last :: rest ->
            if List.member last [ "page", "image" ] then
                String.join " " (List.reverse rest ++ [ last ++ "s" ])

            else
                String.join " " words
