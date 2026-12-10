# Unreleased

- fix: leave the default cipher suites to OTP `ssl`. When `ssl_opts` set
  `versions` but not `ciphers`, emqtt offered every suite in
  `ssl:cipher_suites(all, Version)`, including static RSA and CBC suites.
  emqtt now passes `ciphers` to `ssl` only when the caller sets it, so OTP
  offers its default suites, which are all forward-secret. To connect to a
  server that supports only older suites, set `ciphers` in `ssl_opts`.
- feat: add the `--ciphers` CLI option, a comma separated list of cipher
  suite names. Before, `--tls-version` (default `tlsv1.2`) made the CLI offer
  every suite and there was no way to choose them.

# 1.16.2

- fix: reset the keepalive state when reconnecting. A connection lost with a
  PINGREQ outstanding left `awaiting_pingresp` set, so every later connection
  failed its first keepalive tick with `pingresp_timeout` and never stayed up
  past one keepalive interval. The sent-bytes counts `should_ping/1` compares
  were also carried over, so a new connection's first PINGREQ went out one
  interval late. Both are now cleared before reconnecting.

# 1.16.1

- feat: add the `ws_upgrade_options` option. The proplist is merged into the
  gun WebSocket upgrade options, so it can set limits gun does not expose
  otherwise (for example `max_frame_size`) and override the defaults
  (for example `compress`).
- build: require OTP 27 or newer. The minimum was 26, but cowlib 2.20.0 uses the
  `maybe` expression, which OTP 26 cannot parse without a feature flag, so the
  build fails on 26. macOS packages are now built on OTP 27 and 28.

# 1.16.0

- feat: add the `shuffle_hosts` option. When `true`, the `hosts` list is
  shuffled before every connect attempt (including reconnects), so clients
  with several brokers spread across them instead of all trying the first one.
  Defaults to `false`, which keeps the configured order: first host primary,
  the rest failover.
- fix: try the `hosts` list in the configured order. `init/2` built the list
  with a prepending fold, which reversed it, so `{hosts, [A, B]}` tried `B`
  first. The first entry is now tried first, as the README has always stated.

# 1.15.4

- fix: return clean, typed error reasons from failed connect attempts.
  - Frame parse failures (e.g. receiving TLS handshake bytes after connecting
    plain TCP to a TLS listener) now yield `{error, {frame_parse_error, Reason}}`
    instead of `{error, {tcp, Port, Bytes}}` (the raw socket event) or a
    `parse_packets_error` reason embedding a stacktrace. The parse failure
    details (reason, stacktrace, offending bytes) are logged instead.
  - Socket errors and closes while waiting for CONNACK reply the shutdown
    reason itself rather than the raw socket event; e.g. a rejected TLS client
    certificate now returns `{error, {tls_alert, {unknown_ca, _}}}` instead of
    `{error, {ssl_error, Sock, {tls_alert, {unknown_ca, _}}}}`, and a closed
    socket returns `{error, tcp_closed}` instead of `{error, {tcp_closed, Sock}}`.

# 1.15.3

