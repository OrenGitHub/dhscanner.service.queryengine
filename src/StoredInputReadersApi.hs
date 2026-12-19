{-# LANGUAGE OverloadedStrings #-}

-- | Handler for the `SelectStoredInputReaders` kbapi query : the endpoints
-- that read back a stored column and pass what they read to a sink, each
-- with the read, the sink and the call sites from the endpoint down to the
-- read ( `templates/templateStoredInputReaders.pl` ).
module StoredInputReadersApi
    ( query
    ) where

import Kbapi (QueryResult(..))
import qualified Common
import qualified WithDataFlowPath as D
import qualified WithControlFlowReachableSinks as S
import qualified WithStoredInputReaders as Q
import ApiEnv (ApiEnv)
import JsonTemplate (runJsonTemplate, atomLocation, prologQuotedAtom, requireAll)
import Data.Aeson (FromJSON(..), withObject, (.:))
import Data.List (intercalate)

data Match = Match String String String String String S.Sink [ String ] deriving ( Show )

instance FromJSON Match where
    parseJSON = withObject "Match" (\o -> Match
        <$> o .: "endpoint"
        <*> o .: "model"
        <*> o .: "column"
        <*> o .: "dbRead"
        <*> o .: "sink"
        <*> o .: "sinkKind"
        <*> o .: "endpointToDBRead")

query :: Q.Features -> ApiEnv QueryResult
query features = do
    reply <- runJsonTemplate "StoredInputReaders" "templates/templateStoredInputReaders.pl"
        [ ("{DB_COLUMNS}", prologColumns (Q.dbColumns features))
        , ("{LIMIT_NUM_HOPS}", show (Q.maxNumInterProceduralHops features))
        , ("{LIMIT}", show (Q.maxNumMatches features))
        ]
    matches <- requireAll "StoredInputReaders" buildMatch reply
    pure (FoundStoredInputReaders Q.Content
        { Q.total = fromIntegral (length matches)
        , Q.matches = matches
        })

-- | `[ 'Post'-'*', 'User'-'email' ]`
prologColumns :: [ D.DBColumn ] -> String
prologColumns columns = "[" ++ intercalate ", " (map pair columns) ++ "]"
    where pair (D.DBColumn (Common.Model m) (Common.Column c)) = prologQuotedAtom m ++ "-" ++ prologQuotedAtom c

buildMatch :: Match -> Maybe Q.Match
buildMatch (Match endpointAtom model column readAtom sinkAtom kind chainAtoms) = do
    endpoint <- atomLocation endpointAtom
    dbRead <- atomLocation readAtom
    sink <- atomLocation sinkAtom
    chain <- traverse atomLocation chainAtoms
    pure Q.Match
        { Q.endpoint = endpoint
        , Q.dbColumn = D.DBColumn (Common.Model model) (Common.Column column)
        , Q.dbRead = dbRead
        , Q.sink = sink
        , Q.sinkKind = kind
        , Q.endpointToDBRead = chain
        }
