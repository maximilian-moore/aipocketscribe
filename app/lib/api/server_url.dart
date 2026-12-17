/// Turning what a person types into the one string that identifies their
/// server (MA-ADR-09).
///
/// PocketScribe is self-hosted. There is no default server, no discovery
/// service and no PocketScribe cloud to fall back on — every install points at
/// a different host, and a good share of them are reachable only on the owner's
/// own network. So the server address is the first field on the sign-in screen,
/// and people type it the way they say it: `192.168.1.50:8000`,
/// `pocketscribe.local/`, `https://scribe.example.com/`.
///
/// The normalised `scheme://host[:port]` is the **origin**, and it is the
/// identity of the server everywhere else in the app: the cookie jar, the
/// device token key, the accepted certificate fingerprint. Two spellings of the
/// same server must normalise to the same origin, or a user who types a
/// trailing slash today and not tomorrow gets treated as if they had moved to a
/// different server and silently loses their session.
///
/// Pure functions, no I/O, so the rules are testable without a network.
library;

/// Normalise what the user typed into an origin.
///
/// Throws [FormatException] with a message written for a person, not a
/// developer — this text goes straight under the field.
String normaliseOrigin(String raw) {
  final input = raw.trim();
  if (input.isEmpty) {
    throw const FormatException(
      'Enter the address of your PocketScribe server',
    );
  }

  // A scheme we cannot speak is a clearer error here than a failed connection
  // later. Checked before the "no scheme" branch so `ftp://x` is refused
  // rather than silently becoming `https://ftp://x`.
  final schemeMatch = RegExp(r'^([A-Za-z][A-Za-z0-9+.-]*):').firstMatch(input);
  final hasScheme = input.contains('://');
  if (schemeMatch != null && hasScheme) {
    final scheme = schemeMatch.group(1)!.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      throw FormatException('PocketScribe cannot use "$scheme://" addresses');
    }
  }

  final withScheme = hasScheme ? input : '${_assumedScheme(input)}://$input';

  final Uri uri;
  try {
    uri = Uri.parse(withScheme);
  } on FormatException {
    throw const FormatException('That does not look like an address');
  }

  if (uri.host.isEmpty) {
    throw const FormatException('That does not look like an address');
  }

  // A path is almost always a copied dashboard URL. Saying so is more useful
  // than quietly discarding it, because the user needs to know the app talks to
  // the server root and their reverse proxy has to as well.
  if (uri.path.isNotEmpty && uri.path != '/') {
    throw const FormatException('Enter just the address, without a path');
  }
  if (uri.hasQuery || uri.hasFragment) {
    throw const FormatException('Enter just the address, without a path');
  }
  if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) {
    throw const FormatException('That port number does not exist');
  }
  if (uri.userInfo.isNotEmpty) {
    throw const FormatException(
      'Enter just the address — PocketScribe asks for your email and password '
      'separately',
    );
  }

  final scheme = uri.scheme.toLowerCase();
  // `uri.port` reports the default for the scheme when none was given, so it
  // cannot distinguish "no port" from ":443". `hasPort` can.
  final port = uri.hasPort ? ':${uri.port}' : '';
  return '$scheme://${_hostFor(uri)}$port';
}

/// The host as it must appear in an origin string.
///
/// `Uri.host` strips the brackets from an IPv6 literal, so interpolating it
/// bare produces `http://::1:8000` — the colons collide with the port
/// separator and the result is not an address at all. Anything containing a
/// colon is therefore an IPv6 literal and gets its brackets back.
String _hostFor(Uri uri) {
  final host = uri.host.toLowerCase();
  return host.contains(':') ? '[$host]' : host;
}

/// Which scheme to assume when the user did not type one.
///
/// LAN hosts are rarely on TLS and public ones always are, so guessing by shape
/// is right far more often than a fixed default: assuming `https` for
/// `192.168.1.50:8000` fails with a TLS error that reads like a broken server,
/// and assuming `http` for a public hostname would send a password in clear.
String _assumedScheme(String input) {
  final hostPart = input.split('/').first.split('@').last;
  final host = hostPart.contains(']')
      ? hostPart.substring(0, hostPart.indexOf(']') + 1) // bracketed IPv6
      : hostPart.split(':').first;
  final lower = host.toLowerCase();

  if (lower == 'localhost' || lower.endsWith('.local')) return 'http';
  if (_isIpv4(lower)) return 'http';
  if (hostPart.startsWith('[')) return 'http'; // a literal IPv6 is a LAN thing
  return 'https';
}

bool _isIpv4(String host) {
  final parts = host.split('.');
  if (parts.length != 4) return false;
  for (final p in parts) {
    if (p.isEmpty || p.length > 3) return false;
    final n = int.tryParse(p);
    if (n == null || n < 0 || n > 255) return false;
  }
  return true;
}

/// Is this origin unencrypted?
///
/// Plain HTTP is allowed — refusing it would lock out exactly the
/// private-by-design LAN deployment this product exists for — but the app never
/// lets it look safe. The sign-in screen warns once, and the account screen
/// keeps the server marked insecure.
bool isInsecureOrigin(String origin) =>
    origin.toLowerCase().startsWith('http://');

/// The part worth showing a user, e.g. `192.168.1.50:8000`.
///
/// The scheme is dropped where it would be guessed back correctly, because the
/// encrypted/unencrypted marker already says it and repeating it in the field
/// is noise. **It is kept wherever dropping it would change the origin.** The
/// sign-in field is pre-filled from this, so anything that does not normalise
/// back to the origin it came from would silently point the app at a different
/// server on the next launch — an `https://` address on a LAN-shaped host
/// being the case that actually bites, since a bare IP or an IPv6 literal is
/// assumed to be `http`.
String displayHost(String origin) {
  final uri = Uri.tryParse(origin);
  if (uri == null || uri.host.isEmpty) return origin;
  final host = _hostFor(uri);
  final short = uri.hasPort ? '$host:${uri.port}' : host;
  try {
    return normaliseOrigin(short) == origin ? short : origin;
  } on FormatException {
    return origin;
  }
}
