import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'tls_trust.dart';

/// Where the app keeps who it talks to and what it uses to prove itself.
///
/// **Every credential is scoped to the server origin, and that is not
/// cosmetic** (architecture §8, MA-ADR-09). A device token minted by server A
/// is meaningless to server B, and sending it there does not merely fail — it
/// hands a working credential for A to an unrelated host. So the secure-storage
/// key is `ps_device_token::<origin>` rather than `ps_device_token`, and
/// switching servers selects that origin's own token, registering a new device
/// if there is not one.
///
/// The split between the two stores is deliberate:
///
/// * the **device token** is a secret and lives only in the platform keystore —
///   never in the database, never in preferences, never in a log;
/// * the **origin** and any **accepted certificate fingerprint** are not
///   secrets. The user typed the one, and the other is public certificate data.
///   Keeping them out of the keystore leaves the keystore for things that are
///   actually secret.
abstract interface class CredentialStore {
  /// The server the app is pointed at, or null on a fresh install.
  Future<String?> origin();

  /// Remember [origin] as the server. Typed once, then persisted, so the user
  /// never types it again.
  Future<void> setOrigin(String origin);

  /// This origin's device token, or null if the phone has not registered with
  /// it yet.
  Future<String?> deviceToken(String origin);

  Future<void> setDeviceToken(String origin, String token);

  /// Drop this origin's token — sign-out, or a revoked device.
  Future<void> clearDeviceToken(String origin);

  /// Wipe everything. A signed-out phone retains nothing (architecture §8).
  Future<void> clearAll();
}

/// The real one: keystore for the token, preferences for the rest.
class PsCredentialStore implements CredentialStore {
  PsCredentialStore({FlutterSecureStorage? secure})
    : _secure = secure ?? _defaultSecure;

  static const _originKey = 'ps_server_origin';
  static const _tokenPrefix = 'ps_device_token::';

  /// `first_unlock_this_device`: the token is needed by a background upload,
  /// which can run while the phone is locked, but it must not be restored onto
  /// a different device from a backup.
  static const _defaultSecure = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  final FlutterSecureStorage _secure;

  @override
  Future<String?> origin() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_originKey);
  }

  @override
  Future<void> setOrigin(String origin) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_originKey, origin);
  }

  @override
  Future<String?> deviceToken(String origin) =>
      _secure.read(key: '$_tokenPrefix$origin');

  @override
  Future<void> setDeviceToken(String origin, String token) =>
      _secure.write(key: '$_tokenPrefix$origin', value: token);

  @override
  Future<void> clearDeviceToken(String origin) =>
      _secure.delete(key: '$_tokenPrefix$origin');

  @override
  Future<void> clearAll() async {
    await _secure.deleteAll();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_originKey);
  }
}

/// In-memory, for tests.
class InMemoryCredentialStore implements CredentialStore {
  InMemoryCredentialStore({String? origin, Map<String, String>? tokens})
    : _tokens = {...?tokens} {
    // Assigned in the body rather than the initialiser list: `_origin` is
    // mutable, and a named parameter cannot carry a private field's name.
    _origin = origin;
  }

  String? _origin;
  final Map<String, String> _tokens;

  /// Everything written, so a test can assert a token never went anywhere it
  /// should not have.
  Map<String, String> get tokens => Map.unmodifiable(_tokens);

  @override
  Future<String?> origin() async => _origin;

  @override
  Future<void> setOrigin(String origin) async => _origin = origin;

  @override
  Future<String?> deviceToken(String origin) async => _tokens[origin];

  @override
  Future<void> setDeviceToken(String origin, String token) async {
    _tokens[origin] = token;
  }

  @override
  Future<void> clearDeviceToken(String origin) async {
    _tokens.remove(origin);
  }

  @override
  Future<void> clearAll() async {
    _origin = null;
    _tokens.clear();
  }
}

/// Accepted certificate fingerprints, persisted per origin.
class PsTrustStore implements TrustStore {
  static const _prefix = 'ps_cert_fingerprint::';

  @override
  Future<String?> accepted(String origin) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('$_prefix$origin');
  }

  @override
  Future<void> accept(String origin, String fingerprint) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('$_prefix$origin', fingerprint);
  }

  @override
  Future<void> forget(String origin) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_prefix$origin');
  }
}
