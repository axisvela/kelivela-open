module Kelivela
    ( Client(..)
    , Transport
    , newClient
    , defaultTransport
    , info
    , createSandbox
    , getSandbox
    , attachSandbox
    , closeSandbox
    , waitSandbox
    , waitSandboxClosed
    , writeFile
    , readFile
    , listEntries
    , deleteFile
    , submitOperation
    , waitOperation
    ) where

import Control.Concurrent (threadDelay)
import Prelude hiding (readFile, writeFile)
import qualified Prelude as P
import qualified Control.Exception as E
import Data.Time.Clock.POSIX (getPOSIXTime)
import System.Directory (getTemporaryDirectory, removeFile)
import System.IO (hClose, hPutStr, openTempFile)
import System.Exit (ExitCode(..))
import System.Process (readProcessWithExitCode)
import Text.Printf (printf)

import Kelivela.Json

type Transport = String -> String -> [(String, String)] -> Maybe String -> IO (Int, String)

data Client = Client
    { clientBase :: String
    , clientToken :: String
    , clientTransport :: Transport
    }

newClient :: String -> String -> Transport -> Client
newClient base token transport = Client (trimTrailingSlash base ++ "/sandbox/v1") token transport

trimTrailingSlash :: String -> String
trimTrailingSlash = reverse . dropWhile (== '/') . reverse

defaultTransport :: Transport
defaultTransport method url headers body = do
    temp <- getTemporaryDirectory
    (configPath, configHandle) <- openTempFile temp "kelivela-config"
    (bodyPath, bodyHandle) <- openTempFile temp "kelivela-body"
    let headerLines =
            [ "header = \"" ++ name ++ ": " ++ escape value ++ "\"" | (name, value) <- headers ]
    hPutStr configHandle (unlines headerLines)
    hClose configHandle
    case body of
        Nothing -> hClose bodyHandle
        Just payload -> hPutStr bodyHandle payload >> hClose bodyHandle
    (code, out, err) <- readProcessWithExitCode "curl"
        ([ "-sS", "-X", method, "-K", configPath, "-o", bodyPath
         , "-w", "%{http_code}"
         ] ++ (if body == Nothing then [] else ["--data-binary", "@" ++ bodyPath]) ++ [url]) ""
    result <- E.try (P.readFile bodyPath) :: IO (Either IOError String)
    let payload = either (const "") id result
    removeFile configPath
    removeFile bodyPath
    if code /= ExitSuccess
        then ioError (userError ("kelivela: curl failed: " ++ err))
        else pure (read (filter (`elem` ['0'..'9']) out ++ "0"), payload)

escape :: String -> String
escape = concatMap (\c -> case c of
    '\\' -> "\\\\"
    '"' -> "\\\""
    _ -> [c])

request :: Client -> String -> String -> Maybe Json -> String -> IO Json
request client method path body key = do
    let headers = [("Authorization", "Bearer " ++ clientToken client)]
            ++ (if null key then [] else [("Idempotency-Key", key)])
    let payload = fmap (either id id . encodeJson) body
    (status, text) <- clientTransport client method (clientBase client ++ path) headers payload
    if status < 200 || status >= 300
        then do
            let parsed = either (const JNull) id (parseJson text)
            let errorValue = field "error" parsed
            let rawCode = asString (field "code" errorValue)
            let rawMessage = asString (field "message" errorValue)
            let code = if null rawCode then "UNAVAILABLE" else rawCode
            let message = if null rawMessage then "unexpected status" else rawMessage
            ioError (userError ("kelivela: " ++ code ++ ": " ++ message))
        else if null (filter (`notElem` " \t\r\n") text)
            then pure (JObject [])
            else case parseJson text of
                Left err -> ioError (userError ("kelivela: invalid JSON: " ++ err))
                Right value -> pure value

info :: Client -> IO Json
info client = request client "GET" "/info" Nothing ""

createSandbox :: Client -> String -> Json -> IO Json
createSandbox client key body
    | null key = ioError (userError "idempotencyKey is required")
    | otherwise = request client "POST" "/sandboxes" (Just body) key

getSandbox :: Client -> String -> IO Json
getSandbox client sandboxId = request client "GET" ("/sandboxes/" ++ sandboxId) Nothing ""

attachSandbox :: Client -> String -> IO Json
attachSandbox client sandboxId = request client "POST" ("/sandboxes/" ++ sandboxId ++ "/attach") Nothing ""

closeSandbox :: Client -> String -> String -> IO Json
closeSandbox client sandboxId key
    | null key = ioError (userError "idempotencyKey is required")
    | otherwise = request client "POST" ("/sandboxes/" ++ sandboxId ++ "/close") Nothing key

