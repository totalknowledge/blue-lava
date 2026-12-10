# 006. Per-path session routing on one WebTransport endpoint

## Status

- **Requested.** Blue Lava gives each route of a listening endpoint one owner (AD-21). On Sulfur WebTransport, a service can own only the endpoint's configured route, and a second service needs its own endpoint.

## Missing capability

`sulfur_webtransport_config.server_path` gives an endpoint exactly one route. `incoming_session` in `src/network/webtransport.c` refuses every other path, so one endpoint cannot serve several services.

The optional `authorize` callback sees the request path, authority and origin. It is called before the session exists, however, and the accepted `sulfur_webtransport_session` does not record the path. A caller therefore cannot tell which route an accepted session asked for. Matching callbacks to later accepts by their order would be fragile.

Blue Lava's network provider (`modules/network/source/bluelava/modules/network/webtransport.d`) therefore refuses `registerService` for any route but the configured one, and returns `NetworkStatus.unsupported`. The in-memory test network already routes by path, so Blue Lava's routing works and is tested without this capability.

## Proposed public API

- Let an endpoint serve several routes, or any route under a prefix, for example with `server_paths` and `server_path_count` beside `server_path`.
- Record the request path, without its query, on the session, and expose it:

  ```c
  sulfur_status sulfur_webtransport_session_request_path(const sulfur_webtransport_session *session,
      const char **path, size_t *size);
  ```

- Keep refusing paths the endpoint does not serve, and keep reporting them with `SULFUR_WEBTRANSPORT_EVENT_SESSION_REJECTED`.

## Ownership

Route matching and the request path belong to Sulfur's WebTransport transport. Blue Lava owns the services, their ownership, and which application handler receives each accepted session.
