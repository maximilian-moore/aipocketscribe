import 'package:flutter/services.dart';

/// Opens http(s) links in the system browser.
///
/// Anything else — `javascript:`, `file:`, a missing scheme — is refused here
/// and never handed to the platform. A failed open returns false so the
/// account screen can offer Copy link instead.
const externalUrlChannel = MethodChannel('org.pocketscribe.app/external_url');

Future<bool> openExternalUrl(String url) async {
  final uri = Uri.tryParse(url.trim());
  final scheme = uri?.scheme.toLowerCase();
  if (uri == null || (scheme != 'http' && scheme != 'https')) {
    return false;
  }
  try {
    final opened = await externalUrlChannel.invokeMethod<bool>('openUrl', {
      'url': url,
    });
    return opened ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}
