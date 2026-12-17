import 'dio_client.dart';
import 'todos_api.dart';

/// How the library is filtered. The names match `/api/notes`'s `mode`
/// parameter exactly, so the segmented control does not need a translation
/// table that could drift out of step with the backend.
enum NoteFilter {
  all('all', 'All'),
  note('note', 'Notes'),
  meeting('meeting', 'Meetings');

  const NoteFilter(this.wire, this.label);

  final String wire;
  final String label;
}

/// How the server orders the list. `unreadFirst` is a stable sort on the
/// server's side — newest-first survives within each group — so the pill does
/// not scramble the order it was toggled on top of.
enum NoteSort {
  newest('newest'),
  unreadFirst('unread_first');

  const NoteSort(this.wire);

  final String wire;
}

/// The library's read side (`GET /api/notes`).
///
/// Filtering happens on the server rather than over a downloaded list. It has
/// the transcripts — search covers the spoken words and the to-do text, not
/// just the title the model wrote — and a phone that has only ever cached one
/// page cannot answer a query about a note it never saw.
class NotesApi {
  NotesApi(this._client);

  final PsApiClient _client;

  /// One note, in full.
  Future<NoteDetail> detail(int id) {
    return _client.send(
      (dio) => dio.get('/api/notes/$id'),
      decode: NoteDetail.fromJson,
    );
  }

  /// Marks a note read. Fire-and-forget from the caller's point of view: an
  /// unread dot that outlives one failed request is a much smaller problem
  /// than an error banner over a note somebody is trying to read.
  Future<void> markRead(int id) {
    return _client.send(
      (dio) => dio.post('/api/notes/$id/read'),
      decode: (_) {},
    );
  }

  /// Saves hand edits. Only the fields passed are changed.
  ///
  /// Requires connectivity: v1 does not queue note edits, and the caller is
  /// expected to say so rather than accept text it will drop.
  Future<NoteDetail> update(
    int id, {
    String? title,
    String? category,
    List<String>? tags,
    String? cleanedText,
    String? rawTranscript,
    String? summary,
    int? expectedRev,
  }) {
    return _client.send(
      (dio) => dio.patch(
        '/api/notes/$id',
        data: {
          if (title != null) 'title': title,
          if (category != null) 'category': category,
          if (tags != null) 'tags': tags,
          if (cleanedText != null) 'cleaned_text': cleanedText,
          if (rawTranscript != null) 'raw_transcript': rawTranscript,
          if (summary != null) 'summary': summary,
          if (expectedRev != null) 'expected_rev': expectedRev,
        },
      ),
      decode: NoteDetail.fromJson,
    );
  }

  /// Puts back the original transcript or the original AI summary.
  ///
  /// Only the requested side changes. To-dos stay as they are.
  Future<NoteDetail> restoreOriginal(
    int id, {
    required String target,
    int? expectedRev,
  }) {
    return _client.send(
      (dio) => dio.post(
        '/api/notes/$id/restore-original',
        data: {
          'target': target,
          if (expectedRev != null) 'expected_rev': expectedRev,
        },
      ),
      decode: NoteDetail.fromJson,
    );
  }

  Future<void> delete(int id) {
    return _client.send((dio) => dio.delete('/api/notes/$id'), decode: (_) {});
  }

  /// Rebuilds the summary, topics and note to-dos from the current transcript.
  ///
  /// The transcript itself is kept. The caller has to have said that out loud.
  Future<void> reprocess(int id) {
    return _client.send(
      (dio) => dio.post('/api/notes/$id/reprocess'),
      decode: (_) {},
    );
  }

  Future<List<NoteCard>> list({
    String? query,
    NoteFilter filter = NoteFilter.all,
    String? tag,
    bool hasOpenTodos = false,
    NoteSort sort = NoteSort.newest,
  }) {
    return _client.send(
      (dio) => dio.get(
        '/api/notes',
        queryParameters: {
          // Omitted rather than sent empty: `q=` is a search for the empty
          // string, which is not the same request as "no search".
          if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
          'mode': filter.wire,
          if (tag != null && tag.isNotEmpty) 'tag': tag,
          if (hasOpenTodos) 'has_open_todos': true,
          'sort': sort.wire,
        },
      ),
      decode: NoteCard.listFromJson,
    );
  }
}

