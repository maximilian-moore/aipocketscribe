import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';

import 'credentials.dart';
import 'dio_client.dart';
import 'failures.dart';

/// The phone registering itself as a paired Device (MA-ADR-02).
///
/// The app signs in with email and password like the dashboard, then mints a
/// device token and uploads with that. It is worth being explicit about why,
/// because the alternative looks simpler: teaching `/ingest` to accept a
/// session cookie would widen an endpoint that today has exactly one narrow,
/// well-tested auth path. Registering instead means the upload path needs zero
/// backend change, the phone appears in the existing "Device & account" screen
/// beside any ESP32, and the user can revoke it there if the phone is lost.
///
/// **The token comes back exactly once.** It is written to the keystore
/// immediately, keyed by the origin that issued it, and never logged.
class DeviceApi {
  DeviceApi(this._client, this._credentials, {DeviceNamer? namer})
    : _namer = namer ?? defaultDeviceName;

  final PsApiClient _client;
  final CredentialStore _credentials;
  final DeviceNamer _namer;

  /// Register this phone with the current server and store the token.
  ///
  /// Returns the device id. The plaintext token is deliberately not returned:
  /// nothing outside this class has a reason to hold it, and a value that is
  /// never passed around cannot be logged by accident.
  Future<int> register({String? name}) async {
    final deviceName = name ?? await _namer();
    final result = await _client.send(
      (dio) => dio.post('/api/devices', data: {'name': deviceName}),
      decode: (body) => _CreatedDevice.fromJson(body),
    );
    // Immediately: the server will not tell us this token a second time.
    try {
      await _credentials.setDeviceToken(_client.origin, result.token);
    } catch (e) {
      // The keystore refused it. The token is now unrecoverable — so the
      // device it belongs to is useless, and leaving it behind would mean a
      // new orphan in the user's device list on every retry. Revoke it and say
      // what actually happened.
      try {
        await revoke(result.id);
      } catch (_) {
        // Best effort. The user can revoke it from the dashboard.
      }
      throw DeviceStorageFailure(e);
    }
    return result.id;
  }

  /// The token for the current origin, registering if there is not one yet.
  ///
  /// This is what the upload path calls, so that a missing or revoked token
  /// re-registers transparently instead of failing an upload the user has
  /// already made.
  Future<String> ensureToken() async {
    final existing = await _credentials.deviceToken(_client.origin);
    if (existing != null && existing.isNotEmpty) return existing;
    await register();
    final token = await _credentials.deviceToken(_client.origin);
    if (token == null) {
      throw StateError('registered a device but no token was stored');
    }
    return token;
  }

  /// Every device on this account, this phone included.
  Future<List<PsDevice>> list() {
    return _client.send(
      (dio) => dio.get('/api/devices'),
      decode: (body) => (body as List)
          .map((d) => PsDevice.fromJson(Map<String, dynamic>.from(d as Map)))
          .toList(),
    );
  }

  Future<void> rename(int id, String name) {
    return _client.send<void>(
      (dio) => dio.patch('/api/devices/$id', data: {'name': name}),
      decode: (_) {},
    );
  }

  /// Revoke a device server-side. Used by sign-out for this phone's own token,
  /// and by the account screen for any other.
  Future<void> revoke(int id) {
    return _client.send<void>(
      (dio) => dio.delete('/api/devices/$id'),
      decode: (_) {},
    );
  }

  /// Revokes *this* phone's pairing, then forgets the token locally.
  ///
  /// Which device is "this" one is settled by matching the stored token
  /// against the server's `token_prefix` — the first six characters, which is
  /// all the server keeps in the clear. That is deliberately not enough to
  /// authenticate with, and just enough to point at a row.
  ///
  /// A phone with no stored token has nothing to revoke, and no match means
  /// the pairing is already gone from the server's side. Both are successes:
  /// the goal is that no live token for this phone remains, and in both cases
  /// none does.
  Future<void> revokeThisDevice() async {
    final token = await _credentials.deviceToken(_client.origin);
    if (token == null || token.isEmpty) return;
    final prefix = token.length < 6 ? token : token.substring(0, 6);

    final mine = [
      for (final device in await list())
        if (!device.revoked && device.tokenPrefix == prefix) device,
    ];
    for (final device in mine) {
      await revoke(device.id);
    }
    await forgetLocalToken();
  }

  /// Forget this origin's token locally, without touching the server.
  Future<void> forgetLocalToken() =>
      _credentials.clearDeviceToken(_client.origin);
}

typedef DeviceNamer = Future<String> Function();

/// The platform's own name for the phone, e.g. `Max's iPhone`, so the device
/// list is recognisable without the user naming anything.
///
/// Bounded, because this sits on the critical path of signing in. A platform
/// channel that never answers would otherwise leave sign-in hanging with
/// nothing on screen to explain it and no error to report — the worst shape of
/// failure, and one that costs nothing to rule out. A device name is a nicety;
/// it never gets to be the reason a registration does not happen.
Future<String> defaultDeviceName({
  Duration timeout = const Duration(seconds: 2),
}) async {
  const fallback = 'PocketScribe app';
  try {
    return await _platformDeviceName().timeout(
      timeout,
      onTimeout: () => fallback,
    );
  } catch (_) {
    return fallback;
  }
}

Future<String> _platformDeviceName() async {
  final info = DeviceInfoPlugin();
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    final ios = await info.iosInfo;
    return ios.name.isNotEmpty ? ios.name : 'iPhone';
  }
  if (defaultTargetPlatform == TargetPlatform.android) {
    final android = await info.androidInfo;
    final label = [
      android.manufacturer,
      android.model,
    ].where((s) => s.isNotEmpty).join(' ');
    return label.isNotEmpty ? label : 'Android phone';
  }
  return 'PocketScribe app';
}

class _CreatedDevice {
  const _CreatedDevice({required this.id, required this.token});

  factory _CreatedDevice.fromJson(dynamic body) {
    final map = body is Map ? Map<String, dynamic>.from(body) : const {};
    final token = map['token'] as String?;
    if (token == null || token.isEmpty) {
      throw StateError('the server did not return a device token');
    }
    return _CreatedDevice(id: (map['id'] as num?)?.toInt() ?? 0, token: token);
  }

  final int id;
  final String token;

  /// Never let the token reach a log, a crash report or a debug print.
  @override
  String toString() => '_CreatedDevice(id: $id, token: <redacted>)';
}

class PsDevice {
  const PsDevice({
    required this.id,
    required this.name,
    this.tokenPrefix = '',
    this.revoked = false,
    this.lastSeenAt,
    this.recordingsIngested = 0,
  });

  factory PsDevice.fromJson(Map<String, dynamic> json) => PsDevice(
    id: (json['id'] as num?)?.toInt() ?? 0,
    name: json['name'] as String? ?? '',
    tokenPrefix: json['token_prefix'] as String? ?? '',
    revoked: json['revoked'] as bool? ?? false,
    lastSeenAt: DateTime.tryParse(json['last_seen_at'] as String? ?? ''),
    recordingsIngested: (json['recordings_ingested'] as num?)?.toInt() ?? 0,
  );

  final int id;
  final String name;

  /// The first few characters of the token, so the UI can name a pairing
  /// without holding the token itself.
  final String tokenPrefix;
  final bool revoked;
  final DateTime? lastSeenAt;
  final int recordingsIngested;
}
