module Validation exposing (normalizePages, number, numberRange, pages, pagesIn, whole, wholeRange)

{-| Field validation. Every message says what to enter in plain words, and
range messages share one sentence shape: "Enter a number from 0.01 to 100."
-}


numberRange : Float -> Float -> String
numberRange low high =
    "Enter a number from " ++ String.fromFloat low ++ " to " ++ String.fromFloat high ++ "."


wholeRange : Int -> Int -> String
wholeRange low high =
    "Enter a whole number from " ++ String.fromInt low ++ " to " ++ String.fromInt high ++ "."


{-| A decimal comma such as 12,5 is not read as a number; say how to write it
instead of guessing what was meant.
-}
decimalComma : String -> Bool
decimalComma draft =
    String.contains "," draft && String.toFloat (String.replace "," "." draft) /= Nothing


number : Float -> Float -> String -> Result String Float
number low high draft =
    case String.toFloat draft of
        Just n ->
            if String.endsWith "." draft || isNaN n || isInfinite n || n < low || n > high then
                Err (numberRange low high)

            else
                Ok n

        Nothing ->
            if decimalComma (String.trim draft) then
                Err "Use a point for decimals, like 12.5."

            else
                Err (numberRange low high)


whole : Int -> Int -> String -> Result String Int
whole low high draft =
    case String.toInt draft of
        Just n ->
            if n >= low && n <= high then
                Ok n

            else
                Err (wholeRange low high)

        Nothing ->
            Err (wholeRange low high)


{-| The page expression sent to the server: en and em dashes become hyphens,
spaces are tidied and empty items (from "1,,3" or a trailing comma) are dropped.
-}
normalizePages : String -> String
normalizePages draft =
    draft
        |> String.map
            (\c ->
                if List.member c [ '–', '—', '‒', '−', '‑' ] then
                    '-'

                else
                    c
            )
        |> String.split ","
        |> List.map (String.split "-" >> List.map String.trim >> String.join "-")
        |> List.filter ((/=) "")
        |> String.join ", "


pages : Int -> String -> Result String (List Int)
pages =
    pagesIn "This PDF has"


{-| Pages selected by an expression such as "1-3, 5", in source order. The
subject names what the page count belongs to, as in "This PDF has".
-}
pagesIn : String -> Int -> String -> Result String (List Int)
pagesIn subject count draft =
    let
        total =
            subject
                ++ " "
                ++ String.fromInt count
                ++ (if count == 1 then
                        " page."

                    else
                        " pages."
                   )

        format =
            "Use numbers, commas and dashes, like 1-3, 5."

        bound value =
            case String.toInt value of
                Just n ->
                    if n < 1 then
                        Err "Page numbers start at 1."

                    else if n > count then
                        Err ("Page " ++ String.fromInt n ++ " doesn't exist. " ++ total)

                    else
                        Ok n

                Nothing ->
                    Err format

        part value =
            case String.split "-" value of
                [ one ] ->
                    Result.map List.singleton (bound one)

                [ first, last ] ->
                    Result.map2 Tuple.pair (bound first) (bound last)
                        |> Result.andThen
                            (\( a, b ) ->
                                if a <= b then
                                    Ok (List.range a b)

                                else
                                    Err ("Start a range with its lower page: " ++ value ++ " should be " ++ last ++ "-" ++ first ++ ".")
                            )

                _ ->
                    Err format

        join item accumulated =
            Result.andThen (\xs -> Result.map ((++) xs) (part item)) accumulated

        items =
            normalizePages draft |> String.split ", " |> List.filter ((/=) "")
    in
    if List.isEmpty items then
        Err "Enter at least one page, like 1-3, 5."

    else
        List.foldl join (Ok []) items |> Result.map (\xs -> List.range 1 count |> List.filter (\n -> List.member n xs))