- fix: re-arm the socket on `ssl_passive` events when `{active, N}` is configured.
  The handler matched the event's sslsocket against the one stored in state,
  which never matched because emqtt wraps the OTP `sslsocket` in its own
  `#ssl_socket{tcp, ssl}` record. The handler now peels into the wrapper on the
  SSL branch (#314).

# 1.15.2

- fix: do not merge MQTT v5 directional properties (`Receive-Maximum`,
  `Topic-Alias-Maximum`, `Maximum-Packet-Size`) from CONNACK into the
  client state. These properties describe opposite directions in
  CONNECT vs CONNACK, so merging them silently overwrote the client's
  own broker→client limits with the broker's client→broker limits.

# 1.15.1

- fix: emqtt should respect the sockopt `active`
- doc: fix typo in message type

# 1.15.0

- Build packages on OTP 27 and OTP 28.
- Drop OTP < 26 from the build matrix; raise `minimum_otp_vsn` to 26.0.
- Relax `cowlib` and `gun` version pins to `~> 2.13` and `~> 2.1` so
  emqtt can be used as a Mix/rebar3 dependency alongside packages that
  require newer 2.x releases (#308).

# 1.14.6
- Respect PINGRESP timeout.

# 1.14.5
- Fix hanging connection when TLS alert happens during `mqtt_connect`.

# 1.14.4
- Avoid hanging websocket connection caused by race condition.

# 1.14.3
- Fix hanging connection when TLS disconnect happens during `mqtt_connect`.

# 1.14.2

- WebSocket: Correctly adopt Gun 2.x interfaces and semantics.

# 1.14.1

- QUIC: Correctly handle peer stream recv abort.
- TLS1.3: Fix crash after recv session ticket

# 1.14.0

- Switch to using `gun` 2.1.0 as WebSocket client.

# 1.13.7

- Fix a typo in MQTT v3 reason code.

# 1.13.6

- Support QoE tcp latency tracking in SSL case.

# 1.13.5

- Avoid OTP crash reports by wrapping exit reason in the format `{shutdown,Reason}`.
- Avoid `badmatch` error when `websocket` connection timeout.
- Reformat some code for readability.
- Fix `emqtt` was not trying to reconnect in certain error scenarios.
- Fix function specs for `emqtt:connect/1` and `emqtt:ws_connect/1`.
- Add missing opts to `README.md`.

# 1.13.4

- Handle CONNECT packet send error asynchronously so to allow a retry.
- Handle `tcp_error` and `ssl_error` at `waiting_for_connack` state so to allow a retry.
- Change log level for `reconnect_due_to_connection_error` from `error` to `info`.
- Fix compile warnings on OTP 27.

# 1.13.3

- Fix compile issues on OTP 27.

# 1.13.2

- Support fine-tuneing QUIC transport options.

# 1.13.1

- Support QUIC stream ID.
- Improve exception context when broker did not assign client ID as expected.
  Changed `bad_client_id` to `no_client_id_assigned_by_broker` so we know it's broker to blame but not client.

# 1.13.0

- Support Kerberos authentication callbacks.

# 1.12.0

- Add `max_inflight` option.
- Respect Receive-Maximum if advertised by server.
- Support SCRAM authentication callbacks.

# 1.11.0

- Add `connect` command which only establishes connection,
  but does not publish or subscribe.
- Add `--log-level` option to CLI.
- Add timestamp to CLI logs.
- Exit with non-zero code when CLI stops due to error.

# 1.10.0

- Export emqtt:qos/0, emqtt:topic/0 and emqtt:packet_id/0 as public types.
- Release packages on OTP 26
  - Stopped releasing on
    - EL 8
    - Ubuntu 18
    - Debian 10
  - Newly supported distros
    - EL 9
    - Debian 12
    - Ubuntu 22
    - Amazon Linux 2023

# 1.9.6

- Add `{auto_ack, never}` option fully disabling automatic QoS2 flow.

# 1.9.5

- Fix compilation warning.

# 1.9.4

- Respect reconnect option more robustly, attempting to reconnect in more cases.

# 1.9.3

- Attempt to reconnect when server sends a `DISCONNECT` packet, if reconnects are enabled.

# 1.9.2

- Allow external wrapped secrets as passwords.

# 1.9.1

- Removed 'maybe' type.
- Fix websocket transport options.
- Support OTP 26.
- Drop `reuse_sessions` and `secure_renegotiate` options when TLS 1.3 is the only version in use.

# 1.9.0

- Upgrade `quicer` lib

# 1.8.7

- Fix a race-condition caused crash when changing control process after SSL upgrade.
  The race-condition is from OTP's `ssl` lib, this fix only avoids `emqtt` process to crash.

# 1.8.6

- Sensitive data obfuscation in debug logs.

# 1.8.5

- Fix ssl error messages handeling.

# 1.8.4

- Support MacOS build for QUIC

# 1.8.3

- Support `binary()` hostname.

# 1.8.0-1.8.2

- Support QUIC Multi-stream

# 1.7.0

- Hide password in an anonymous function to prevent it from leaking into the (crash) logs [#168](https://github.com/emqx/emqtt/pull/168)
- Added `publish_async` APIs to support asynchronous publishing. [#165](https://github.com/emqx/emqtt/pull/165)
  Note that an incompatible update has been included, where the return format
  of the `publish` function has been changed to `ok | {ok, publish_reply()} | {error, Reason}`

- Fixed inflight message retry after reconnect [#166](https://github.com/emqx/emqtt/pull/166)
- Respect connect_timeout [#169](https://github.com/emqx/emqtt/pull/169)
