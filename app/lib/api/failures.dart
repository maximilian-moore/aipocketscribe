/// Typed failures, so the UI can tell apart the things users confuse.
///
/// The distinction that matters most is between [UnreachableFailure] and
/// [UnauthorizedFailure]. "I can't reach that server" and "that password is
/// wrong" are completely different problems with completely different fixes,
/// and a single generic "sign-in failed" costs somebody an evening of retyping
/// a password that was right all along. Every one of these carries a message
/// written for a person, because these strings are what the screen shows.
library;

sealed class ApiFailure implements Exception {
  const ApiFailure(this.message);

  /// Shown to the user as-is. No status codes, no stack traces, no host paths.
  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// The server did not answer at all — wrong address, wrong network, or it is
/// not running. Never reported as a credentials problem.
class UnreachableFailure extends ApiFailure {
  const UnreachableFailure([
    super.message =
        'Cannot reach that server. Check the address, and that you '
        'are on the same network as it.',
  ]);
}

/// Reached it, but the connection broke. Distinct from unreachable because the
/// fix is different: wait and retry rather than check the address.
class NetworkFailure extends ApiFailure {
  const NetworkFailure([
    super.message = 'The connection dropped. Try again in a moment.',
  ]);
}

/// The credentials were rejected, or the session expired.
class UnauthorizedFailure extends ApiFailure {
  const UnauthorizedFailure([super.message = 'Wrong email or password.']);
}

/// The note changed on another device. [current] is that device's copy when
/// the server sent one, so the screen can offer to keep or reload it.
class ConflictFailure extends ApiFailure {
  const ConflictFailure(
    this.current, [
    super.message = 'This note was updated on another device.',
  ]);

  final Map<String, dynamic>? current;
}

/// The server answered with an error of its own. [message] is the backend's
/// `detail` when it sent one — those strings are written for users.
class ServerFailure extends ApiFailure {
  const ServerFailure([
    super.message = 'The server had a problem handling that.',
  ]) : status = null;

  const ServerFailure.withStatus(this.status, String message) : super(message);

  final int? status;
}

/// The server's TLS certificate is not one we have accepted.
///
/// Carries the fingerprint so the UI can show it and ask. Self-hosters commonly
/// run a self-signed or private-CA certificate, and the honest answer is to
/// show what they would be trusting — the way SSH does — rather than either
/// refusing outright or accepting anything.
class CertificateFailure extends ApiFailure {
  const CertificateFailure({
    required this.origin,
    required this.fingerprint,
    required this.isChange,
  }) : super(
         isChange
             ? 'This server\'s security certificate has changed. That can mean '
                   'the server was reinstalled — or that something is '
                   'impersonating it. Nothing has been sent.'
             : 'This server uses a certificate no one has vouched for. Check '
                   'the fingerprint below matches your server before trusting '
                   'it.',
       );

  final String origin;

  /// SHA-256 of the certificate, uppercase hex in colon-separated pairs.
  final String fingerprint;

  /// True when a *different* certificate was previously accepted for this
  /// origin. That is not a prompt, it is a refusal: re-asking would train the
  /// user to click through the one case that actually matters.
  final bool isChange;
}

/// The phone registered, but its token could not be stored.
///
/// Distinct from every other failure here because the server is fine and
/// retrying will not help: something on this device refused to keep a secret.
/// Saying so beats "something went wrong", which invites exactly the retry
/// that mints another orphaned device — the token is issued once, so a device
/// whose token was lost can never be used and is revoked immediately.
class DeviceStorageFailure extends ApiFailure {
  const DeviceStorageFailure(this.cause)
    : super(
        'This phone could not store its access key securely, so it has not '
        'been paired. Check that a screen lock is set up on the device.',
      );

  final Object cause;
}
