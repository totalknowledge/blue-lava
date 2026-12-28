# Networking

| Capability | Provider | Module |
| --- | --- | --- |
| `bluelava.network` | Sulfur WebTransport when linked | `modules/network` |

Networking is optional. A single-player or scientific run must not open a socket. Enable it per game and deployment, not globally in Core.

Sulfur owns the transport, TLS, buffering, readiness, and connection lifetime. Blue Lava owns participants, authentication, authority, commands, and replication. Transport reads and writes go through Sulfur's asynchronous readiness. Do not block a domain step on the network.

## Protocol

The application protocol uses Sulfur's portable structured values and Blue Lava's existing property model. Framing, message schemas, and compatibility rules sit above that codec. Do not add a second serializer because a Sulfur limit is inconvenient. The protocol and replication libraries stay free of language-runtime dependencies.

Not every message is reliable or ordered. Choose the delivery that matches the data. Version the frame so older peers fail clearly.

## Authority

Local authority and a dedicated server share the same gameplay path. The deployment chooses who is authoritative. A client replica applies authoritative state. It does not write the authoritative save. Entity interest and ownership follow the session rules in Core. Do not invent a parallel object model for remote entities.

WebTransport and remote Server Admin connections are Linux-only in this release. WebTransport setup is documented in `website/engine-internals.html`. Link it only into the Player or Server build that the game actually needs.
