%%--------------------------------------------------------------------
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
%%--------------------------------------------------------------------
-module(emqtt_quic_SUITE).


-compile(nowarn_export_all).
-compile(export_all).

-include_lib("eunit/include/eunit.hrl").
-include_lib("common_test/include/ct.hrl").
-include_lib("kernel/include/file.hrl").

suite() ->
    [{timetrap, {seconds, 30}}].

-ifndef(BUILD_WITHOUT_QUIC).
-include_lib("quicer/include/quicer.hrl").
all() ->
    [
     {group, mstream},
     {group, shutdown},
     t_quic_sock,
     t_quic_sock_fail,
     t_quic_security,
     t_quic_security_errors,
     t_quic_ssl_options,
     t_quic_unencrypted_refused,
     t_quic_unencrypted_resume,
     t_quic_unencrypted_reconnect,
     t_0_rtt,
     t_0_rtt_fail,
     t_ssl_keylogfile_dump
    ].

groups() ->
    [ {mstream, [], [{group, profiles}]},

      {profiles, [], [{group, profile_low_latency},
                      {group, profile_max_throughput}
                     ]},
      {profile_low_latency, [], [{group, pub_qos0},
                                 {group, pub_qos1},
                                 {group, pub_qos2}
                                ]},
      {profile_max_throughput, [], [{group, pub_qos0},
                                    {group, pub_qos1},
                                    {group, pub_qos2}]},
      {pub_qos0, [], [{group, sub_qos0},
                      {group, sub_qos1},
                      {group, sub_qos2}
                     ]},
      {pub_qos1, [], [{group, sub_qos0},
                      {group, sub_qos1},
                      {group, sub_qos2}
                     ]},
      {pub_qos2, [], [{group, sub_qos0},
                      {group, sub_qos1},
                      {group, sub_qos2}
                     ]},
      {sub_qos0, [{group, qos}]},
      {sub_qos1, [{group, qos}]},
      {sub_qos2, [{group, qos}]},
      {qos, [ t_multi_streams_sub,
              t_multi_streams_pub_parallel,
              t_multi_streams_sub_pub_async,
              t_multi_streams_sub_pub_sync,
              t_multi_streams_unsub,
              t_multi_streams_corr_topic,
              t_multi_streams_unsub_via_other,
              t_multi_streams_shutdown_data_stream_abortive,
              t_multi_streams_dup_sub,
              t_multi_streams_packet_boundary,
              t_multi_streams_packet_malform,
              t_multi_streams_sub_0_rtt
             ]},

      {shutdown, [{group, graceful_shutdown},
                  {group, abort_recv_shutdown},
                  {group, abort_send_shutdown},
                  {group, abort_send_recv_shutdown}
                 ]},

      {graceful_shutdown, [{group, ctrl_stream_shutdown}]},
      {abort_recv_shutdown, [{group, ctrl_stream_shutdown}]},
      {abort_send_shutdown, [{group, ctrl_stream_shutdown}]},
      {abort_send_recv_shutdown, [{group, ctrl_stream_shutdown}]},

      {ctrl_stream_shutdown, [t_multi_streams_shutdown_ctrl_stream,
                              t_multi_streams_shutdown_ctrl_stream_then_reconnect,
                              t_multi_streams_remote_shutdown,
                              t_multi_streams_remote_shutdown_with_reconnect
                             ]
      }
    ].

init_per_suite(Config) ->
    DataDir = ?config(priv_dir, Config),
    UdpPort = 14567,
    ok = emqtt_test_lib:ensure_broker(),
    {ok, _} = application:ensure_all_started(quicer),
    SslOpts = emqtt_test_lib:setup_quic_listener("quic:default", DataDir),
    [{host, "localhost"}, {port, UdpPort}, {ssl_opts, SslOpts},
     {quic_cert_dir, DataDir}, {pub_qos, 0}, {sub_qos, 0} | Config].

