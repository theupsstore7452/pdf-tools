module FileName exposing (parts)

{-| Long file names truncate in the middle: the start shortens with an
ellipsis while the end, including the extension, stays visible, so files that
differ only near the end remain distinguishable. Together the parts read as the
full name; the container still needs its own `title`.
-}

import Html exposing (Html, span, text)
import Html.Attributes exposing (class)


parts : String -> List (Html msg)
parts name =
    let
        characters =
            String.toList name

        tailLength =
            10
    in
    if List.length characters <= tailLength + 6 then
        [ span [ class "file-name-stem" ] [ text name ] ]

    else
        [ span [ class "file-name-stem" ] [ text (String.fromList (List.take (List.length characters - tailLength) characters)) ]
        , span [ class "file-name-tail" ] [ text (String.fromList (List.drop (List.length characters - tailLength) characters)) ]
        ]
