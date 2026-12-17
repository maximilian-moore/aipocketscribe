import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../api/failures.dart';
import '../../api/notes_api.dart';
import '../../db/daos/library_cache_dao.dart';
import '../../db/daos/recordings_dao.dart';
import '../../sync/library_cache.dart';
import '../../db/database.dart';
import '../../db/tables.dart';

/// What the library is showing right now.
class LibraryState {
  const LibraryState({
    this.notes = const [],
    this.pending = const [],
    this.loading = false,
    this.error,
    this.query = '',
    this.filter = NoteFilter.all,
    this.unreadFirst = false,
    this.hasOpenTodos = false,
    this.tag,
    this.loaded = false,
    this.knownTags = const [],
  });

  final List<NoteCard> notes;

  /// Recordings the server has not confirmed yet, newest first. These are read
  /// from the outbox, not the network, which is why they are still here in
  /// airplane mode.
  final List<LocalRecording> pending;

  final bool loading;
  final Object? error;
  final String query;
  final NoteFilter filter;
  final bool unreadFirst;
  final bool hasOpenTodos;
  final String? tag;

  /// Every tag seen in an unfiltered answer, sorted.
  ///
  /// Not derived from [notes]: the server filters, so once a tag is active the
  /// response contains only notes carrying it, and pills built from that list
  /// collapse to the single pill already selected — leaving no way to switch
  /// tags, only to clear and start again.
  final List<String> knownTags;

  /// Whether a list has ever come back. Distinguishes "no notes" from "we have
  /// not asked yet" — the empty state is a real answer and must not flash up
  /// during the first load.
  final bool loaded;

  int get noteCount =>
      notes.where((n) => n.mode == RecordingKind.quicknote).length;
  int get meetingCount =>
      notes.where((n) => n.mode == RecordingKind.meeting).length;

  /// Whether any filter is narrowing the list. An empty result with a filter on
  /// means "nothing matched"; without one it means the account is empty. They
  /// are different screens and the difference matters on day one.
  bool get filtered =>
      query.trim().isNotEmpty ||
      filter != NoteFilter.all ||
      hasOpenTodos ||
      (tag != null && tag!.isNotEmpty);

  bool get isEmpty => notes.isEmpty && pending.isEmpty;

  /// How many recordings are still on their way up.
  ///
  /// A failed row is still shown in the list — the audio is on the phone and a
  /// recording that vanishes looks lost — but counting it as "queued" would
  /// claim the phone is about to send something it has given up on.
  int get queuedCount => pending
      .where((r) => r.state != RecordingState.failed && !r.state.isDeletion)
      .length;

  LibraryState copyWith({
    List<NoteCard>? notes,
    List<LocalRecording>? pending,
    bool? loading,
    Object? error,
    bool clearError = false,
    String? query,
    NoteFilter? filter,
    bool? unreadFirst,
    bool? hasOpenTodos,
    String? tag,
    bool clearTag = false,
    bool? loaded,
    List<String>? knownTags,
  }) {
    return LibraryState(
      notes: notes ?? this.notes,
      pending: pending ?? this.pending,
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
      query: query ?? this.query,
      filter: filter ?? this.filter,
      unreadFirst: unreadFirst ?? this.unreadFirst,
      hasOpenTodos: hasOpenTodos ?? this.hasOpenTodos,
      tag: clearTag ? null : (tag ?? this.tag),
      loaded: loaded ?? this.loaded,
      knownTags: knownTags ?? this.knownTags,
    );
  }
}

/// Outcome of an optimistic note deletion ([LibraryController.deleteNote]).
sealed class DeleteNoteResult {
  const DeleteNoteResult();
}

/// The server confirmed the delete or returned 404 (already deleted).
final class DeleteNoteSucceeded extends DeleteNoteResult {
  const DeleteNoteSucceeded();
}

/// Ignored because the controller was already disposed or this note is already
/// being deleted; caller must not evict audio or schedule a refresh.
final class DeleteNoteSkipped extends DeleteNoteResult {
  const DeleteNoteSkipped();
}

/// The server or network rejected the delete and the note was restored.
final class DeleteNoteFailed extends DeleteNoteResult {
  const DeleteNoteFailed(this.message);

  final String message;
}