end_per_suite(_) ->
    emqtt_test_lib:set_ssl_options("quic:default", #{}).

init_per_group(pub_qos0, Config) ->
    [{pub_qos, 0} | Config];
init_per_group(sub_qos0, Config) ->
    [{sub_qos, 0} | Config];
init_per_group(pub_qos1, Config) ->
    [{pub_qos, 1} | Config];
init_per_group(sub_qos1, Config) ->
    [{sub_qos, 1} | Config];
init_per_group(pub_qos2, Config) ->
    [{pub_qos, 2} | Config];
init_per_group(sub_qos2, Config) ->
    [{sub_qos, 2} | Config];
init_per_group(abort_send_shutdown, Config) ->
    [{stream_shutdown_flag, ?QUIC_STREAM_SHUTDOWN_FLAG_ABORT_SEND} | Config];
init_per_group(abort_recv_shutdown, Config) ->
    [{stream_shutdown_flag, ?QUIC_STREAM_SHUTDOWN_FLAG_ABORT_RECEIVE} | Config];
init_per_group(abort_send_recv_shutdown, Config) ->
    [{stream_shutdown_flag, ?QUIC_STREAM_SHUTDOWN_FLAG_ABORT} | Config];
init_per_group(graceful_shutdown, Config) ->
    [{stream_shutdown_flag, ?QUIC_STREAM_SHUTDOWN_FLAG_GRACEFUL} | Config];
init_per_group(profile_max_throughput, Config) ->
    quicer:reg_open(quic_execution_profile_type_max_throughput),
    Config;
init_per_group(profile_low_latency, Config) ->
    quicer:reg_open(quic_execution_profile_low_latency),
    Config;
init_per_group(_, Config) ->
    Config.

end_per_group(_, Config) ->
    Config.

t_quic_sock(Config) ->
    %% GIVEN a QUIC echo server with a certificate issued by the test CA
    Port = 4567,
    Server = start_listener(Port, Config, [{server_resumption_level, 2}]),

    %% WHEN the client connects with that CA and the default verification policy
    {ok, Sock} = emqtt_quic:connect("localhost",
                                    Port,
                                    [trust_ca(Config), {alpn, ["mqtt"]}, {active, false}],
                                    3000),
    %% THEN the client can exchange data and close the connection.
    send_and_recv_with(Sock),
    ok = emqtt_quic:close(Sock),
    quic_server:stop(Server).

t_quic_sock_fail(_Config) ->
    Port = 3567,
    Error1 = {error, {transport_down, #{ error => 2,
                                         status => connection_refused}}
             },
    Error2 = {error, {transport_down, #{error => 1, status => unreachable}}},
    case emqtt_quic:connect("localhost",
                               Port,
                               [{alpn, ["mqtt"]}, {active, false}],
                               3000) of
        Error1 ->
            ok;
        Error2 ->
            ok;
        Other ->
            ct:fail("unexpected return ~p", [Other])
    end.

t_quic_security(Config) ->
    %% GIVEN a listener that allows both encrypted and unencrypted 1-RTT traffic
    Port = 4570,
    Server = start_listener(Port, Config, [{allow_insecure, true}]),
    try
        Base = [{host, "localhost"}, {port, Port}],
        lists:foreach(
          fun({Opts, Disabled}) ->
              %% WHEN the client connects without trusting the issuing CA
              {ok, Untrusted} = emqtt:start_link(Opts ++ Base),
              %% THEN verify_peer rejects the certificate in every encryption mode.
              {error, {transport_down, #{status := Status}}} = emqtt:quic_connect(Untrusted),
              ?assert(lists:member(Status, [bad_certificate, cert_untrusted_root])),

              %% WHEN the same options are used with the issuing CA
              {ok, Client} = emqtt:start_link(Opts ++ [trust_ca(Config) | Base]),
              {ok, _} = emqtt:quic_connect(Client),
              %% THEN the negotiated 1-RTT mode matches the client's request.
              {quic, Conn, _} = proplists:get_value(socket, emqtt:info(Client)),
              ?assertEqual({ok, Disabled}, quicer:getopt(Conn, disable_1rtt_encryption)),
              ok = emqtt:disconnect(Client)
          end,
          [{[], false},
           {[{ssl, true}], false},
           {[{ssl, false}], true},
           {[{ssl, false}, {ssl, true}], true},
           {[{quic_opts, {[{disable_1rtt_encryption, true}], []}}], true}])
    after
        quic_server:stop(Server)
    end.

t_quic_security_errors(_Config) ->
    process_flag(trap_exit, true),

    %% GIVEN a non-boolean ssl option
    BadSsl = {ssl, "false"},
    %% WHEN the caller uses the QUIC transport directly
    Open = emqtt_quic:open_connection([BadSsl]),
    Connect = emqtt_quic:connect("localhost", 4570, [BadSsl], 3000),
    %% THEN both entry points reject it before opening a connection.
    ?assertEqual({error, {invalid_option, BadSsl}}, Open),
    ?assertEqual({error, {invalid_option, BadSsl}}, Connect),

    %% WHEN a security option is supplied as a bare atom in ssl_opts
    Bare = emqtt_quic:open_connection([{ssl_opts, [disable_1rtt_encryption]}]),
    %% THEN it cannot accidentally enable unencrypted traffic.
    ?assertEqual({error, {invalid_option, disable_1rtt_encryption}}, Bare),

    %% GIVEN a misspelled verification mode in ssl_opts
    BadVerify = {verify, verify_peeer},
    %% WHEN quic_opts supplies a valid override
    {ok, Bad} = emqtt:start_link(#{ssl_opts => [BadVerify],
                                   quic_opts => {[{verify, peer}], []}}),
    %% THEN validation catches the typo before merging the options.
    ?assertEqual({error, {invalid_option, BadVerify}}, emqtt:quic_connect(Bad)),

    %% WHEN a map supplies a boolean verification mode
    {ok, BadMap} = emqtt:start_link(#{quic_opts => {#{verify => false}, #{}}}),
    %% THEN the client rejects the invalid mode before connecting.
    ?assertEqual({error, {invalid_option, {verify, false}}}, emqtt:quic_connect(BadMap)),

    lists:foreach(
      fun(Ssl) ->
          %% WHEN ssl and disable_1rtt_encryption request opposite modes
          {ok, C} = emqtt:start_link([{ssl, Ssl},
                                      {quic_opts, {[{disable_1rtt_encryption, Ssl}], []}}]),
          %% THEN the error identifies both conflicting options.
          ?assertEqual({error, {conflicting_options, ssl, disable_1rtt_encryption}},
                       emqtt:quic_connect(C))
      end, [true, false]),

    %% GIVEN a client that must confirm unencrypted 1-RTT before sending MQTT data
    {ok, Split} = emqtt:start_link(#{ssl => false}),
    %% WHEN the caller preopens a connection or supplies an existing handle
    %% THEN both paths reject the combination.
    Unsupported = {error, {unsupported, disable_1rtt_encryption_with_handle}},
    ?assertEqual(Unsupported, emqtt:open_quic_connection(Split)),
    ?assertEqual(Unsupported, emqtt_quic:connect("localhost", 4570,
                                                [{ssl, false}, {handle, make_ref()}], 3000)).

t_quic_ssl_options(Config) ->
    %% GIVEN a trusted QUIC broker and OTP socket options in atom form
    Broker = [{host, ?config(host, Config)}, {port, ?config(port, Config)}],
    SslOpts = ?config(ssl_opts, Config),
    lists:foreach(
      fun(Atoms) ->
          %% WHEN the client connects with these options and the test CA
          {ok, C} = emqtt:start_link([{ssl_opts, Atoms ++ SslOpts} | Broker]),
          %% THEN the TLS handshake succeeds and the broker responds.
          {ok, _} = emqtt:quic_connect(C),
          pong = emqtt:ping(C),
          ok = emqtt:disconnect(C)
      end,
      [[binary, inet], [list, inet6]]),

    %% WHEN defaults are appended after the caller's explicit TLS settings
    Defaults = [{ssl, false}, {ssl_opts, []}],
    {ok, Client} = emqtt:start_link([{ssl, true}, trust_ca(Config)] ++ Broker ++ Defaults),
    %% THEN the first settings retain encryption and the trusted CA.
    {ok, _} = emqtt:quic_connect(Client),
    {quic, Conn, _} = proplists:get_value(socket, emqtt:info(Client)),
    ?assertEqual({ok, false}, quicer:getopt(Conn, disable_1rtt_encryption)),
    ok = emqtt:disconnect(Client).

t_quic_unencrypted_refused(Config) ->
    %% GIVEN a trusted listener that requires 1-RTT encryption
    Port = 4571,
    Server = start_listener(Port, Config, []),
    try
        %% WHEN the client explicitly requests unencrypted traffic
        {ok, Client} = emqtt:start_link([{host, "localhost"}, {port, Port},
                                         {ssl, false}, trust_ca(Config)]),
        %% THEN the client reports that the listener declined the request.
        ?assertEqual({error, {not_negotiated, disable_1rtt_encryption}},
                     emqtt:quic_connect(Client))
    after
        quic_server:stop(Server)
    end.

t_quic_unencrypted_resume(Config) ->
    %% GIVEN a session ticket from a connection with 1-RTT encryption disabled
    Port = 4572,
    Server = start_listener(Port, Config, [{allow_insecure, true}, {server_resumption_level, 2}]),
    Opts = [{ssl, false}, trust_ca(Config)],
    try
        {ok, {quic, Conn, _} = Sock} = emqtt_quic:connect("localhost", Port, Opts, 3000),
        send_and_recv_with(Sock),
        Ticket = receive {quic, nst_received, Conn, T} -> T end,
        ok = emqtt_quic:close(Sock),

        %% WHEN the client presents the ticket and requests the same mode
        {ok, {quic, Conn2, _} = Sock2} =
            emqtt_quic:connect("localhost", Port, [{nst, Ticket} | Opts], 3000),
        %% THEN the session was resumed and the new connection uses unencrypted 1-RTT.
        {ok, Stats} = quicer:getopt(Conn2, statistics_v2),
        ?assertEqual(1, proplists:get_value(resumption_succeeded, Stats)),
        send_and_recv_with(Sock2),
        ?assertEqual({ok, true}, quicer:getopt(Conn2, disable_1rtt_encryption)),
        %% The synchronous connect must have consumed the handshake event.
        receive
            {quic, connected, Conn2, _} -> ct:fail(unchecked_async_handshake)
        after 0 ->
            ok
        end,
        ok = emqtt_quic:close(Sock2)
    after
        quic_server:stop(Server)
    end.

t_quic_unencrypted_reconnect(Config) ->
    %% GIVEN an unencrypted connection with one automatic reconnect attempt
    Port = 4573,
    Server = start_listener(Port, Config, [{allow_insecure, true}]),
    try
        {ok, Client} = emqtt:start_link([{host, "localhost"}, {port, Port},
                                         {ssl, false}, trust_ca(Config),
                                         {reconnect, 1}, {reconnect_timeout, 1}]),
        {ok, _} = emqtt:quic_connect(Client),
        {quic, Conn, _} = proplists:get_value(socket, emqtt:info(Client)),

        %% WHEN the client receives a connection closure notification
        Client ! {quic_closed, Conn},
        %% THEN it reconnects on a new handle with 1-RTT encryption still disabled.
        receive
            {connected, _} -> ok;
            {'EXIT', Client, Reason} -> ct:fail({reconnect_failed, Reason})
        after 5000 ->
            ct:fail(reconnect_timeout)
        end,
        {quic, NewConn, _} = proplists:get_value(socket, emqtt:info(Client)),
        ?assertNotEqual(Conn, NewConn),
        ?assertEqual({ok, true}, quicer:getopt(NewConn, disable_1rtt_encryption)),
        ok = emqtt:disconnect(Client)
    after
        quic_server:stop(Server)
    end.

start_listener(Port, Config, Opts) ->
    process_flag(trap_exit, true),
    Server = quic_server:start_link(Port, [{certfile, certfile(Config)}, {keyfile, keyfile(Config)},
                                          {idle_timeout_ms, 10000}, {peer_bidi_stream_count, 10},
                                          {alpn, ["mqtt"]} | Opts]),
    timer:sleep(500),
    Server.

trust_ca(Config) ->
    {ssl_opts, ?config(ssl_opts, Config)}.

t_0_rtt(Config) ->
    %% GIVEN a trusted listener that issues session tickets
    Port = 4568,
    Server = start_listener(Port, Config, [{server_resumption_level, 2}]),
    {ok, {quic, Conn, _Stream} = Sock} = emqtt_quic:connect("localhost",
                                                          Port,
                                                          [ trust_ca(Config), {alpn, ["mqtt"]}, {active, false}
                                                          , {quic_event_mask, 1}
                                                          ],
                                                          3000),
    send_and_recv_with(Sock),
    ok = emqtt_quic:close(Sock),
    NST = receive
              {quic, nst_received, Conn, Ticket} ->
                  Ticket
          end,
    %% WHEN the client reconnects with the ticket from the first connection
    {ok, Sock2} = emqtt_quic:connect("localhost",
                                     Port,
                                     [trust_ca(Config), {alpn, ["mqtt"]}, {active, false},
                                      {nst, NST}
                                     ],
                                     3000),
    %% THEN the client can exchange data on the new connection.
    send_and_recv_with(Sock2),
    ok = emqtt_quic:close(Sock2),
    quic_server:stop(Server).

t_0_rtt_fail(Config) ->
    %% GIVEN a session ticket issued by a trusted listener
    Port = 4569,
    Server = start_listener(Port, Config, [{server_resumption_level, 2}]),
    {ok, {quic, Conn, _Stream} = Sock} = emqtt_quic:connect("localhost",
                                                          Port,
                                                          [ trust_ca(Config), {alpn, ["mqtt"]}, {active, false}
                                                          , {quic_event_mask, 1}
                                                          ],
                                                          3000),
    send_and_recv_with(Sock),
    ok = emqtt_quic:close(Sock),
    %% WHEN the client removes the first two bytes and tries to reuse the ticket
    << _Head:16, Left/binary>> = receive
                                    {quic, nst_received, Conn, Ticket} when is_binary(Ticket) ->
                                        Ticket
                                end,

    %% THEN the QUIC transport rejects the truncated ticket.
    Error = {error, invalid_parameter},
    Error = emqtt_quic:connect("localhost",
                               Port,
                               [trust_ca(Config), {alpn, ["mqtt"]}, {active, false},
                                {nst, Left}
                               ],
                               3000),
    quic_server:stop(Server).

t_multi_streams_sub(Config) ->
    PubQos = ?config(pub_qos, Config),
    SubQos = ?config(sub_qos, Config),
    RecQos = calc_qos(PubQos, SubQos),
    Topic = atom_to_binary(?FUNCTION_NAME),
    {ok, C} = emqtt:start_link([{proto_ver, v5} | Config]),
    {ok, _} = emqtt:quic_connect(C),
    {ok, _, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic, [{qos, SubQos}]}]),
    case emqtt:publish(C, Topic, <<"qos 2 1">>, PubQos) of
        ok when PubQos == 0 -> ok;
        {ok, _} ->
            ok
    end,
    receive
        {publish,#{ client_pid := C
                  , payload := <<"qos 2 1">>
                  , qos := RecQos
                  , topic := Topic
                  }
        } ->
            ok
    after 100 ->
            ct:fail("not received")
    end,
    ok = emqtt:disconnect(C).

t_multi_streams_sub_0_rtt(Config) ->
    PubQos = ?config(pub_qos, Config),
    SubQos = ?config(sub_qos, Config),
    RecQos = calc_qos(PubQos, SubQos),
    Topic = atom_to_binary(?FUNCTION_NAME),
    {ok, C0} = emqtt:start_link([{proto_ver, v5} | Config]),
    {ok, _} = emqtt:quic_connect(C0),
    {ok, _, [SubQos]} = emqtt:subscribe_via(C0, {new_data_stream, []}, #{}, [{Topic, [{qos, SubQos}]}]),
    {ok, C} = emqtt:start_link([{proto_ver, v5} | Config]),
    ok = emqtt:open_quic_connection(C),
    ok = emqtt:quic_mqtt_connect(C),
    ok = emqtt:publish_async(C, {new_data_stream, []}, Topic, #{}, <<"qos 2 1">>, [{qos, PubQos}], infinity,
                             fun(_)-> ok end),
    {ok, _} = emqtt:quic_connect(C),
    receive
        {publish,#{ client_pid := C0
                  , payload := <<"qos 2 1">>
                  , qos := RecQos
                  , topic := Topic
                  }
        } ->
            ok
    after 100 ->
            ct:fail("not received")
    end,
    ok = emqtt:disconnect(C),
    ok = emqtt:disconnect(C0).

t_multi_streams_pub_parallel(Config) ->
    PubQos = ?config(pub_qos, Config),
    SubQos = ?config(sub_qos, Config),
    RecQos = calc_qos(PubQos, SubQos),
    PktId1 = calc_pkt_id(RecQos, 1),
    PktId2 = calc_pkt_id(RecQos, 2),
    Topic = atom_to_binary(?FUNCTION_NAME),
    {ok, C} = emqtt:start_link([{proto_ver, v5} | Config]),
    {ok, _} = emqtt:quic_connect(C),
    {ok, _, [SubQos]} = emqtt:subscribe(C, #{}, [{Topic, [{qos, SubQos}]}]),
    ok = emqtt:publish_async(C, {new_data_stream, []}, Topic,  <<"stream data 1">>, [{qos, PubQos}],
                             undefined),
    ok = emqtt:publish_async(C, {new_data_stream, []}, Topic,  <<"stream data 2">>, [{qos, PubQos}],
                             undefined),
    PubRecvs = recv_pub(2),
    ?assertMatch(
       [ {publish,#{ client_pid := C
                   , packet_id := PktId1
                   , payload := <<"stream data", _/binary>>
                   , qos := RecQos
                   , topic := Topic
                   }
         }
       , {publish,#{ client_pid := C
                   , packet_id := PktId2
                   , payload := <<"stream data", _/binary>>
                   , qos := RecQos
                   , topic := Topic
                   }
         }
       ], PubRecvs),
    Payloads = [ P || {publish, #{payload := P}} <- PubRecvs ],
    ?assert([<<"stream data 1">>, <<"stream data 2">>] == Payloads orelse
            [<<"stream data 2">>, <<"stream data 1">>] == Payloads),
    ok = emqtt:disconnect(C).

t_multi_streams_packet_boundary(Config) ->
    PubQos = ?config(pub_qos, Config),
    SubQos = ?config(sub_qos, Config),
    RecQos = calc_qos(PubQos, SubQos),
    PktId1 = calc_pkt_id(RecQos, 1),
    PktId2 = calc_pkt_id(RecQos, 2),
    PktId3 = calc_pkt_id(RecQos, 3),
    Topic = atom_to_binary(?FUNCTION_NAME),

    %% make quicer to batch job
    quicer:reg_open(quic_execution_profile_type_max_throughput),

    {ok, C} = emqtt:start_link([{proto_ver, v5} | Config]),
    {ok, _} = emqtt:quic_connect(C),
    {ok, _, [SubQos]} = emqtt:subscribe(C, #{}, [{Topic, [{qos, SubQos}]}]),

    {ok, PubVia} =emqtt:start_data_stream(C, []),
    ok = emqtt:publish_async(C, PubVia, Topic,  <<"stream data 1">>, [{qos, PubQos}],
                             undefined),
    ok = emqtt:publish_async(C, PubVia, Topic,  <<"stream data 2">>, [{qos, PubQos}],
                             undefined),
    LargePart3 = binary:copy(<<"stream data3">>, 2000),
    ok = emqtt:publish_async(C, PubVia, Topic,  LargePart3, [{qos, PubQos}],
                             undefined),
    PubRecvs = recv_pub(3),
    ?assertMatch(
       [ {publish, #{ client_pid := C
                    , packet_id := PktId1
                    , payload := <<"stream data 1">>
                    , qos := RecQos
                    , topic := Topic
                    }
         }
       , {publish, #{ client_pid := C
                    , packet_id := PktId2
                    , payload := <<"stream data 2">>
                    , qos := RecQos
                    , topic := Topic
                    }
         }
       , {publish, #{ client_pid := C
                    , packet_id := PktId3
                    , payload := LargePart3
                    , qos := RecQos
                    , topic := Topic
                    }
         }
       ], PubRecvs),
    ok = emqtt:disconnect(C).

%% @doc test that one malformed stream will not close the entire connection
t_multi_streams_packet_malform(Config) ->
    PubQos = ?config(pub_qos, Config),
    SubQos = ?config(sub_qos, Config),
    RecQos = calc_qos(PubQos, SubQos),
    PktId1 = calc_pkt_id(RecQos, 1),
    PktId2 = calc_pkt_id(RecQos, 2),
    PktId3 = calc_pkt_id(RecQos, 3),
    Topic = atom_to_binary(?FUNCTION_NAME),

    %% make quicer to batch job
    quicer:reg_open(quic_execution_profile_type_max_throughput),

    {ok, C} = emqtt:start_link([{proto_ver, v5} | Config]),
    {ok, _} = emqtt:quic_connect(C),
    {ok, _, [SubQos]} = emqtt:subscribe(C, #{}, [{Topic, [{qos, SubQos}]}]),

    {ok, PubVia} = emqtt:start_data_stream(C, []),
    ok = emqtt:publish_async(C, PubVia, Topic,  <<"stream data 1">>, [{qos, PubQos}],
                             undefined),

    {ok, {quic, _Conn, MalformStream}} = emqtt:start_data_stream(C, []),
    {ok, _} = quicer:send(MalformStream, <<0,0,0,0,0,0,0,0,0,0>>),

    ok = emqtt:publish_async(C, PubVia, Topic,  <<"stream data 2">>, [{qos, PubQos}],
                             undefined),
    LargePart3 = binary:copy(<<"stream data3">>, 2000),
    ok = emqtt:publish_async(C, PubVia, Topic,  LargePart3, [{qos, PubQos}],
                             undefined),
    PubRecvs = recv_pub(3),
    ?assertMatch(
       [ {publish, #{ client_pid := C
                    , packet_id := PktId1
                    , payload := <<"stream data 1">>
                    , qos := RecQos
                    , topic := Topic
                    }
         }
       , {publish, #{ client_pid := C
                    , packet_id := PktId2
                    , payload := <<"stream data 2">>
                    , qos := RecQos
                    , topic := Topic
                    }
         }
       , {publish, #{ client_pid := C
                    , packet_id := PktId3
                    , payload := LargePart3
                    , qos := RecQos
                    , topic := Topic
                    }
         }
       ], PubRecvs),

    case quicer:send(MalformStream, <<0,0,0,0,0,0,0,0,0,0>>) of
        {ok, 10} -> ok;
        {error, cancelled} -> ok;
        {error, stm_send_error, aborted} -> ok;
        {error, closed} -> ok
    end,

    timer:sleep(200),
    ?assert(is_list(emqtt:info(C))),

    case quicer:send(MalformStream, <<0,0,0,0,0,0,0,0,0,0>>) of
        {error, stm_send_error, aborted} -> ok;
        {error, closed} -> ok
    end,
    timer:sleep(200),
    ?assert(is_list(emqtt:info(C))),

    ok = emqtt:disconnect(C).