waitSandbox :: Client -> String -> Int -> Bool -> IO Json
waitSandbox client sandboxId timeoutMs closed = do
    started <- getPOSIXTime
    loop started
  where
    loop started = do
        value <- getSandbox client sandboxId
        let state = asString (field "state" value)
        let states = if closed then ["closed", "failed", "cleanup_unknown"]
                     else ["ready", "closed", "failed", "cleanup_unknown"]
        if state `elem` states
            then pure value
            else do
                now <- getPOSIXTime
                if (now - started) * 1000 >= fromIntegral timeoutMs
                    then ioError (userError ("kelivela: DEADLINE_EXCEEDED: sandbox " ++ sandboxId ++ " remained " ++ state))
                    else threadDelay 50000 >> loop started

waitSandboxClosed :: Client -> String -> Int -> IO Json
waitSandboxClosed client sandboxId timeoutMs = waitSandbox client sandboxId timeoutMs True

writeFile :: Client -> String -> String -> String -> IO Json
writeFile client sandboxId path content =
    request client "PUT" ("/sandboxes/" ++ sandboxId ++ "/files?path=" ++ path)
        (Just (JObject [("contentBase64", JString (base64Encode content))])) ""

readFile :: Client -> String -> String -> IO (String, Json)
readFile client sandboxId path = do
    value <- request client "GET" ("/sandboxes/" ++ sandboxId ++ "/files?path=" ++ path) Nothing ""
    let encoded = asString (field "contentBase64" value)
    pure (base64Decode encoded, value)

listEntries :: Client -> String -> String -> IO [Json]
listEntries client sandboxId path = do
    value <- request client "GET" ("/sandboxes/" ++ sandboxId ++ "/entries?path=" ++ path) Nothing ""
    pure (asArray (field "entries" value))

deleteFile :: Client -> String -> String -> Bool -> IO ()
deleteFile client sandboxId path recursive = do
    _ <- request client "DELETE"
        ("/sandboxes/" ++ sandboxId ++ "/files?path=" ++ path ++ (if recursive then "&recursive=true" else ""))
        Nothing ""
    pure ()

submitOperation :: Client -> String -> String -> Json -> IO Json
submitOperation client sandboxId key body
    | null key = ioError (userError "idempotencyKey is required")
    | otherwise = request client "POST" ("/sandboxes/" ++ sandboxId ++ "/operations") (Just body) key

waitOperation :: Client -> String -> Int -> IO Json
waitOperation client operationId timeoutMs = do
    started <- getPOSIXTime
    loop started
  where
    loop started = do
        value <- request client "GET" ("/operations/" ++ operationId) Nothing ""
        let state = asString (field "state" value)
        if state `elem` ["succeeded", "failed", "canceled", "outcome_unknown"]
            then pure value
            else do
                now <- getPOSIXTime
                if (now - started) * 1000 >= fromIntegral timeoutMs
                    then ioError (userError ("kelivela: DEADLINE_EXCEEDED: operation " ++ operationId ++ " remained " ++ state))
                    else threadDelay 50000 >> loop started

base64Encode :: String -> String
base64Encode input = chunks (map encodeByte input) ""
  where
    alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    encodeByte c = fromEnum c
    chunks [] acc = acc
    chunks [a] acc = acc ++ [alphabet !! (a `div` 4), alphabet !! ((a * 16) `mod` 64), '=', '=']
    chunks [a, b] acc = acc ++ [alphabet !! (a `div` 4), alphabet !! ((a * 16 + b `div` 16) `mod` 64), alphabet !! ((b * 4) `mod` 64), '=']
    chunks (a: b: c: rest) acc =
        chunks rest (acc ++ [alphabet !! (a `div` 4), alphabet !! ((a * 16 + b `div` 16) `mod` 64),
                             alphabet !! ((b * 4 + c `div` 64) `mod` 64), alphabet !! (c `mod` 64)])

base64Decode :: String -> String
base64Decode input = map (toEnum . fromIntegral) (decode (filter (/= '=') input))
  where
    alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    value c = maybe 0 id (lookup c (zip alphabet [0..]))
    decode [] = []
    decode [a] = [(value a * 4) `mod` 256]
    decode [a, b] = [(value a * 4 + value b `div` 16) `mod` 256]
    decode [a, b, c] = [(value a * 4 + value b `div` 16) `mod` 256, ((value b * 16) + (value c `div` 4)) `mod` 256]
    decode (a: b: c: d: rest) =
        [(value a * 4 + value b `div` 16) `mod` 256,
         ((value b * 16) + (value c `div` 4)) `mod` 256,
         ((value c * 64) + value d) `mod` 256] ++ decode rest