/// Drives the library screen (MA-13).
///
/// Two sources, deliberately not merged into one list model. The server owns
/// notes; the outbox owns what has not reached it yet. Trying to reconcile them
/// into a single table would mean writing a placeholder note row for every
/// recording and then reversing it — and the outbox is the one store where a
/// wrong row costs audio.
class LibraryController extends ValueNotifier<LibraryState> {
  LibraryController({
    required this.api,
    required this.outbox,
    this.cache,
    this.deletionAccount,
    this.debounce = const Duration(milliseconds: 300),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now,
       super(const LibraryState());

  final NotesApi api;
  final LocalRecordingsDao outbox;

  /// The offline copy (MA-20). Optional so a test that only cares about
  /// filtering does not need a database with cache tables in it.
  final LibraryCacheDao? cache;
  final String? deletionAccount;

  final DateTime Function() _now;

  /// How long typing settles before a request goes out. Every keystroke
  /// searching every transcript this account owns is a query per character on
  /// a phone keyboard.
  final Duration debounce;

  Timer? _debounceTimer;
  StreamSubscription<List<LocalRecording>>? _outboxSub;
  bool _disposed = false;

  /// Guards against an older response overwriting a newer one. Two searches in
  /// flight can land in either order, and the slower one is not the answer to
  /// what is currently typed.
  int _generation = 0;

  /// Note IDs currently being deleted on the server. Filtered out of any
  /// refresh response that lands while the DELETE is still in flight so a
  /// concurrent list fetch cannot resurrect a note the user just deleted.
  final Set<int> _deletingIds = <int>{};

  void start() {
    _outboxSub = outbox.watchAll().listen((rows) {
      if (_disposed) return;
      value = value.copyWith(pending: _pendingFrom(rows));
    });
    // The cache first, then the network. On a launch with no route to the
    // server this is the difference between the library the user had and an
    // empty screen — and on a launch with one it costs a database read that
    // finishes long before the request does.
    unawaited(loadCache().then((_) => refresh()));
  }

  /// Fill the list from the offline copy, without touching the network.
  ///
  /// Only ever *adds* what is already known. A cache read that arrived after a
  /// fresh network answer would replace new rows with old ones, so a list that
  /// has already loaded is left alone.
  Future<void> loadCache() async {
    final store = cache;
    if (store == null || value.loaded) return;
    try {
      final rows = await store.notes();
      if (_disposed || value.loaded || rows.isEmpty) return;
      final notes = [for (final row in rows) rowToNote(row)];
      value = value.copyWith(notes: notes, knownTags: _tagsIn(notes));
    } catch (_) {
      // A cache that cannot be read is not a reason to show nothing; the
      // network answer is still on its way.
    }
  }

  /// Rows worth showing as pending: everything the server has not confirmed.
  ///
  /// `done` is excluded because the note itself is now in the list — showing
  /// both would double every recording for as long as the row lingers.
  /// `failed` is kept: the audio is still on the phone, and a recording that
  /// silently disappears from the library is indistinguishable from one that
  /// was lost.
  List<LocalRecording> _pendingFrom(List<LocalRecording> rows) {
    final out = [
      for (final r in rows)
        if (r.state != RecordingState.done &&
            r.state != RecordingState.deleted &&
            (r.state != RecordingState.deleting ||
                r.deletionAccount == deletionAccount))
          r,
    ];
    out.sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return out;
  }

  void search(String query) {
    value = value.copyWith(query: query);
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounce, () => unawaited(refresh()));
  }

  void setFilter(NoteFilter filter) {
    if (filter == value.filter) return;
    value = value.copyWith(filter: filter);
    unawaited(refresh());
  }

  void toggleUnreadFirst() {
    value = value.copyWith(unreadFirst: !value.unreadFirst);
    unawaited(refresh());
  }

  void toggleOpenTodos() {
    value = value.copyWith(hasOpenTodos: !value.hasOpenTodos);
    unawaited(refresh());
  }

  /// Toggles a tag pill. Tapping the active one clears it, which is the only
  /// way back out of a tag filter given the pill row has no "clear" affordance.
  void setTag(String? tag) {
    final next = (tag == null || tag == value.tag) ? null : tag;
    value = value.copyWith(tag: next, clearTag: next == null);
    unawaited(refresh());
  }

  Future<void> _writeCache(List<NoteCard> notes) async {
    final store = cache;
    if (store == null) return;
    try {
      final syncedAt = _now();
      await store.replaceNotes([
        for (final note in notes) noteToRow(note, syncedAt: syncedAt),
      ]);
    } catch (_) {
      // The list on screen is right either way. A cache write that failed
      // costs the *next* offline launch, and saying so now would be a message
      // about nothing the user can act on.
    }
  }

  static List<String> _tagsIn(List<NoteCard> notes) {
    final tags = <String>{for (final n in notes) ...n.tags}.toList()..sort();
    return tags;
  }

  /// Removes [noteId] from the list immediately (optimistic delete), then
  /// syncs the deletion to the server in the background.
  ///
  /// - Returns [DeleteNoteSucceeded] when the server confirms deletion OR
  ///   returns `404` (already deleted).
  /// - Returns [DeleteNoteSkipped] if the controller is already disposed or
  ///   [noteId] is already being deleted.
  /// - On any real server/network failure, restores the note to its previous
  ///   position in the list (and offline cache, if not disposed) and returns
  ///   [DeleteNoteFailed] with a clear human-readable error message.
  Future<DeleteNoteResult> deleteNote(int noteId) async {
    if (_disposed || _deletingIds.contains(noteId)) {
      return const DeleteNoteSkipped();
    }
    _deletingIds.add(noteId);
    // Invalidate any refresh already in flight so a pre-delete list response
    // cannot resurrect this note once it lands.
    _generation++;

    final current = value.notes;
    final index = current.indexWhere((n) => n.id == noteId);
    final removed = index >= 0 ? current[index] : null;
    if (removed != null) {
      final remaining = [
        for (final n in current)
          if (n.id != noteId) n,
      ];
      value = value.copyWith(notes: remaining, loading: false);
    } else if (value.loading) {
      value = value.copyWith(loading: false);
    }

    try {
      await api.delete(noteId);
      _deletingIds.remove(noteId);
      _generation++;
      await _deleteFromCache(noteId);
      return const DeleteNoteSucceeded();
    } on ServerFailure catch (e) {
      _deletingIds.remove(noteId);
      if (e.status == 404) {
        // Already deleted on the server — keep it gone.
        _generation++;
        await _deleteFromCache(noteId);
        return const DeleteNoteSucceeded();
      }
      _restoreDeletedNote(removed, index);
      return DeleteNoteFailed(e.message);
    } catch (e) {
      _deletingIds.remove(noteId);
      _restoreDeletedNote(removed, index);
      return DeleteNoteFailed(
        e is ApiFailure ? e.message : 'Something went wrong.',
      );
    }
  }

  Future<void> _deleteFromCache(int noteId) async {
    final store = cache;
    if (_disposed || store == null) return;
    try {
      await store.deleteNote(noteId);
    } catch (_) {
      // Cache failures must not mask a confirmed server deletion.
    }
  }

  void _restoreDeletedNote(NoteCard? removed, int previousIndex) {
    // Restore in memory only; never write back to the Drift cache here so a
    // failed DELETE racing sign-out's database wipe can never leak a previous
    // account's note into the freshly cleared cache.
    if (_disposed || removed == null) return;
    final list = [...value.notes];
    if (!list.any((n) => n.id == removed.id)) {
      final insertAt = previousIndex.clamp(0, list.length);
      list.insert(insertAt, removed);
      value = value.copyWith(notes: list);
    }
  }

  Future<void> refresh() async {
    final generation = ++_generation;
    value = value.copyWith(loading: true, clearError: true);
    try {
      final rawNotes = await api.list(
        query: value.query,
        filter: value.filter,
        tag: value.tag,
        hasOpenTodos: value.hasOpenTodos,
        sort: value.unreadFirst ? NoteSort.unreadFirst : NoteSort.newest,
      );
      if (_disposed || generation != _generation) return;
      final notes = _deletingIds.isEmpty
          ? rawNotes
          : [
              for (final n in rawNotes)
                if (!_deletingIds.contains(n.id)) n,
            ];
      value = value.copyWith(
        notes: notes,
        loading: false,
        loaded: true,
        // Refreshed only from an answer that was not narrowed by a tag. A
        // tag-filtered response is not a census of what tags exist.
        knownTags: value.tag == null ? _tagsIn(notes) : null,
      );
      // Only an unnarrowed answer may be written to the cache. A filtered one
      // is not a census of the account, and reconciling against it would
      // delete every note that did not happen to match the search box.
      if (!value.filtered) unawaited(_writeCache(notes));
    } catch (e) {
      if (_disposed || generation != _generation) return;
      // The notes already on screen are kept. A failed refresh is a stale
      // list, not an empty one, and blanking it turns a dropped connection
      // into what looks like deleted data.
      value = value.copyWith(loading: false, error: e, loaded: true);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _debounceTimer?.cancel();
    unawaited(_outboxSub?.cancel() ?? Future<void>.value());
    super.dispose();
  }
}
