/// Resolve-time SSRF hardening (law 3, the DNS-rebinding half).
/// Delegates directly to `comms_core`'s `isBlockedIpAddress` so Skein and
/// the app share a single canonical IP blocklist.
library;

import 'dart:io';

import 'package:comms_core/comms_core.dart' show isBlockedIpAddress;

/// Looks up [host]; Skein's default resolver is [InternetAddress.lookup],
/// injectable so tests never need real DNS.
typedef HostResolver = Future<List<InternetAddress>> Function(String host);

/// True when [addr] must never be connected to: delegates to `comms_core`'s
/// canonical [isBlockedIpAddress] covering loopback, link-local, RFC1918
/// private, CGNAT, broadcast, 192.0.0.0/24, site-local, unique-local IPv6,
/// unspecified, IPv4-mapped, IPv4-compatible, and NAT64 embeddings.
bool isUnsafeResolvedAddress(InternetAddress addr) {
  if (addr.isLoopback || addr.isLinkLocal) return true;
  if (addr.type != InternetAddressType.IPv4 &&
      addr.type != InternetAddressType.IPv6) {
    return true;
  }
  return isBlockedIpAddress(addr.rawAddress);
}
