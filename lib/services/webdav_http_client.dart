import 'dart:io';

/// Normalizes a URI host for exact comparison with `badCertificateCallback`'s
/// `host` argument (lowercased, without optional IPv6 brackets or trailing dot).
String normalizeWebDavTlsHost(String host) {
  var value = host.trim().toLowerCase();
  if (value.startsWith('[') && value.endsWith(']') && value.length > 2) {
    value = value.substring(1, value.length - 1);
  }
  while (value.endsWith('.') && value.length > 1) {
    value = value.substring(0, value.length - 1);
  }
  return value;
}

/// Returns whether [host]:[port] matches the configured HTTPS [endpoint] so
/// certificate bypass never applies to any other origin.
bool matchesWebDavTlsEndpoint(Uri endpoint, String host, int port) {
  if (endpoint.scheme != 'https' || endpoint.host.isEmpty) return false;
  final expectedPort = endpoint.hasPort ? endpoint.port : 443;
  return normalizeWebDavTlsHost(host) ==
          normalizeWebDavTlsHost(endpoint.host) &&
      port == expectedPort;
}

/// Creates a dedicated `dart:io` [HttpClient] scoped solely to WebDAV sync.
///
/// When [allowInsecureTls] is true, certificate verification is relaxed only
/// on this client instance and only for the exact host and port of [endpoint].
/// Global [HttpOverrides] is never touched, so unrelated App traffic stays
/// under strict TLS verification.
HttpClient createWebDavHttpClient(
  Uri? endpoint, {
  bool allowInsecureTls = false,
  Duration connectionTimeout = const Duration(seconds: 20),
}) {
  final client = HttpClient()..connectionTimeout = connectionTimeout;
  if (allowInsecureTls &&
      endpoint != null &&
      endpoint.scheme == 'https' &&
      endpoint.host.isNotEmpty) {
    client.badCertificateCallback =
        (X509Certificate _, String host, int port) =>
            matchesWebDavTlsEndpoint(endpoint, host, port);
  }
  return client;
}