/// One row in the library.
///
/// Every field is defaulted, because a card that fails to parse is a note the
/// user cannot see or open. A missing title is recoverable; an exception
/// during a list build is not.
class NoteCard {
  const NoteCard({
    required this.id,
    required this.uid,
    required this.title,
    required this.category,
    required this.tags,
    required this.mode,
    required this.date,
    required this.durationSeconds,
    required this.unread,
    required this.openTodoCount,
    required this.snippet,
    required this.enrichStatus,
  });

  factory NoteCard.fromJson(dynamic body) {
    final map = body is Map ? body : const {};
    return NoteCard(
      id: (map['id'] as num?)?.toInt() ?? 0,
      uid: map['uid'] as String? ?? '',
      title: map['title'] as String? ?? '',
      category: map['category'] as String? ?? '',
      tags: [
        for (final t in (map['tags'] as List? ?? const []))
          if (t is String && t.isNotEmpty) t,
      ],
      // Anything that is not explicitly a meeting is a quick note. The two are
      // told apart everywhere by this one field, and guessing "meeting" from a
      // malformed row would put a consent-gated label on something that never
      // went through the gate.
      mode: map['mode'] == 'meeting'
          ? RecordingKind.meeting
          : RecordingKind.quicknote,
      date: DateTime.tryParse(map['date'] as String? ?? '')?.toLocal(),
      durationSeconds: (map['duration_seconds'] as num?)?.toInt() ?? 0,
      // Absent reads as read. An unread dot that will not go away is worse
      // than a missing one: it makes the count permanently wrong.
      unread: map['unread'] as bool? ?? false,
      openTodoCount: (map['open_todo_count'] as num?)?.toInt() ?? 0,
      snippet: map['snippet'] as String? ?? '',
      enrichStatus: map['enrich_status'] as String? ?? 'ok',
    );
  }

  static List<NoteCard> listFromJson(dynamic body) => [
    for (final item in (body is List ? body : const []))
      NoteCard.fromJson(item),
  ];

  final int id;
  final String uid;
  final String title;
  final String category;
  final List<String> tags;
  final RecordingKind mode;

  /// Null when the server sent something unparseable. The card still renders;
  /// it just cannot say when.
  final DateTime? date;

  final int durationSeconds;
  final bool unread;
  final int openTodoCount;
  final String snippet;
  final String enrichStatus;

  /// What to show when the model produced no title — which happens for a
  /// meeting with no LLM configured, and for a note still being enriched.
  String get displayTitle => title.trim().isEmpty ? 'Untitled note' : title;
}

/// Quick note or meeting. Mirrors the backend's `Mode` and the outbox's
/// `RecordingMode`; kept separate from the drift enum so the API layer does
/// not depend on the database layer.
enum RecordingKind { quicknote, meeting }

/// One note in full (`GET /api/notes/{id}`), for the detail sheet (MA-14).
class NoteDetail {
  const NoteDetail({
    required this.id,
    required this.uid,
    required this.title,
    required this.category,
    required this.tags,
    required this.cleanedText,
    required this.rawTranscript,
    required this.summary,
    required this.topics,
    required this.openItems,
    required this.enrichStatus,
    required this.mode,
    required this.language,
    required this.durationSeconds,
    required this.date,
    required this.hasAudio,
    required this.edited,
    this.noteRev = 0,
    this.editedAt,
    this.canRestoreOriginalTranscript = false,
    this.canRestoreOriginalSummary = false,
    required this.todos,
  });