t_multi_streams_sub_pub_async(Config) ->
    Topic = atom_to_binary(?FUNCTION_NAME),
    PubQos = ?config(pub_qos, Config),
    SubQos = ?config(sub_qos, Config),
    RecQos = calc_qos(PubQos, SubQos),
    PktId1 = calc_pkt_id(RecQos, 1),
    Topic2 = << Topic/binary, "_two">>,
    {ok, C} = emqtt:start_link([{proto_ver, v5} | Config]),
    {ok, _} = emqtt:quic_connect(C),
    {ok, _, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic, [{qos, SubQos}]}]),
    {ok, _, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic2, [{qos, SubQos}]}]),
    ok = emqtt:publish_async(C, {new_data_stream, []}, Topic,  <<"stream data 1">>, [{qos, PubQos}],
                             undefined),
    ok = emqtt:publish_async(C, {new_data_stream, []}, Topic2,  <<"stream data 2">>, [{qos, PubQos}],
                             undefined),
    PubRecvs = recv_pub(2),
    ?assertMatch(
       [ {publish, #{ client_pid := C
                    , packet_id := PktId1
                    , payload := <<"stream data", _/binary>>
                    , qos := RecQos
                    }
         }
       , {publish, #{ client_pid := C
                    , packet_id := PktId1
                    , payload := <<"stream data", _/binary>>
                    , qos := RecQos
                    }
         }
       ], PubRecvs),
    Payloads = [ P || {publish, #{payload := P}} <- PubRecvs ],
    ?assert( [<<"stream data 1">>, <<"stream data 2">>] == Payloads orelse
             [<<"stream data 2">>, <<"stream data 1">>] == Payloads),
    ok = emqtt:disconnect(C).

t_multi_streams_sub_pub_sync(Config) ->
    PubQos = ?config(pub_qos, Config),
    SubQos = ?config(sub_qos, Config),
    RecQos = calc_qos(PubQos, SubQos),
    PktId1 = calc_pkt_id(RecQos, 1),
    Topic = atom_to_binary(?FUNCTION_NAME),
    Topic2 = << Topic/binary, "two">>,
    {ok, C} = emqtt:start_link([{proto_ver, v5} | Config]),
    {ok, _} = emqtt:quic_connect(C),
    {ok, #{via := SVia1}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic, [{qos, SubQos}]}]),
    {ok, #{via := SVia2}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic2, [{qos, SubQos}]}]),

    case emqtt:publish_via(C, {new_data_stream, []}, Topic, #{},  <<"stream data 3">>, [{qos, PubQos}]) of
        ok when PubQos == 0 ->
            Via1 = undefined,
            ok;
        {ok, #{reason_code := 0, via := Via1}} -> ok
    end,
    case emqtt:publish_via(C, {new_data_stream, []}, Topic2, #{},  <<"stream data 4">>, [{qos, PubQos}]) of
        ok when PubQos == 0 -> ok;
        {ok, #{reason_code := 0, via := Via2}} ->
            ?assert(Via1 =/= Via2),
            ok
    end,
    ct:pal("SVia1: ~p, SVia2: ~p", [SVia1, SVia2]),
    PubRecvs = recv_pub(2),
    ?assertMatch(
       [ {publish, #{ client_pid := C
                    , packet_id := PktId1
                    , payload := <<"stream data 3">>
                    , qos := RecQos
                    , via := SVia1
                    }
         }
       , {publish, #{ client_pid := C
                    , packet_id := PktId1
                    , payload := <<"stream data 4">>
                    , qos := RecQos
                    , via := SVia2
                    }
         }
       ], lists:sort(PubRecvs)),
    ok = emqtt:disconnect(C).

t_multi_streams_dup_sub(Config) ->
    PubQos = ?config(pub_qos, Config),
    SubQos = ?config(sub_qos, Config),
    RecQos = calc_qos(PubQos, SubQos),
    PktId1 = calc_pkt_id(RecQos, 1),
    Topic = atom_to_binary(?FUNCTION_NAME),
    {ok, C} = emqtt:start_link([{proto_ver, v5} | Config]),
    {ok, _} = emqtt:quic_connect(C),
    {ok, #{via := SVia1}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic, [{qos, SubQos}]}]),
    {ok, #{via := SVia2}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic, [{qos, SubQos}]}]),

    #{data_stream_socks := [{quic, _Conn, SubStream} | _]} = proplists:get_value(extra, emqtt:info(C)),
    ?assertEqual(2, length(emqtt_test_lib:subscriptions(Topic))),

    case emqtt:publish_via(C, {new_data_stream, []}, Topic, #{},  <<"stream data 3">>, [{qos, PubQos}]) of
        ok when PubQos == 0 ->
            ok;
        {ok, #{reason_code := 0, via := _Via1}} -> ok
    end,
    PubRecvs = recv_pub(2),
    ?assertMatch(
       [ {publish, #{ client_pid := C
                    , packet_id := PktId1
                    , payload := <<"stream data 3">>
                    , qos := RecQos
                    }
         }
       , {publish, #{ client_pid := C
                    , packet_id := PktId1
                    , payload := <<"stream data 3">>
                    , qos := RecQos
                    }
         }
       ], lists:sort(PubRecvs)),

    RecvVias = [ Via || {publish, #{via := Via }} <- PubRecvs],

    ct:pal("~p, ~p, ~n recv from: ~p~n", [SVia1, SVia2, PubRecvs]),
    %% Can recv in any order
    ?assert([SVia1, SVia2] == RecvVias orelse [SVia2, SVia1] == RecvVias),

    %% Shutdown one stream
    quicer:async_shutdown_stream(SubStream, ?QUIC_STREAM_SHUTDOWN_FLAG_GRACEFUL, 500),
    timer:sleep(100),

    ?assertEqual(1, length(emqtt_test_lib:subscriptions(Topic))),

    ok = emqtt:disconnect(C).

t_multi_streams_corr_topic(Config) ->
    PubQos = ?config(pub_qos, Config),
    SubQos = ?config(sub_qos, Config),
    RecQos = calc_qos(PubQos, SubQos),
    PktId1 = calc_pkt_id(RecQos, 1),
    PktId2 = calc_pkt_id(RecQos, 2),
    Topic = atom_to_binary(?FUNCTION_NAME),
    {ok, C} = emqtt:start_link([{proto_ver, v5} | Config]),
    {ok, _} = emqtt:quic_connect(C),
    {ok, #{via := SubVia}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic, [{qos, SubQos}]}]),

    case emqtt:publish_via(C, {new_data_stream, []}, Topic, #{},  <<1,2,3,4,5>>, [{qos, PubQos}]) of
        ok when PubQos == 0 ->
            ok;
        {ok, #{reason_code := 0, via := _Via}} -> ok
    end,

    #{data_stream_socks := [PubVia | _]} = proplists:get_value(extra, emqtt:info(C)),
    ?assert(PubVia =/= SubVia),

    case emqtt:publish_via(C, PubVia, Topic, #{},  <<6,7,8,9>>, [{qos, PubQos}]) of
        ok when PubQos == 0 -> ok;
        {ok, #{reason_code := 0, via := PubVia}} -> ok
    end,
    PubRecvs = recv_pub(2),
    ?assertMatch(
       [ {publish, #{ client_pid := C
                    , packet_id := PktId1
                    , payload := <<1,2,3,4,5>>
                    , qos := RecQos
                    }
         }
       , {publish, #{ client_pid := C
                    , packet_id := PktId2
                    , payload := <<6,7,8,9>>
                    , qos := RecQos
                    }
         }
       ], PubRecvs),
    ok = emqtt:disconnect(C).

t_multi_streams_unsub(Config) ->
    PubQos = ?config(pub_qos, Config),
    SubQos = ?config(sub_qos, Config),
    RecQos = calc_qos(PubQos, SubQos),
    PktId1 = calc_pkt_id(RecQos, 1),

    Topic = atom_to_binary(?FUNCTION_NAME),
    {ok, C} = emqtt:start_link([{proto_ver, v5} | Config]),
    {ok, _} = emqtt:quic_connect(C),
    {ok, #{via := SubVia}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic, [{qos, SubQos}]}]),
    case emqtt:publish_via(C, {new_data_stream, []}, Topic, #{},  <<1,2,3,4,5>>, [{qos, PubQos}]) of
        ok when PubQos == 0 ->
            ok;
        {ok, #{reason_code := 0, via := _PVia}} ->
            ok
    end,

    #{data_stream_socks := [PubVia | _]} = proplists:get_value(extra, emqtt:info(C)),
    ?assert(PubVia =/= SubVia),
    PubRecvs = recv_pub(1),
    ?assertMatch(
       [ {publish, #{ client_pid := C
                    , packet_id := PktId1
                    , payload := <<1,2,3,4,5>>
                    , qos := RecQos
                    }
         }
       ], PubRecvs),

    emqtt:unsubscribe_via(C, SubVia, Topic),

    case emqtt:publish_via(C, PubVia, Topic, #{},  <<6,7,8,9>>, [{qos, PubQos}]) of
        ok when PubQos == 0 ->
            ok;
        {ok, #{reason_code := 16, via := PubVia, reason_code_name := no_matching_subscribers }} ->
            ok
    end,

    timeout = recv_pub(1),
    ok = emqtt:disconnect(C).

t_multi_streams_unsub_via_other(Config) ->
    PubQos = ?config(pub_qos, Config),
    SubQos = ?config(sub_qos, Config),
    RecQos = calc_qos(PubQos, SubQos),
    PktId1 = calc_pkt_id(RecQos, 1),
    PktId2 = calc_pkt_id(RecQos, 2),

    Topic = atom_to_binary(?FUNCTION_NAME),
    Topic2 = << Topic/binary, "two">>,
    {ok, C} = emqtt:start_link([{proto_ver, v5} | Config]),
    {ok, _} = emqtt:quic_connect(C),
    {ok, #{via := _SVia}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic, [{qos, SubQos}]}]),
    {ok, #{via := SVia2}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic2, [{qos, SubQos}]}]),

    case emqtt:publish_via(C, {new_data_stream, []}, Topic, #{},  <<1,2,3,4,5>>, [{qos, PubQos}]) of
        ok when PubQos == 0 -> ok;
        {ok, #{reason_code := 0, via := _PVia}} -> ok
    end,

    PubRecvs = recv_pub(1),
    ?assertMatch(
       [ {publish, #{ client_pid := C
                    , packet_id := PktId1
                    , payload := <<1,2,3,4,5>>
                    , qos := RecQos
                    }
         }
       ], PubRecvs),

    #{data_stream_socks := [PubVia | _]} = proplists:get_value(extra, emqtt:info(C)),

    %% Unsub topic1 via stream2 should fail with error code 17: "No subscription existed"
    {ok, #{via := SVia2}, [17]} = emqtt:unsubscribe_via(C, SVia2, Topic),

    case emqtt:publish_via(C, PubVia, Topic, #{},  <<6,7,8,9>>, [{qos, PubQos}]) of
        ok when PubQos == 0 -> ok;
        {ok, #{reason_code := 0, via := _PVia2 }} ->
            ok
    end,

    PubRecvs2 = recv_pub(1),
    ?assertMatch(
       [ {publish, #{ client_pid := C
                    , packet_id := PktId2
                    , payload := <<6,7,8,9>>
                    , qos := RecQos
                    }
         }
       ], PubRecvs2),
    ok = emqtt:disconnect(C).

t_multi_streams_shutdown_data_stream_abortive(Config) ->
    PubQos = ?config(pub_qos, Config),
    SubQos = ?config(sub_qos, Config),
    RecQos = calc_qos(PubQos, SubQos),
    PktId1 = calc_pkt_id(RecQos, 1),

    Topic = atom_to_binary(?FUNCTION_NAME),
    Topic2 = << Topic/binary, "two">>,
    {ok, C} = emqtt:start_link([{proto_ver, v5} | Config]),
    {ok, _} = emqtt:quic_connect(C),
    {ok, #{via := SVia}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic, [{qos, SubQos}]}]),
    {ok, #{via := SVia2}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic2, [{qos, SubQos}]}]),

    ?assert(SVia =/= SVia2),

    case emqtt:publish_via(C, {new_data_stream, []}, Topic, #{},  <<1,2,3,4,5>>, [{qos, PubQos}]) of
        ok when PubQos == 0 -> ok;
        {ok, #{reason_code := 0, via := _PVia}} -> ok
    end,

    PubRecvs = recv_pub(1),
    ?assertMatch(
       [ {publish, #{ client_pid := C
                    , packet_id := PktId1
                    , payload := <<1,2,3,4,5>>
                    , qos := RecQos
                    }
         }
       ], PubRecvs),

    #{data_stream_socks := [PubVia | _]} = proplists:get_value(extra, emqtt:info(C)),
    {quic, _Conn, DataStream} = PubVia,
    quicer:shutdown_stream(DataStream, ?QUIC_STREAM_SHUTDOWN_FLAG_ABORT_SEND, 500, 100),
    timer:sleep(500),
    %% Still alive
    ?assert(is_list(emqtt:info(C))).

t_multi_streams_shutdown_ctrl_stream(Config) ->
    PubQos = ?config(pub_qos, Config),
    SubQos = ?config(sub_qos, Config),
    RecQos = calc_qos(PubQos, SubQos),
    PktId1 = calc_pkt_id(RecQos, 1),

    Topic = atom_to_binary(?FUNCTION_NAME),
    Topic2 = << Topic/binary, "two">>,
    {ok, C} = emqtt:start_link([{proto_ver, v5} | Config]),
    unlink(C),
    {ok, _} = emqtt:quic_connect(C),
    {ok, #{via := _SVia}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic, [{qos, SubQos}]}]),
    {ok, #{via := _SVia2}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic2, [{qos, SubQos}]}]),

    case emqtt:publish_via(C, {new_data_stream, []}, Topic, #{},  <<1,2,3,4,5>>, [{qos, PubQos}]) of
        ok when PubQos == 0 -> ok;
        {ok, #{reason_code := 0, via := _PVia}} -> ok
    end,

    PubRecvs = recv_pub(1),
    ?assertMatch(
       [ {publish, #{ client_pid := C
                    , packet_id := PktId1
                    , payload := <<1,2,3,4,5>>
                    , qos := RecQos
                    }
         }
       ], PubRecvs),

    {quic, _Conn, Ctrlstream} = proplists:get_value(socket, emqtt:info(C)),
    quicer:shutdown_stream(Ctrlstream, ?config(stream_shutdown_flag, Config), 500, 1000),
    timer:sleep(500),
    %% Client should be closed
    ?assertMatch({'EXIT', {noproc, {gen_statem, call, [_,info,infinity] } }}, catch emqtt:info(C)).

t_multi_streams_shutdown_ctrl_stream_then_reconnect(Config) ->
    erlang:process_flag(trap_exit, true),
    PubQos = ?config(pub_qos, Config),
    SubQos = ?config(sub_qos, Config),
    RecQos = calc_qos(PubQos, SubQos),
    PktId1 = calc_pkt_id(RecQos, 1),

    Topic = atom_to_binary(?FUNCTION_NAME),
    Topic2 = << Topic/binary, "two">>,
    {ok, C} = emqtt:start_link([{proto_ver, v5}, {reconnect, true},
                                {clean_start, false},
                                {clientid, <<"shutdown_ctrl_stream_then_reconnect">>},
                                {connect_timeout, 5} %% speedup test
                               | Config]),
    {ok, _} = emqtt:quic_connect(C),
    {ok, #{via := SVia}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic, [{qos, SubQos}]}]),
    {ok, #{via := SVia2}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic2, [{qos, SubQos}]}]),

    ?assert(SVia2 =/= SVia),

    case emqtt:publish_via(C, {new_data_stream, []}, Topic, #{},  <<1,2,3,4,5>>, [{qos, PubQos}]) of
        ok when PubQos == 0 -> ok;
        {ok, #{reason_code := 0, via := _PVia}} -> ok
    end,

    PubRecvs = recv_pub(1),
    ?assertMatch(
       [ {publish, #{ client_pid := C
                    , packet_id := PktId1
                    , payload := <<1,2,3,4,5>>
                    , qos := RecQos
                    }
         }
       ], PubRecvs),

    {quic, _Conn, Ctrlstream} = proplists:get_value(socket, emqtt:info(C)),
    quicer:shutdown_stream(Ctrlstream, ?config(stream_shutdown_flag, Config), 500, 100),
    timer:sleep(200),
    %% Client should be closed
    ?assert(is_list(emqtt:info(C))).


t_multi_streams_remote_shutdown(Config) ->
    erlang:process_flag(trap_exit, true),
    PubQos = ?config(pub_qos, Config),
    SubQos = ?config(sub_qos, Config),
    RecQos = calc_qos(PubQos, SubQos),
    PktId1 = calc_pkt_id(RecQos, 1),

    Topic = atom_to_binary(?FUNCTION_NAME),
    Topic2 = << Topic/binary, "two">>,
    {ok, C} = emqtt:start_link([{proto_ver, v5}, {reconnect, false},
                                {connect_timeout, 5} %% speedup test
                               | Config]),
    {ok, _} = emqtt:quic_connect(C),
    {ok, #{via := SVia}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic, [{qos, SubQos}]}]),
    {ok, #{via := SVia2}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic2, [{qos, SubQos}]}]),

    ?assert(SVia2 =/= SVia),

    case emqtt:publish_via(C, {new_data_stream, []}, Topic, #{},  <<1,2,3,4,5>>, [{qos, PubQos}]) of
        ok when PubQos == 0 -> ok;
        {ok, #{reason_code := 0, via := _PVia}} -> ok
    end,

    PubRecvs = recv_pub(1),
    ?assertMatch(
       [ {publish, #{ client_pid := C
                    , packet_id := PktId1
                    , payload := <<1,2,3,4,5>>
                    , qos := RecQos
                    }
         }
       ], PubRecvs),

    {quic, _Conn, _Ctrlstream} = proplists:get_value(socket, emqtt:info(C)),

    ok = emqtt_test_lib:stop_listeners(),

    timer:sleep(200),
    ok = emqtt_test_lib:start_listeners(),

    %% Client should be closed
    ?assertMatch({'EXIT', {noproc, {gen_statem, call, [_,info,infinity] } }}, catch emqtt:info(C)).


t_multi_streams_remote_shutdown_with_reconnect(Config) ->
    erlang:process_flag(trap_exit, true),
    PubQos = ?config(pub_qos, Config),
    SubQos = ?config(sub_qos, Config),
    RecQos = calc_qos(PubQos, SubQos),
    PktId1 = calc_pkt_id(RecQos, 1),

    Topic = atom_to_binary(?FUNCTION_NAME),
    Topic2 = << Topic/binary, "two">>,
    {ok, C} = emqtt:start_link([{proto_ver, v5}, {reconnect, true},
                                {clean_start, false},
                                {clientid, <<"remote_shutdown_with_reconnect">>},
                                {connect_timeout, 5} %% speedup test
                               | Config]),
    {ok, _} = emqtt:quic_connect(C),
    {ok, #{via := SVia}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic, [{qos, SubQos}]}]),
    {ok, #{via := SVia2}, [SubQos]} = emqtt:subscribe_via(C, {new_data_stream, []}, #{}, [{Topic2, [{qos, SubQos}]}]),

    ?assert(SVia2 =/= SVia),

    case emqtt:publish_via(C, {new_data_stream, []}, Topic, #{},  <<1,2,3,4,5>>, [{qos, PubQos}]) of
        ok when PubQos == 0 -> ok;
        {ok, #{reason_code := 0, via := _PVia}} -> ok
    end,

    PubRecvs = recv_pub(1),
    ?assertMatch(
       [ {publish, #{ client_pid := C
                    , packet_id := PktId1
                    , payload := <<1,2,3,4,5>>
                    , qos := RecQos
                    }
         }
       ], PubRecvs),

    {quic, _Conn, _Ctrlstream} = proplists:get_value(socket, emqtt:info(C)),

    ok = emqtt_test_lib:stop_listeners(),

    timer:sleep(200),

    ok = emqtt_test_lib:start_listeners(),
    %% Client is alive.
    ?assert(is_list(emqtt:info(C))).

t_ssl_keylogfile_dump(Config) ->
    TargetFName = filename:join(["/tmp/", ?FUNCTION_NAME]),
    erlang:process_flag(trap_exit, true),
    PubQos = ?config(pub_qos, Config),
    Topic = atom_to_binary(?FUNCTION_NAME),
    %% GIVEN: quic conn opt sslkeylogfile is set
    {ok, C} = emqtt:start_link([{proto_ver, v5}, {reconnect, true},
                                {clean_start, false},
                                {clientid, <<"remote_shutdown_with_reconnect">>},
                                {connect_timeout, 5}, %% speedup test
                                {quic_opts, {[{sslkeylogfile, TargetFName}],[]}}
                               | Config]),
    %% WHEN: client connected to server successfully
    {ok, _} = emqtt:quic_connect(C),
    case emqtt:publish_via(C, {logic_stream_id, 1, #{}}, Topic, #{},  <<1,2,3,4,5>>, [{qos, PubQos}]) of
        ok when PubQos == 0 -> ok;
        {ok, #{reason_code := 0, via := _PVia}} -> ok
    end,
    %% THEN: file is created and none empty.
    ?assertMatch({ok, #file_info{type = regular, size = S}} when S > 0, file:read_file_info(TargetFName)),
    file:delete(TargetFName),
    ok.

%%--------------------------------------------------------------------
%% Helper functions
%%--------------------------------------------------------------------
send_and_recv_with(Sock) ->
    {ok, {IP, _}} = emqtt_quic:sockname(Sock),
    ?assert(lists:member(tuple_size(IP), [4, 8])),
    ok = emqtt_quic:send(Sock, <<"ping">>),
    emqtt_quic:setopts(Sock, [{active, false}]),
    {ok, <<"pong">>} = emqtt_quic:recv(Sock, 0),
    ok = emqtt_quic:setopts(Sock, [{active, 100}]),
    {ok, Stats} = emqtt_quic:getstat(Sock, [send_cnt, recv_cnt]),
    %% connection level counters, not stream level
    [{send_cnt, _}, {recv_cnt, _}] = Stats.


certfile(Config) ->
    filename:join(?config(quic_cert_dir, Config), "localhost.pem").

keyfile(Config) ->
    filename:join(?config(quic_cert_dir, Config), "localhost.key").


recv_pub(Count) ->
    recv_pub(Count, []).

recv_pub(0, Acc) ->
    lists:reverse(Acc);
recv_pub(Count, Acc) ->
    receive
        {publish, _Prop} = Pub ->
            recv_pub(Count-1, [Pub | Acc])
    after 100 ->
            timeout
    end.

all_tc() ->
    emqtt_test_lib:all(?MODULE).

-spec calc_qos(0|1|2, 0|1|2) -> 0|1|2.
calc_qos(PubQos, SubQos)->
    if PubQos > SubQos ->
            SubQos;
       SubQos > PubQos ->
            PubQos;
       true ->
            PubQos
    end.
-spec calc_pkt_id(0|1|2, non_neg_integer()) -> undefined | non_neg_integer().
calc_pkt_id(0, _Id)->
    undefined;
calc_pkt_id(1, Id)->
    Id;
calc_pkt_id(2, Id)->
    Id.

-else.

all() ->
    [].
-endif. %% BUILD_WITHOUT_QUIC
