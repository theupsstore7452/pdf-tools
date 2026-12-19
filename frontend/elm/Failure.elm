module Failure exposing (Failure(..), fromBridge, job, message, retryable, withFile)

{-| A failed request, kept with its HTTP status so the interface can decide what
to show and whether retrying can help. Server bodies are shown only when they
are short user-facing sentences from a 4xx response; 5xx bodies never are.
-}


type Failure
    = Unreachable
    | TimedOut
    | Rejected Int String
    | Unreadable


busy : String
busy =
    "The server is busy. Try again in a moment."


serverFault : String
serverFault =
    "Something went wrong on the server. Your files and settings are kept."


{-| Retrying helps only when the failure was transient or on the server side.
A rejected file or setting fails the same way again.
-}
retryable : Failure -> Bool
retryable failure =
    case failure of
        Unreachable ->
            True

        TimedOut ->
            True

        Rejected status _ ->
            status == 429 || status >= 500 || status == 408

        Unreadable ->
            True


readable : String -> Maybe String
readable body =
    let
        trimmed =
            String.trim body
    in
    if trimmed == "" || String.length trimmed > 200 || String.contains "\n" trimmed || List.any (\marker -> String.contains marker trimmed) [ "Error(", "Error {", "panicked", "internal:", "<html", "<!DOCTYPE" ] || List.member (String.toLower trimmed) reasonPhrases then
        Nothing

    else
        Just trimmed


{-| Bare HTTP reason phrases say less than the status-specific sentences.
-}
reasonPhrases : List String
reasonPhrases =
    [ "bad request", "payload too large", "request entity too large", "not found", "unprocessable entity", "too many requests", "unsupported media type", "length required", "request timeout" ]


message : Failure -> String
message failure =
    case failure of
        Unreachable ->
            "Could not reach the server. Check your connection and try again."

        TimedOut ->
            "The server took too long to respond. Your files and settings are kept."

        Rejected status body ->
            if status == 429 || status == 503 then
                busy

            else if status >= 500 then
                serverFault

            else
                case readable body of
                    Just text ->
                        text

                    Nothing ->
                        if status == 413 then
                            "The file is too large to upload."

                        else if status == 408 then
                            "The server took too long to respond. Your files and settings are kept."

                        else
                            "The server could not use this file or setting."

        Unreadable ->
            "The server sent an unexpected response. Your files and settings are kept."


{-| Name the file that failed when the server rejected it and the message does
not already name it.
-}
withFile : Maybe String -> Failure -> String
withFile name failure =
    let
        text =
            message failure
    in
    case ( name, failure ) of
        ( Just file, Rejected status _ ) ->
            if status < 500 && status /= 429 && status /= 408 && not (String.contains file text) then
                file ++ ": " ++ text

            else
                text

        _ ->
            text


{-| A background job's own error detail, or a generic sentence when the detail
is missing or not meant for people.
-}
job : String -> String
job detail =
    readable detail |> Maybe.withDefault "The job could not be completed. Your files and settings are kept."


{-| Browser-side fetch failures report the HTTP status when there was one;
status 0 means the request never reached the server.
-}
fromBridge : Int -> String -> Failure
fromBridge status body =
    if status == 0 then
        Unreachable

    else if status < 0 then
        Unreadable

    else
        Rejected status body
