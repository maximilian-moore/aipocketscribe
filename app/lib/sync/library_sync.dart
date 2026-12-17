import 'dart:async';

/// When the library is allowed to go and look (MA-20).
///
/// MA-08 and `SyncService` cover phone → server. This is the other direction,
/// and without it the app quietly goes stale: a note captured on the ESP32, or
/// a title edited in the dashboard, would never appear on the phone.
///
/// **Four triggers, and no others:**
///
/// 1. The app comes to the foreground — throttled, see [foregroundThrottle].
/// 2. Pull-to-refresh on Library or To-dos, which the screens already carry.
/// 3. An upload finishing and the note existing (`SyncService.onChanged`).
/// 4. Any local mutation, to pick up what the server did in response.
///
/// **There is deliberately no timer.** Polling while the app is idle is a
/// battery cost for a product where new content arrives every few hours at
/// most, and the one place a repeating timer is justified — a recording
/// uploaded and waiting on a note — already has one in `SyncService`, running
/// only while something is actually waiting.
///
/// This class is the policy and nothing else. Fetching, and reconciling the
/// cache, happen where the data already arrives: in the two controllers. That
/// keeps one request per refresh rather than a second, parallel one made only
/// to fill a cache.
class LibrarySync {
  LibrarySync({
    required this.refreshNotes,
    required this.refreshTodos,
    this.foregroundThrottle = const Duration(seconds: 30),
    this.mutationDebounce = const Duration(milliseconds: 1500),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final Future<void> Function() refreshNotes;

  /// Skipped when the to-do list has never been opened: it is a network round
  /// trip, and most sessions never look at that tab.
  final Future<void> Function() refreshTodos;

  final Duration foregroundThrottle;

  /// How long a burst of local edits settles before one refresh goes out.
  ///
  /// Ticking four to-dos in a row changes four notes' open counts, and each
  /// tick is a reason to refresh — but four refreshes for one sitting is a
  /// request per checkbox on somebody's mobile data.
  final Duration mutationDebounce;

  final DateTime Function() _now;

  DateTime? _lastForeground;
  Timer? _debounce;
  bool _disposed = false;

  /// Refresh now, whatever happened recently.
  ///
  /// For triggers 2, 3 and 4 — each one is a thing the user just did, or a
  /// thing that just happened to their data, so making them wait out a
  /// throttle would be making them wait for nothing.
  Future<void> refresh() async {
    if (_disposed) return;
    await refreshNotes();
    await refreshTodos();
  }

  /// Trigger 4, coalesced. Something local changed; the server may have
  /// changed more than was asked of it.
  void refreshAfterMutation() {
    if (_disposed) return;
    _debounce?.cancel();
    _debounce = Timer(mutationDebounce, () => refresh().ignore());
  }

  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    _debounce = null;
  }

  /// Trigger 1. Refreshes at most once every [foregroundThrottle].
  ///
  /// Returns whether it actually went. Coming back to an app is not by itself
  /// evidence that anything changed, and on Android a notification shade or a
  /// permission dialog produces a resume too — so an unthrottled version turns
  /// into a poll driven by how twitchy the user is.
  Future<bool> onForeground() async {
    final last = _lastForeground;
    final now = _now();
    if (last != null && now.difference(last) < foregroundThrottle) return false;
    _lastForeground = now;
    await refresh();
    return true;
  }
}
