:- style_check(-singleton).

% ------------------------------------------------------------------
% Template for the `DataFlowPath` kbapi query.
%
% Shortest intra-procedural path first ( iterative deepening up to
% {LIMIT_LENGTH} edges ), then a single inter-procedural hop
% ( `dataflow_inter_path/3` ) as an optional fallback.
%
% Template slots :
%
%   {KNOWLEDGE_BASE}   - path of the kb_XX.pl file to consult
%   {FROM_ATOM}        - source location atom ( eg a user-input param )
%   {TO_ATOM}          - target location atom ( eg a sink call )
%   {LIMIT_LENGTH}     - max intra-procedural path length, in edges
%   {ALLOW_INTER_PROCEDURAL} - `true` to fall back to the inter-procedural hop, else `fail`
%
% Output : { path } with path the JSON list of location atoms ( From first,
% To last ), plus { columns } when To writes to a db and the path goes
% through the value it stores ( sinks_db_write_column/4 ) : every
% { model, column } it may store it in ( a write whose model is a value may
% store it in several models ), or `null` when there is no path.
% ------------------------------------------------------------------

:- dynamic kb_dataflow_edge/2.
:- dynamic kb_called_from/2.
:- dynamic kb_call_1st_party_func_defined_in_file/3.
:- dynamic kb_call_1st_party_func_defined_in_dir/3.
:- dynamic kb_call_resolved/2.
:- dynamic kb_func_def/4.
:- dynamic kb_arg_i_for_call/3.
:- dynamic kb_param_i_of_callable/3.
:- dynamic kb_const_string/2.
:- dynamic kb_class_def/3.

:- [ '{KNOWLEDGE_BASE}' ].
:- [ 'predicates/api' ].
:- use_module(library(http/json)).

main :-
    From = '{FROM_ATOM}',
    To = '{TO_ATOM}',
    MaxLength = {LIMIT_LENGTH},
    (   path_to_sink(From, To, MaxLength, Edges)
    ->  findall(Node, member((_, Node), Edges), Rest),
        Path = [From|Rest],
        findall(_{ model: Model, column: Column }, db_write_on_path(To, Path, Model, Column), Columns0),
        sort(Columns0, Columns),
        (   Columns \== []
        ->  json_write_dict(current_output, _{ path: Path, columns: Columns }, [width(0)])
        ;   json_write_dict(current_output, _{ path: Path }, [width(0)])
        )
    ;   json_write_dict(current_output, null, [width(0)])
    ),
    nl.

% `To` writes to a db and the path goes through the value it stores in
% `Column` of the 1st party model named `Model` ( every such pair )
db_write_on_path(To, Path, Model, Column) :-
    sinks_db_write_column(To, ModelClass, Column, Value),
    memberchk(Value, Path),
    kb_class_def(ModelClass, Model, _).

% a scalar user input ( an id, a number, a flag, a date, `dataflow_scalar_input/1` )
% cannot carry text : it chooses which record is read ( a DBRead sink ), and
% reaches no other sink
path_to_sink(From, To, _, _) :-
    dataflow_scalar_input(From),
    \+ sinks_db_read(To),
    !,
    fail.

% a sink with a known dangerous arg ( the url of an SSRF or open redirect sink, the
% query text of a SQL sink ) is reached through that arg only ( a
% value in its body or headers, or the request object passed beside it, does not
% choose where the request goes ) :
% the path ends at the arg, then the sink ; any other target, through any arg
path_to_sink(From, To, MaxLength, Edges) :-
    findall(Arg, sinks_dangerous_arg(To, Arg), Args),
    Args \== [],
    !,
    (   memberchk(From, Args)
    ->  Edges = [(From, To)]
    ;   member(Arg, Args),
        path(From, Arg, MaxLength, ArgEdges),
        !,
        append(ArgEdges, [(Arg, To)], Edges)
    ).
path_to_sink(From, To, MaxLength, Edges) :-
    path(From, To, MaxLength, Edges).

path(From, To, MaxLength, Edges) :-
    between(1, MaxLength, N),
    dataflow_bounded_intra_path(From, To, N, [From], Edges),
    !.
path(From, To, _, Edges) :-
    {ALLOW_INTER_PROCEDURAL},
    dataflow_inter_path(From, To, Edges),
    !.
