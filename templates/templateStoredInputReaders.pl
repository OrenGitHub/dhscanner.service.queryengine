:- style_check(-singleton).

% ------------------------------------------------------------------
% kbapi SelectStoredInputReaders
%
% The endpoints that read back a stored column and pass what they read
% to a sink : the read side of a stored ( second order ) taint finding.
%
%   1. the reads of any of the requested columns ( sinks_db_read_column/3 ;
%      a requested `'*'` matches a read of any column of its model, a read
%      of `'*'` matches any requested column ),
%   2. whose value reaches a sink call of the callable that holds it
%      ( intra procedural, `dataflow_reach/3` ) : a file operation, an open
%      redirect, an outbound request, a SQL query,
%   3. and every endpoint whose callgraph reaches that callable within
%      {LIMIT_NUM_HOPS} hops, with the call sites down to it
%      ( `callgraph_reach_bfs_parents/5`, once per endpoint ).
%
% Step 1 and 2 run first : with no such read, no endpoint is walked.
%
% Slots :
%
%   {KNOWLEDGE_BASE}   - path of the kb_XX.pl file to consult
%   {DB_COLUMNS}       - the columns, a list of 'Model'-'Column' quoted atoms
%   {LIMIT_NUM_HOPS}   - max callable to callable hops from an endpoint
%   {LIMIT}            - max number of matches
%
% Output : [ { endpoint, model, column, dbRead, sink, sinkKind,
% endpointToDBRead } ], location atoms ; `column` is the column read.
% ------------------------------------------------------------------

:- dynamic kb_called_from/2.
:- dynamic kb_call_resolved/2.
:- dynamic kb_class_def/3.
:- dynamic kb_arg_i_for_call/3.
:- dynamic kb_dataflow_edge/2.

:- [ '{KNOWLEDGE_BASE}' ].
:- [ 'predicates/api' ].
:- use_module(library(solution_sequences)).
:- use_module(library(http/json)).

% the intra procedural edges from a read to its sink : enough for a value
% read, decoded, indexed and passed on ( the read is often a field of a
% model, its sink a few calls of the same method further )
max_read_to_sink_edges(20).

main :-
    Columns = {DB_COLUMNS},
    NumHops = {LIMIT_NUM_HOPS},
    Limit = {LIMIT},
    findall(stored(R, M, C), stored_read(Columns, R, M, C), Reads0),
    sort(Reads0, Reads),
    findall(S-K, distinct(S, sink_kind_(S, K)), SinkKinds),
    list_to_assoc(SinkKinds, Sinks),
    findall(R, read_to_sink(Reads, Sinks, R), Found0),
    sort(Found0, Found),
    (   Found == []
    ->  Matches = []
    ;   findall(C, member(read(_, _, _, _, _, C), Found), Callables0),
        sort(Callables0, Callables),
        findall(H, distinct(H, endpoints_http(H, _, _, _)), Endpoints),
        findnsols(
            Limit,
            _{ endpoint: H, model: Model, column: Column, dbRead: Read, sink: Sink, sinkKind: Kind, endpointToDBRead: Chain },
            (   member(H, Endpoints),
                reached_callables(H, NumHops, Callables, Reached),
                member(Callable-Chain, Reached),
                member(read(Read, Model, Column, Sink, Kind, Callable), Found)
            ),
            Matches
        )
    ),
    !,
    json_write_dict(current_output, Matches, [width(0)]),
    nl.

% a read of one of the columns. Every read is enumerated once, then kept
% by its model : the reads of a given model are much slower to ask for
stored_read(Columns, Read, ModelName, ReadColumn) :-
    sinks_db_read_column(Read, ModelClass, ReadColumn),
    kb_class_def(ModelClass, ModelName, _),
    once(( member(ModelName-Column, Columns), column_matches(ReadColumn, Column) )).

column_matches(_, '*') :- !.
column_matches(ReadColumn, Column) :- memberchk(ReadColumn, [Column, '*']).

% a read whose value reaches a sink call, and the callable that holds both
read_to_sink(Reads, Sinks, read(Read, ModelName, Column, Sink, Kind, Callable)) :-
    member(stored(Read, ModelName, Column), Reads),
    max_read_to_sink_edges(MaxEdges),
    dataflow_reach(Read, MaxEdges, Reached),
    member(Sink-_, Reached),
    get_assoc(Sink, Sinks, Kind),
    through_dangerous_arg(Sink, Read, Reached),
    kb_called_from(Sink, Callable).

% a sink with a known dangerous arg ( a url, a query text ) counts only when the read reaches that
% arg ( see templateDataFlowPath.pl ) ; any other sink, through any arg
through_dangerous_arg(Sink, Read, Reached) :-
    findall(Arg, sinks_dangerous_arg(Sink, Arg), Args),
    (   Args == []
    ->  true
    ;   member(Arg, Args),
        ( Arg == Read ; memberchk(Arg-_, Reached) ),
        !
    ).

% the requested callables an endpoint reaches, each with the call sites
% from the endpoint down to it ( `[]` : the endpoint itself ). The call
% sites are walked only for an endpoint that reaches one at all
reached_callables(Endpoint, NumHops, Callables, Reached) :-
    callgraph_callables_within(Endpoint, NumHops, Within),
    once(( member(C0, [Endpoint|Within]), ord_memberchk(C0, Callables) )),
    callgraph_reach_bfs_parents([Endpoint], [Endpoint], NumHops, [], Parents),
    pairs_keys(Parents, Callees),
    findall(C-Chain, (
        member(C, [Endpoint|Callees]),
        ord_memberchk(C, Callables),
        callgraph_reach_chain_to(C, Endpoint, Parents, [], Chain)
    ), Reached).

% the sink kinds of templateControlFlowReachableSinks.pl a stored value
% makes dangerous ( a db read or write of it is not a finding by itself ),
% the first kind of a call wins ( `distinct/2` above )
sink_kind_(Call, 'FileOperationRead') :- sinks_arbitrary_file_read(Call).
sink_kind_(Call, 'FileOperationWrite') :- kb_arg_i_for_call(Arg, _, Call), sinks_arbitrary_file_write(Arg).
sink_kind_(Call, 'FileOperationDelete') :- sinks_arbitrary_file_deletion(Call).
sink_kind_(Call, 'OpenRedirect') :- sinks_open_redirect(Call).
sink_kind_(Call, 'SSRF') :- sinks_ssrf(Call).
sink_kind_(Call, 'SSRF') :- sinks_http_request(Call).
sink_kind_(Call, 'SQL') :- sinks_sqli(Call).
