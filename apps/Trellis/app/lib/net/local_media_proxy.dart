/// Loopback HTTP proxy for cleartext local-network media playback on native
/// platforms.
///
/// Android's `network_security_config.xml` keeps the public internet strictly
/// HTTPS and permits cleartext HTTP only on `localhost` / `127.0.0.1`. When a
/// user plays a podcast episode hosted over cleartext HTTP on a local or
/// private network (RFC 1918, RFC 6598, IPv6 ULA, `.local`/`.lan`/`.home.arpa`,
/// or a private-DNS host resolving into those ranges), [LocalMediaProxy]
/// bridges that stream through an ephemeral `127.0.0.1` loopback listener so
/// the platform media player can stream and seek (HTTP Range) without relaxing
/// public cleartext security or hardcoding any hostnames or IPs.
library;

export 'local_media_proxy_stub.dart'
    if (dart.library.io) 'local_media_proxy_io.dart';
