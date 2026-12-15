%%--------------------------------------------------------------------
%% Copyright (c) 2020-2023 EMQ Technologies Co., Ltd. All Rights Reserved.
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

-module(emqtt_connect_SUITE).

-compile(nowarn_export_all).
-compile(export_all).

-include_lib("eunit/include/eunit.hrl").
-include_lib("common_test/include/ct.hrl").

-define(HOSTS,
        [{ip4, [<<"127.0.0.1">>, "127.0.0.1", {127, 0, 0, 1}]},
         {ip6, ["localhost"]}
        ]).

-define(PORTS, #{
                {ip4, connect} =>      {1883,  []},
                {ip4, ws_connect} =>   {8083,  []},
                {ip4, quic_connect} => {14567, []},
                {ip6, connect} =>      {21883, [{tcp_opts, [{tcp_module, inet6_tcp}]}]},
                {ip6, ws_connect} =>   {28083,
                                        [{ws_transport_options, [{protocols, [http]}, {tcp_opts, [inet6]}]},
                                         {ws_headers, [{<<"host">>, <<"[::1]:28083">>}]}
                                        ]},
                {ip6, quic_connect} => {34567, []}
               }).


all() ->
    [{group, ip4}] ++
    [{group, ip6} || is_ip6_available()].

connect_groups() ->
    [{group, tcp},
     {group, ws}
    ] ++
    [{group, quic} || emqtt_test_lib:has_quic()].

groups() ->
    [{ip4, [], connect_groups()}] ++
    [{ip6, [], connect_groups()} || is_ip6_available()] ++
    [{tcp, [], [t_connect, t_reconnect]},
     {ws, [], [t_connect, t_reconnect]},
     {quic, [], [t_connect, t_reconnect]}
    ].

suite() ->
    [{timetrap, {seconds, 15}}].

init_per_suite(Config) ->
    ok = emqtt_test_lib:ensure_broker(),
    Config.

end_per_suite(_Config) ->
    ok.

init_per_group(ip4, Config) ->
    [{ip_type, ip4}, {listener, default} | Config];
%% The broker has the `mqtt_ip6' listeners at the IPv6 ports of ?PORTS,
%% see `scripts/ct-broker.sh'.
init_per_group(ip6, Config) ->
    [{ip_type, ip6}, {listener, mqtt_ip6} | Config];
init_per_group(tcp, Config) ->
    init_transport(tcp, connect, Config);
init_per_group(ws, Config) ->
    init_transport(ws, ws_connect, Config);
init_per_group(quic, Config) ->
    init_transport(quic, quic_connect, Config).

init_transport(Transport, ConnFun, Config) ->
    ListenerId = atom_to_list(Transport) ++ ":" ++ atom_to_list(?config(listener, Config)),
    {Port, Opts} = maps:get({?config(ip_type, Config), ConnFun}, ?PORTS),
    ClientOpts = case Transport of
                     quic ->
                         SslOpts = emqtt_test_lib:setup_quic_listener(ListenerId, ?config(priv_dir, Config)),
                         [{ssl_opts, SslOpts} | Opts];
                     _ ->
                         Opts
                 end,
    [{conn_fun, ConnFun}, {listener_id, ListenerId}, {port, Port}, {client_opts, ClientOpts} | Config].

end_per_group(quic, Config) ->
    emqtt_test_lib:set_ssl_options(?config(listener_id, Config), #{});
end_per_group(_, Config) ->
    Config.

t_connect(Config) ->
    %% GIVEN the host formats supported by this listener
    ConnFun = ?config(conn_fun, Config),
    Hosts = ?config(?config(ip_type, Config), ?HOSTS),
    Port = ?config(port, Config),
    Opts = ?config(client_opts, Config),
    lists:foreach(
      fun(Host) ->
        %% WHEN a client connects using this host format
        ct:pal("Connecting to ~p at port ~p via ~p", [Host, Port, ConnFun]),
        {ok, C} = emqtt:start_link([{host, Host}, {port, Port}] ++ Opts),
        {ok, _} = emqtt:ConnFun(C),
        ct:pal("Connected to ~p at port ~p via ~p", [Host, Port, ConnFun]),
        %% THEN it can ping the broker and stays connected.
        pong = emqtt:ping(C),
        connected = emqtt:status(C),
        ok = emqtt:disconnect(C)
      end,
      Hosts).

t_reconnect(Config) ->
    %% GIVEN a client connected to this group's listener with retries enabled
    ListenerId = ?config(listener_id, Config),
    ConnFun = ?config(conn_fun, Config),
    [Host | _] = ?config(?config(ip_type, Config), ?HOSTS),
    Port = ?config(port, Config),
    Opts = ?config(client_opts, Config),
    ct:pal("Connecting to ~p at port ~p via ~p", [Host, Port, ConnFun]),
    {ok, C} = emqtt:start_link([{host, Host},
                                {port, Port},
                                {reconnect, 3},
                                {reconnect_timeout, 1}] ++ Opts),
    {ok, _} = emqtt:ConnFun(C),
    ct:pal("Connected to ~p at port ~p via ~p", [Host, Port, ConnFun]),
    %% WHEN that listener restarts
    ok = emqtt_test_lib:restart_listener(ListenerId),
    %% THEN the client can ping the broker again.
    pong = emqtt:ping(C),
    connected = emqtt:status(C),
    ct:pal("Reconnected to ~p at port ~p via ~p", [Host, Port, ConnFun]),
    ok = emqtt:disconnect(C).

is_ip6_available() ->
    is_ip6_available(30000).

is_ip6_available(Port) ->
    Opts = [inet6, {ip, {0,0,0,0,0,0,0,0}}],
    case gen_tcp:listen(Port, Opts) of
        {ok, Sock} ->
            gen_tcp:close(Sock),
            true;
        {error, eaddrinuse} ->
            is_ip6_available(Port + 1);
        {error, Reason} ->
            ct:pal("Cannot listen on IPv6: ~p", [Reason]),
            false
    end.