  factory NoteDetail.fromJson(dynamic body) {
    final map = body is Map ? body : const {};
    return NoteDetail(
      id: (map['id'] as num?)?.toInt() ?? 0,
      uid: map['uid'] as String? ?? '',
      title: map['title'] as String? ?? '',
      category: map['category'] as String? ?? '',
      tags: [
        for (final t in (map['tags'] as List? ?? const []))
          if (t is String && t.isNotEmpty) t,
      ],
      cleanedText: map['cleaned_text'] as String? ?? '',
      rawTranscript: map['raw_transcript'] as String? ?? '',
      summary: map['summary'] as String? ?? '',
      topics: [
        for (final t in (map['topics'] as List? ?? const []))
          NoteTopic.fromJson(t),
      ],
      openItems: [
        for (final o in (map['open'] as List? ?? const []))
          if (o is String && o.trim().isNotEmpty) o,
      ],
      enrichStatus: map['enrich_status'] as String? ?? 'ok',
      mode: map['mode'] == 'meeting'
          ? RecordingKind.meeting
          : RecordingKind.quicknote,
      language: map['language'] as String? ?? '',
      durationSeconds: (map['duration_s'] as num?)?.toInt() ?? 0,
      date: DateTime.tryParse(map['date'] as String? ?? '')?.toLocal(),
      hasAudio: map['has_audio'] as bool? ?? false,
      edited: map['edited'] as bool? ?? false,
      noteRev: (map['note_rev'] as num?)?.toInt() ?? 0,
      editedAt: DateTime.tryParse(map['edited_at'] as String? ?? '')?.toLocal(),
      canRestoreOriginalTranscript:
          map['can_restore_original_transcript'] as bool? ?? false,
      canRestoreOriginalSummary:
          map['can_restore_original_summary'] as bool? ?? false,
      todos: TodoItem.listFromJson(map['todos']),
    );
  }

  final int id;
  final String uid;
  final String title;
  final String category;
  final List<String> tags;

  /// The tidied body. Meetings keep their content as structured topics rather
  /// than a cleaned-up transcript, so this is usually empty for one.
  final String cleanedText;

  final String rawTranscript;
  final String summary;
  final List<NoteTopic> topics;

  /// Global, not per topic — the eval found nesting it cost real to-dos.
  final List<String> openItems;

  final String enrichStatus;
  final RecordingKind mode;
  final String language;
  final int durationSeconds;
  final DateTime? date;
  final bool hasAudio;

  /// Whether a human has edited this note.
  final bool edited;

  /// The recording's revision. Sent back as `expected_rev` so a save from
  /// another device is a conflict instead of a silent overwrite.
  final int noteRev;

  final DateTime? editedAt;

  final bool canRestoreOriginalTranscript;
  final bool canRestoreOriginalSummary;

  final List<TodoItem> todos;

  bool get isMeeting => mode == RecordingKind.meeting;

  /// Whether enrichment produced nothing usable.
  ///
  /// The transcript is unaffected in every one of these cases, which is the
  /// part worth saying: the recording is not lost, only its summary is missing.
  bool get enrichFailed => enrichStatus != 'ok' && enrichStatus.isNotEmpty;

  String get displayTitle => title.trim().isEmpty ? 'Untitled note' : title;

  int get openTodoCount => todos.where((t) => !t.isDone).length;
}

/// One subject discussed in a meeting: `{headline, discussion, decisions[]}`.
class NoteTopic {
  const NoteTopic({
    required this.headline,
    required this.discussion,
    required this.decisions,
  });

  factory NoteTopic.fromJson(dynamic body) {
    final map = body is Map ? body : const {};
    return NoteTopic(
      headline: map['headline'] as String? ?? '',
      discussion: map['discussion'] as String? ?? '',
      decisions: [
        for (final d in (map['decisions'] as List? ?? const []))
          if (d is String && d.trim().isNotEmpty) d,
      ],
    );
  }

  final String headline;
  final String discussion;

  /// What was actually settled. Kept separate from [discussion] because the
  /// enrichment prompt is explicit that "consider X" is not a decision, and
  /// merging the two would undo that distinction on screen.
  final List<String> decisions;
}
