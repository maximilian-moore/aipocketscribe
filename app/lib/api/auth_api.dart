import 'dio_client.dart';
import 'failures.dart';

/// Session auth against the same endpoints the browser dashboard uses.
///
/// A signed-in session is a cookie, and the cookie jar is per origin
/// (MA-ADR-09) — so switching servers ends the session rather than carrying it
/// somewhere it means nothing.
class AuthApi {
  AuthApi(this._client);

  final PsApiClient _client;

  Future<PsUser> login({required String email, required String password}) {
    return _client.send(
      (dio) => dio.post(
        '/api/login',
        data: {'email': email.trim(), 'password': password},
      ),
      decode: (body) => PsUser.fromJson(_userOf(body)),
    );
  }

  /// Registration is off by default on the backend (`ALLOW_REGISTRATION`),
  /// because the server belongs to whoever runs it. A 403 here is a
  /// configuration answer, not a wrong password, and the backend's `detail`
  /// says so — which is why the failure carries it through unchanged.
  Future<PsUser> register({required String email, required String password}) {
    return _client.send(
      (dio) => dio.post(
        '/api/register',
        data: {'email': email.trim(), 'password': password},
      ),
      decode: (body) => PsUser.fromJson(_userOf(body)),
    );
  }

  /// Who the cookie belongs to, or an [UnauthorizedFailure] if it is spent.
  /// This is what makes "force-quit and reopen, still signed in" work.
  Future<PsUser> session() {
    return _client.send(
      (dio) => dio.get('/api/session'),
      decode: (body) => PsUser.fromJson(_userOf(body)),
    );
  }

  /// `POST /api/account/password`. A wrong current password is 403 and a
  /// policy failure is 400; both arrive as [ApiFailure] with the server's
  /// `detail`. The response refreshes this session's cookie, so the phone
  /// stays signed in.
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) {
    return _client.send<void>(
      (dio) => dio.post(
        '/api/account/password',
        data: {
          'current_password': currentPassword,
          'new_password': newPassword,
        },
      ),
      decode: (_) {},
    );
  }

  Future<void> logout() async {
    // Best effort: the local session is being torn down either way, and a
    // server that cannot be reached must not be able to trap somebody signed
    // in on a phone they are trying to hand over.
    try {
      await _client.send<void>(
        (dio) => dio.post('/api/logout'),
        decode: (_) {},
      );
    } finally {
      await _client.clearSession();
    }
  }

  /// Pull the user out of a response, refusing a 2xx that does not carry one.
  ///
  /// Without the check, a malformed-but-successful response decodes to
  /// `id: 0, email: ''` and the app reports itself signed in as nobody — a
  /// worse outcome than a plain error, because every screen after this assumes
  /// there is an account.
  static Map<String, dynamic> _userOf(dynamic body) {
    final Map<String, dynamic> user;
    if (body is Map && body['user'] is Map) {
      user = Map<String, dynamic>.from(body['user'] as Map);
    } else if (body is Map) {
      user = Map<String, dynamic>.from(body);
    } else {
      user = const {};
    }
    final id = (user['id'] as num?)?.toInt() ?? 0;
    final email = user['email'] as String? ?? '';
    if (id == 0 || email.isEmpty) {
      throw const ServerFailure(
        'The server answered, but not with an account. Check it is a '
        'PocketScribe server.',
      );
    }
    return user;
  }
}

class PsUser {
  const PsUser({
    required this.id,
    required this.email,
    this.displayName = '',
    this.isAdmin = false,
  });

  factory PsUser.fromJson(Map<String, dynamic> json) => PsUser(
    id: (json['id'] as num?)?.toInt() ?? 0,
    email: json['email'] as String? ?? '',
    displayName: json['display_name'] as String? ?? '',
    isAdmin: json['is_admin'] as bool? ?? false,
  );

  final int id;
  final String email;
  final String displayName;
  final bool isAdmin;

  /// What the avatar shows.
  String get initials {
    final source = displayName.trim().isNotEmpty ? displayName.trim() : email;
    final parts = source.split(RegExp(r'[\s@._-]+')).where((p) => p.isNotEmpty);
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts.first.substring(0, 1) + parts.elementAt(1).substring(0, 1))
        .toUpperCase();
  }
}
