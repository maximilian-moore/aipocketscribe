import 'package:pocketscribe/api/notes_api.dart';

/// Base for the library's test doubles.
///
/// One place, so adding a method to [NotesApi] does not mean editing four
/// fakes — and so a fake never quietly answers a call the test did not mean to
/// allow. Everything here throws until a subclass overrides it: a double that
/// returns a plausible default for a method nobody thought about is how a test
/// ends up asserting on behaviour that never ran.
class FakeNotesApiBase implements NotesApi {
  @override
  Future<List<NoteCard>> list({
    String? query,
    NoteFilter filter = NoteFilter.all,
    String? tag,
    bool hasOpenTodos = false,
    NoteSort sort = NoteSort.newest,
  }) => throw UnimplementedError('list');

  @override
  Future<NoteDetail> detail(int id) => throw UnimplementedError('detail');

  @override
  Future<void> markRead(int id) => throw UnimplementedError('markRead');

  @override
  Future<NoteDetail> update(
    int id, {
    String? title,
    String? category,
    List<String>? tags,
    String? cleanedText,
    String? rawTranscript,
    String? summary,
    int? expectedRev,
  }) => throw UnimplementedError('update');

  @override
  Future<NoteDetail> restoreOriginal(
    int id, {
    required String target,
    int? expectedRev,
  }) => throw UnimplementedError('restoreOriginal');

  @override
  Future<void> delete(int id) => throw UnimplementedError('delete');

  @override
  Future<void> reprocess(int id) => throw UnimplementedError('reprocess');
}
