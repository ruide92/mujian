import 'dart:io' show InternetAddress, InternetAddressType;

/// Addressing helpers for "this machine can reach it directly".
///
/// Two callers need the same answer for different reasons: Plex's connection
/// classifier, which labels a candidate `local` rather than `remote`, and the
/// Windows HTTP transport, which must keep a media server off the system proxy
/// (see `platform_http_client_io.dart`). The predicate lives here so the two
/// can never drift.

/// Strips the brackets IPv6 literals carry inside a URL and lowercases.
String normalizeHost(String host) {
  final bare = host.startsWith('[') && host.endsWith(']') ? host.substring(1, host.length - 1) : host;
  return bare.toLowerCase();
}

/// Whether [host] names a destination that is only reachable on the machine's
/// own network: a private/loopback/link-local literal, a single-label name, or
/// a name under a private-only suffix.
///
/// `100.64.0.0/10` counts — it is the carrier-grade NAT range Tailscale and
/// ZeroTier hand out, so a mesh address like `100.66.222.41` is a reachable
/// neighbour, not an internet host. `.ts.net` covers Tailscale's MagicDNS.
bool isLocalOrPrivateHost(String host) {
  final address = InternetAddress.tryParse(host);
  if (address != null) return isPrivateOrLocalAddress(address);

  if (host == 'localhost' || host == 'localhost.localdomain' || !host.contains('.')) return true;
  if (host.endsWith('.local') ||
      host.endsWith('.lan') ||
      host.endsWith('.home.arpa') ||
      host.endsWith('.internal') ||
      host.endsWith('.ts.net')) {
    return true;
  }

  return false;
}

/// Whether [address] is loopback, unspecified, RFC 1918, CGNAT, link-local or a
/// private IPv6 range.
bool isPrivateOrLocalAddress(InternetAddress address) {
  final bytes = address.rawAddress;
  if (address.type == InternetAddressType.IPv4 && bytes.length == 4) {
    final a = bytes.first;
    final b = bytes[1];
    return a == 0 ||
        a == 10 ||
        (a == 100 && b >= 64 && b <= 127) ||
        a == 127 ||
        (a == 169 && b == 254) ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168);
  }

  if (address.type == InternetAddressType.IPv6 && bytes.length == 16) {
    final first = bytes.first;
    final second = bytes[1];
    final isLoopback = bytes.take(15).every((b) => b == 0) && bytes[15] == 1;
    final isUnspecified = bytes.every((b) => b == 0);
    return isLoopback || isUnspecified || (first & 0xfe) == 0xfc || (first == 0xfe && (second & 0xc0) == 0x80);
  }

  return false;
}
