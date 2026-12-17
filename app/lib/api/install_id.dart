import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

/// This installation's name for itself on `/ingest`.
///
/// `POST /ingest` takes a `device_id` form field alongside the pairing token.
/// The token is what says *whose* account a recording lands in — the phone
/// never gets to claim that — so this is only an identity for the hardware:
/// the server stamps it onto each `Recording` and onto the `Device` row, which
/// is what lets the account screen say how many recordings a given pairing has
/// sent. Two phones on one account with the same string would be reported as
/// one.
///
/// Preferences rather than the keystore, deliberately. It is not a secret and
/// carries no authority; putting it beside the device token would only widen
/// what a keystore failure can take down. It does need to be **stable**,
/// though — a fresh id on every launch would scatter one phone's uploads
/// across a new identity each time — which is why it is written once and read
/// back forever after.
const _installIdKey = 'ps_install_id';

Future<String> installId({Random? random}) async {
  final prefs = await SharedPreferences.getInstance();
  final existing = prefs.getString(_installIdKey);
  if (existing != null && existing.isNotEmpty) return existing;
  final fresh = newInstallId(random: random);
  await prefs.setString(_installIdKey, fresh);
  return fresh;
}

/// Time plus randomness, the same shape as a recording uid. It only has to be
/// unique among the phones on one account, and it is never looked up without
/// that account alongside it.
String newInstallId({Random? random, DateTime? now}) {
  final stamp = (now ?? DateTime.now()).toUtc().microsecondsSinceEpoch;
  final rand = (random ?? Random.secure()).nextInt(1 << 32);
  return 'phone-${stamp.toRadixString(36)}${rand.toRadixString(36)}';
}
