%%--------------------------------------------------------------------
%% Copyright (c) 2026 EMQ Technologies Co., Ltd. All Rights Reserved.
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
%%--------------------------------------------------------------------

%% A client must tell the server why it closes the connection when the server
%% sends a malformed packet (MQTT 5.0 4.13). A fake server is used, so these
%% cases do not need a broker.
-module(emqtt_malformed_packet_SUITE).

-compile(nowarn_export_all).
-compile(export_all).

-include("emqtt.hrl").
-include_lib("eunit/include/eunit.hrl").
-include_lib("common_test/include/ct.hrl").

all() ->
    [t_v5_unknown_property_id_sends_disconnect,
     t_v5_unknown_property_id_exit_reason].

%% The CONNACK carries property identifier 16#04, which MQTT 5 does not define.
-define(CONNACK_UNKNOWN_PROPERTY, <<16#20, 5, 0, 0, 2, 16#04, 0>>).

t_v5_unknown_property_id_sends_disconnect(_Config) ->
    ct:timetrap({seconds, 10}),
    {Port, Server} = start_server(?CONNACK_UNKNOWN_PROPERTY),
    process_flag(trap_exit, true),
    {ok, C} = emqtt:start_link([{host, "127.0.0.1"}, {port, Port}, {proto_ver, v5}]),
    ?assertMatch({error, {frame_parse_error, {malformed_packet, {invalid_property, 16#04}}}},
                 emqtt:connect(C)),
    %% The server saw DISCONNECT with Reason Code 0x81 (Malformed Packet).
    Bytes = receive {Server, after_connack, B} -> B after 5000 -> error(no_disconnect) end,
    ParseState = emqtt_frame:initial_parse_state(#{version => ?MQTT_PROTO_V5}),
    ?assertMatch({ok, #mqtt_packet{header = #mqtt_packet_header{type = ?DISCONNECT},
                                   variable = #mqtt_packet_disconnect{
                                                 reason_code = ?RC_MALFORMED_PACKET}},
                  _, _},
                 emqtt_frame:parse(Bytes, ParseState)),
    stop_server(Server).

t_v5_unknown_property_id_exit_reason(_Config) ->
    ct:timetrap({seconds, 10}),
    {Port, Server} = start_server(?CONNACK_UNKNOWN_PROPERTY),
    process_flag(trap_exit, true),
    {ok, C} = emqtt:start_link([{host, "127.0.0.1"}, {port, Port}, {proto_ver, v5}]),
    {error, _} = emqtt:connect(C),
    receive
        {'EXIT', C, ExitReason} ->
            %% A typed reason, not a bare `function_clause'.
            ?assertMatch({shutdown,
                          {frame_parse_error, {malformed_packet, {invalid_property, 16#04}}}},
                         ExitReason)
    after 5000 ->
        error(client_still_running)
    end,
    stop_server(Server).

%% Accept one connection, wait for CONNECT, answer with `Reply', then forward
%% what the client sends next to the test process.
start_server(Reply) ->
    {ok, L} = gen_tcp:listen(0, [binary, {active, false}, {reuseaddr, true}]),
    {ok, Port} = inet:port(L),
    TestPid = self(),
    Server = spawn_link(fun() ->
        {ok, S} = gen_tcp:accept(L, 5000),
        {ok, _Connect} = gen_tcp:recv(S, 0, 5000),
        ok = gen_tcp:send(S, Reply),
        case gen_tcp:recv(S, 0, 5000) of
            {ok, Bytes} -> TestPid ! {self(), after_connack, Bytes};
            {error, _} -> ok
        end,
        %% Keep the socket open until the test is done.
        receive stop -> ok after 5000 -> ok end
    end),
    {Port, Server}.

stop_server(Server) ->
    unlink(Server),
    Server ! stop,
    ok.
