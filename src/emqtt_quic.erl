%%-------------------------------------------------------------------------
%% Copyright (c) 2021-2023 EMQ Technologies Co., Ltd. All Rights Reserved.
%%
%% Licensed under the Apache License, Version 2.0 (the "License");
%% you may not use this file except in compliance with the License.
%% You may obtain a copy of the License at
%%
%%     http://www.apache.org/licenses/LICENSE-2.0
%%
%% Unless required by applicable law or agreed to in writing, software
%% distributed under the License is distributed on an "AS IS" BASIS,
%% WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
%% See the License for the specific language governing permissions and
%% limitations under the License.
%%-------------------------------------------------------------------------

-module(emqtt_quic).
-ifndef(BUILD_WITHOUT_QUIC).
-include("logger.hrl").
-include("emqtt.hrl").
-include_lib("quicer/include/quicer.hrl").


-define(LOG(Level, Msg, Meta, State),
        ?SLOG(Level, Meta#{msg => Msg, clientid => maps:get(clientid, State)}, #{})).

-export([ connect/4
        , send/2
        , recv/2
        , close/1
        , open_connection/0
        , open_connection/1
        ]).

-export([ setopts/2
        , getstat/2
        , sockname/1
        ]).

-export([init_state/1]).

%% state machine callback1
-export([handle_info/3]).

-export_type([ mqtt_packets/0
             , quic_msg/0
             , quic_sock/0
             , cb_data/0
             ]).

-type cb_data() :: #{ clientid := binary()
                    , connection_parse_state := emqtt_frame:parse_state()
                    , stream_parse_state := #{ quic_sock() => emqtt_frame:parse_state() }
                    , data_stream_socks := [quic_sock()]
                    , control_stream_sock := undefined | quic_sock()
                    , stream_opts := map()
                    , state_name := atom()
                    , is_local => boolean()
                    , is_unidir => boolean()
                    , quic_conn_cb => module()
                    , quic_stream_cb => module()
                    , reconnect => boolean()
                    , peer_bidi_stream_count => non_neg_integer()
                    , peer_unidi_stream_count => non_neg_integer()
                    }.
-type mqtt_packets() :: [#mqtt_packet{}] | [].
-type quic_sock() :: {quic, quicer:connection_handle(), quicer:stream_handle()}.
-type quic_msg() :: {quic, atom() | binary(), Resource::any(), Props::any()}.


-spec init_state(map()) -> cb_data().
init_state(#{ state_name := _S} = OldData) ->
    OldData;
init_state(Data) when is_map(Data) ->
    Data#{ quic_conn_cb => emqtt_quic_connection
         , quic_stream_cb => emqtt_quic_stream
         , state_name => init
         , is_local => true %% @TODO per stream
         , is_unidir => false %% @TODO per stream
         }.

-spec handle_info(quic_msg(), atom(), cb_data()) -> gen_statem:handle_event_result().
%% Handle Quic Data
handle_info({quic, Data, Stream, Props}, StateName, #{quic_stream_cb := StreamCB} = CBState)
  when is_binary(Data) ->
    StreamCB:handle_stream_data(Stream, Data, Props, CBState#{state_name := StateName} );
handle_info({quic, Event, Connection, Props}, StateName, #{quic_conn_cb := ConnCB} = CBState)
  when connected =:= Event orelse
       transport_shutdown =:= Event orelse
       shutdown =:= Event orelse
       closed =:= Event orelse
       local_address_changed =:= Event orelse
       peer_address_changed =:= Event orelse
       streams_available =:= Event orelse
       peer_needs_streams =:= Event orelse
       dgram_state_changed =:= Event orelse
       nst_received =:= Event ->
    ConnCB:Event(Connection, Props, CBState#{state_name := StateName});
handle_info({quic, Event, Stream, Props}, StateName, #{quic_stream_cb := StreamCB} = CBState)
  when start_completed =:= Event orelse
       send_complete =:= Event orelse
       peer_send_shutdown =:= Event orelse
       peer_send_aborted =:= Event orelse
       peer_receive_aborted =:= Event orelse
       send_shutdown_complete =:= Event orelse
       stream_closed =:= Event orelse
       peer_accepted =:= Event orelse
       passive =:= Event ->
    StreamCB:Event(Stream, Props, CBState#{state_name := StateName}).

open_connection() ->
    quicer:open_connection().

%% The split API can queue CONNECT and PUBLISH before the handshake.
open_connection(Opts) ->
    case from_sockopts(Opts) of
        {ok, #{disable_1rtt_encryption := true}, _} ->
            {error, {unsupported, disable_1rtt_encryption_with_handle}};
        {ok, _, _} ->
            open_connection();
        {error, _} = Error ->
            Error
    end.

connect(Host, Port, Opts, Timeout) ->
    case from_sockopts(Opts) of
        {ok, #{disable_1rtt_encryption := true, handle := _}, _} ->
            {error, {unsupported, disable_1rtt_encryption_with_handle}};
        {ok, #{disable_1rtt_encryption := true} = ConnOpts, StreamOpts} ->
            %% Keep any resumption ticket, but wait for the negotiated mode.
            do_1rtt_connect(Host, Port, ConnOpts, StreamOpts, Timeout);
        {ok, #{nst := _} = ConnOpts, StreamOpts} ->
            do_0rtt_connect(Host, Port, ConnOpts, StreamOpts);
        {ok, ConnOpts, StreamOpts} ->
            do_1rtt_connect(Host, Port, ConnOpts, StreamOpts, Timeout);
        {error, _} = Error ->
            Error
    end.

do_0rtt_connect(Host, Port, ConnOpts, StreamOpts) ->
    case quicer:async_connect(Host, Port, ConnOpts) of
        {ok, Conn} when not is_map_key(handle, ConnOpts) ->
            start_stream(Conn, StreamOpts);
        {ok, _Conn} ->
            skip;
        {error, _} = Error ->
            Error
    end.

do_1rtt_connect(Host, Port, ConnOpts, StreamOpts, Timeout) ->
    case quicer:connect(Host, Port, ConnOpts, Timeout) of
        {ok, Conn} when not is_map_key(handle, ConnOpts) ->
            case check_encryption(Conn, ConnOpts) of
                ok -> start_stream(Conn, StreamOpts);
                {error, _} = Error ->
                    _ = quicer:close_connection(Conn),
                    Error
            end;
        {ok, _Conn} ->
            skip;
        {error, transport_down, Reason} ->
            {error, {transport_down, Reason}};
        {error, _} = Error ->
            Error
    end.

%% MsQuic continues with encryption if the listener declines the extension.
check_encryption(Conn, #{disable_1rtt_encryption := true}) ->
    case quicer:getopt(Conn, disable_1rtt_encryption) of
        {ok, true} -> ok;
        {ok, false} -> {error, {not_negotiated, disable_1rtt_encryption}};
        {error, Reason} -> {error, {disable_1rtt_encryption, Reason}}
    end;
check_encryption(_, _) ->
    ok.

start_stream(Conn, StreamOpts) ->
    case quicer:start_stream(Conn, StreamOpts) of
        {ok, Stream} -> {ok, {quic, Conn, Stream}};
        {error, Type, Info} -> {error, {Type, Info}};
        Error -> Error
    end.

send({quic, _Conn, Stream}, Bin) ->
    send(Stream, Bin);
send(Stream, Bin) ->
    %% Use async here because we could send before start the connection.
    case quicer:async_send(Stream, Bin) of
        {ok, _Len} ->
            ok;
        {error, ErrorType, Reason} ->
            {error, {ErrorType, Reason}};
        Other ->
            Other
    end.

recv({quic, _Conn, Stream}, Count) ->
    quicer:recv(Stream, Count).

getstat({quic, Conn, _Stream}, Options) ->
    quicer:getstat(Conn, Options).

setopts({quic, _Conn, Stream}, Opts) ->
    [ ok = quicer:setopt(Stream, Opt, OptV)
      || {Opt, OptV} <- Opts ],
    ok.

close({quic, Conn, Stream}) ->
    %% gracefully shutdown the stream to flush all the msg in sndbuf.
    _ = quicer:shutdown_stream(Stream, 500),
    quicer:close_connection(Conn, ?QUIC_CONNECTION_SHUTDOWN_FLAG_NONE, 0, 500).

sockname({quic, Conn, _Stream}) ->
    quicer:sockname(Conn).

local_addr(SOpts) ->
    case { proplists:get_value(port, SOpts, 0),
           proplists:get_value(ip, SOpts, undefined)} of
        {0, undefined} ->
            [];
        {Port, undefined} ->
            [{param_conn_local_address, ":" ++ integer_to_list(Port)}];
        {Port, IpAddr} when is_tuple(IpAddr) ->
            [{param_conn_local_address, inet:ntoa(IpAddr) ++ ":" ++integer_to_list(Port)}]
    end.

option_list(Opts) when is_map(Opts) -> maps:to_list(Opts);
option_list(Opts) when is_list(Opts) -> Opts.

%% OTP accepts these socket options as atoms. Quicer takes a map.
ssl_option(Mode) when Mode =:= binary; Mode =:= list -> {mode, Mode};
ssl_option(Family) when Family =:= inet; Family =:= inet6 -> {Family, true};
ssl_option(Opt) -> Opt.

-spec from_sockopts(proplists:proplist()) -> {ok, map(), map()} | {error, term()}.
from_sockopts(SockOpts) ->
    case proplists:lookup(ssl, SockOpts) of
        none -> from_sockopts(SockOpts, undefined);
        {ssl, Ssl} when is_boolean(Ssl) -> from_sockopts(SockOpts, Ssl);
        Invalid -> {error, {invalid_option, Invalid}}
    end.

from_sockopts(SockOpts, Ssl) ->
    {UserConnOpts, UserStreamOpts} = proplists:get_value(quic_opts, SockOpts, {[], []}),
    SslOpts = [ssl_option(Opt) || Opt <- option_list(proplists:get_value(ssl_opts, SockOpts, []))],
    %% Mandatory defaults
    KeepAlive = proplists:get_value(keepalive, SockOpts, 60),
    DefConnOpts = [ {alpn, ["mqtt"]}
                  , {idle_timeout_ms, timer:seconds(KeepAlive * 3)}
                  , {peer_unidi_stream_count, 1}
                  , {peer_bidi_stream_count, 3}
                  , {verify, proplists:get_value(verify, SockOpts, verify_peer)}
                  , {quic_event_mask, ?QUICER_CONNECTION_EVENT_MASK_NST}],
    %% Deprecated but for backward compatibility
    OptionalOpts = lists:filter(fun({handle, _}) -> true;
                                   ({nst, _}) -> true;
                                   (_) -> false
                                end, SockOpts),
    ConnOpts = DefConnOpts ++ SslOpts ++ local_addr(SockOpts)
               ++ OptionalOpts ++ option_list(UserConnOpts),
    case validate_options(ConnOpts, Ssl) of
        ok ->
            ConnMap = maps:from_list(ConnOpts),
            StreamMap = maps:from_list([{active, 1} | option_list(UserStreamOpts)]),
            case Ssl of
                false -> {ok, ConnMap#{disable_1rtt_encryption => true}, StreamMap};
                _ -> {ok, ConnMap, StreamMap}
            end;
        {error, _} = Error ->
            Error
    end.

%% Validate before merging. Quicer treats unknown verify values as verify_none.
validate_options([{verify, V} | _], _)
  when V =/= verify_peer, V =/= peer, V =/= verify_none, V =/= none ->
    {error, {invalid_option, {verify, V}}};
validate_options([{disable_1rtt_encryption, V} | _], _) when not is_boolean(V) ->
    {error, {invalid_option, {disable_1rtt_encryption, V}}};
validate_options([{disable_1rtt_encryption, Ssl} | _], Ssl) ->
    {error, {conflicting_options, ssl, disable_1rtt_encryption}};
validate_options([{_, _} | Rest], Ssl) ->
    validate_options(Rest, Ssl);
validate_options([Invalid | _], _) ->
    {error, {invalid_option, Invalid}};
validate_options([], _) ->
    ok.

-else.
%% BUILD_WITHOUT_QUIC
-endif.
