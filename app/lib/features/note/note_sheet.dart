import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/audio_api.dart';
import '../../api/failures.dart';
import '../../api/notes_api.dart';
import '../../db/daos/library_cache_dao.dart';
import '../../audio/playback.dart';
import '../../sync/library_cache.dart';
import '../../theme/buttons.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import 'audio_player.dart';

/// The note detail sheet (design brief §5.3, MA-14).
///
/// Two things it must never do. It must not show a **silently degraded**
/// summary: a meeting whose enrichment failed says so, gives the real reason,
/// and points out that the transcript is complete and unaffected — because it
/// is, and that is the part worth knowing. And it must not let a draft
/// transcript pass for a final one, for the same reason the recording screen
/// must not.
class NoteSheet extends StatefulWidget {
  const NoteSheet({
    super.key,
    required this.note,
    required this.api,
    this.cache,
    this.audio,
    this.newPlayer,
    this.onChanged,
    this.onDeleted,
    this.onOptimisticDelete,
  });

  final NoteDetail note;
  final NotesApi api;

  /// Where an unsaved edit is kept when the server cannot be reached.
  final LibraryCacheDao? cache;

  /// Downloads the recording's audio, for playback (MA-21). Null hides the
  /// player, which is what a note whose audio the server no longer has should
  /// show rather than a control that can only fail.
  final AudioApi? audio;

  /// Builds the player. A function rather than an instance so each sheet owns
  /// one and disposes it, and so a widget test can hand over a fake.
  final AudioPlayback Function()? newPlayer;

  /// Called after a successful edit or re-run, so the library can refresh.
  final VoidCallback? onChanged;
  final VoidCallback? onDeleted;

  /// When provided, confirmed deletion closes the sheet immediately and hands
  /// optimistic removal + background server sync to the caller (BUG-005).
  final VoidCallback? onOptimisticDelete;

  @override
  State<NoteSheet> createState() => _NoteSheetState();
}

enum _Segment { summary, transcript, todos }

enum _EditTab { details, summary, transcript }

class _NoteSheetState extends State<NoteSheet> with WidgetsBindingObserver {
  late NoteDetail _note = widget.note;
  _Segment _segment = _Segment.summary;
  _EditTab _editTab = _EditTab.details;
  bool _editing = false;
  bool _saving = false;
  bool _draftSaved = false;
  bool _deleted = false;
  String? _editError;
  late int _baseRev = _note.noteRev;
  Timer? _draftTimer;

  late final TextEditingController _title = TextEditingController(
    text: _note.title,
  );
  late final TextEditingController _category = TextEditingController(
    text: _note.category,
  );
  late final TextEditingController _summary = TextEditingController(
    text: _note.summary,
  );
  late final TextEditingController _cleaned = TextEditingController(
    text: _note.cleanedText,
  );
  late final TextEditingController _transcript = TextEditingController(
    text: _note.rawTranscript,
  );
  late List<String> _tags = [..._note.tags];

  /// The audio control, or nothing.
  ///
  /// Built once and held rather than rebuilt per frame: a new
  /// [RecordingPlayer] every build would construct a new player, lose the
  /// position, and leak the one before it.
  late final RecordingPlayer? _player = _buildPlayer();

  RecordingPlayer? _buildPlayer() {
    final audio = widget.audio;
    final newPlayer = widget.newPlayer;
    if (audio == null || newPlayer == null || !_note.hasAudio) return null;
    return RecordingPlayer(
      source: () => audio.download(_note.uid),
      player: newPlayer(),
      totalDuration: Duration(seconds: _note.durationSeconds),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadDraft());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _draftTimer?.cancel();
    _title.dispose();
    _category.dispose();
    _summary.dispose();
    _cleaned.dispose();
    _transcript.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      if (_editing && _dirty) unawaited(_persistDraft());
    }
  }

  bool get _dirty =>
      _title.text != _note.title ||
      _category.text != _note.category ||
      !_sameList(_tags, _note.tags) ||
      _summary.text != _note.summary ||
      _cleaned.text != _note.cleanedText ||
      _transcript.text != _note.rawTranscript;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_editing || !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || !mounted) return;
        final navigator = Navigator.of(context);
        final discard = await _confirmDiscard();
        if (!discard || !mounted) return;
        await _deleteDraft();
        if (!mounted) return;
        navigator.pop();
      },
      child: DraggableScrollableSheet(
        initialChildSize: 0.92,
        minChildSize: 0.5,
        maxChildSize: 0.96,
        expand: false,
        builder: (context, scroll) => Container(
          decoration: const BoxDecoration(
            color: PsColors.paper,
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          ),
          child: Column(
            children: [
              _pinnedHeader(),
              const Divider(height: 1, thickness: 1, color: PsColors.line),
              Expanded(
                child: ListView(
                  controller: scroll,
                  padding: EdgeInsets.fromLTRB(
                    20,
                    12,
                    20,
                    28 + MediaQuery.viewInsetsOf(context).bottom,
                  ),
                  children: [
                    _scrollPreface(),
                    const SizedBox(height: 14),
                    if (_draftSaved) ...[
                      _offlineBanner(),
                      const SizedBox(height: 12),
                    ],
                    // Above the segments, because it is about the whole note
                    // rather than one view of it — and because listening is how
                    // you check that what follows is a transcript of anything.
                    if (_player != null && !_editing) _player,
                    if (_editing) ...[
                      _editTabs(),
                      const SizedBox(height: 16),
                      ..._editFields(),
                    ] else ...[
                      _segments(),
                      const SizedBox(height: 16),
                      ..._segmentBody(),
                    ],
                    const SizedBox(height: 24),
                    _actions(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pinnedHeader() {
    return Column(
      children: [
        const _Grabber(),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 4, 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _editing
                    ? Text(
                        'Edit note',
                        key: const Key('note.editTitle'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: PsType.heading(22),
                      )
                    : Text(
                        _note.displayTitle,
                        key: const Key('note.title'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: PsType.heading(24),
                      ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: _Chip(label: _note.isMeeting ? 'meeting' : 'note'),
              ),
              IconButton(
                key: const Key('note.close'),
                tooltip: 'Close note',
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.close),
                style: IconButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  tapTargetSize: MaterialTapTargetSize.padded,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _scrollPreface() {
    if (_editing) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_editError != null) ...[
            Text(
              _editError!,
              key: const Key('note.editError'),
              style: PsType.body(color: PsColors.danger),
            ),
            const SizedBox(height: 10),
          ],
          if (_deleted) ...[
            TextButton(
              key: const Key('note.copyMine'),
              onPressed: _copyMine,
              child: Text(
                'Copy my text',
                style: PsType.body(color: PsColors.accent),
              ),
            ),
            const SizedBox(height: 8),
          ],
          Row(
            children: [
              PsPrimaryButton(
                key: const Key('note.save'),
                label: _saving ? 'Saving…' : 'Save',
                onPressed: _saving ? null : _save,
              ),
              const SizedBox(width: 10),
              PsGhostButton(
                key: const Key('note.cancelEdit'),
                label: 'Cancel',
                onPressed: _saving ? null : _cancelEdit,
              ),
            ],
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _metaLine(_note),
          key: const Key('note.meta'),
          style: PsType.mono(size: 12, color: PsColors.muted),
        ),
        if (_note.tags.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [for (final tag in _note.tags) _Chip(label: tag)],
          ),
        ],
      ],
    );
  }

  Widget _segments() {
    final labels = {
      _Segment.summary: 'Summary',
      _Segment.transcript: 'Transcript',
      _Segment.todos:
          'To-dos${_note.todos.isEmpty ? '' : ' ${_note.todos.length}'}',
    };
    return Container(
      decoration: BoxDecoration(
        color: PsColors.line2,
        borderRadius: BorderRadius.circular(PsRadii.input),
      ),
      padding: const EdgeInsets.all(3),
      child: Row(
        children: [
          for (final segment in _Segment.values)
            Expanded(
              child: GestureDetector(
                key: Key('note.segment.${segment.name}'),
                onTap: () => setState(() => _segment = segment),
                child: Semantics(
                  button: true,
                  selected: segment == _segment,
                  child: Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    decoration: BoxDecoration(
                      color: segment == _segment
                          ? PsColors.card
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(9),
                      boxShadow: segment == _segment ? PsShadows.card : null,
                    ),
                    child: Text(
                      labels[segment]!,
                      style: PsType.sans(
                        size: 13,
                        weight: segment == _segment
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: segment == _segment
                            ? PsColors.ink
                            : PsColors.muted,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _segmentBody() => switch (_segment) {
    _Segment.summary => _summaryView(),
    _Segment.transcript => _transcriptView(),
    _Segment.todos => _todos(),
  };

  List<Widget> _summaryView() {
    if (_note.enrichFailed) {
      return [_EnrichmentFailed(note: _note, onRerun: _rerun)];
    }

    return [
      if (_note.summary.isNotEmpty) ...[
        Text(
          _note.summary,
          key: const Key('note.summary'),
          style: PsType.body(),
        ),
        const SizedBox(height: 18),
      ],
      // Meeting-only. A quick note has no topics and no open items, and
      // rendering empty sections for them would suggest the model failed to
      // fill in something it was never asked for.
      if (_note.isMeeting) ...[
        if (_note.topics.isNotEmpty) ...[
          const _SectionHeading(
            key: Key('note.topicsHeading'),
            label: 'topics',
          ),
          for (final topic in _note.topics) _TopicCard(topic: topic),
          const SizedBox(height: 8),
        ],
        if (_note.openItems.isNotEmpty) ...[
          const _SectionHeading(
            key: Key('note.openHeading'),
            label: 'open items',
          ),
          for (final item in _note.openItems)
            _Bullet(key: const Key('note.openItem'), text: item),
        ],
      ] else if (_note.cleanedText.isNotEmpty)
        Text(
          _note.cleanedText,
          key: const Key('note.cleanedText'),
          style: PsType.body(),
        ),
      if (_note.canRestoreOriginalSummary) _restoreButton('summary'),
    ];
  }

  List<Widget> _transcriptView() {
    return [
      const _SectionHeading(label: 'final transcript'),
      // No draft is kept once the note exists: the server discards it the
      // moment the real transcript lands, precisely so the two can never be
      // confused here. A note therefore only ever shows the final text, and
      // the label says which it is rather than leaving it to be assumed.
      Container(
        key: const Key('note.finalTranscript'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: PsColors.card,
          borderRadius: BorderRadius.circular(PsRadii.card),
          border: Border.all(color: PsColors.line),
        ),
        child: Text(
          _note.rawTranscript.isEmpty
              ? 'No transcript was produced for this recording.'
              : _note.rawTranscript,
          style: PsType.body(),
        ),
      ),
      const SizedBox(height: 10),
      Text(
        'large-v3 · the accurate pass, not the live draft',
        key: const Key('note.transcriptProvenance'),
        style: PsType.mono(size: 11, color: PsColors.muted),
      ),
      if (_note.canRestoreOriginalTranscript) _restoreButton('transcript'),
    ];
  }

  Widget _restoreButton(String target) {
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton(
        key: Key('note.restore.$target'),
        onPressed: () => _restore(target),
        child: Text(
          'Restore original',
          style: PsType.body(color: PsColors.muted),
        ),
      ),
    );
  }

  Widget _editTabs() {
    const labels = {
      _EditTab.details: 'Details',
      _EditTab.summary: 'Summary',
      _EditTab.transcript: 'Transcript',
    };
    return Container(
      decoration: BoxDecoration(
        color: PsColors.line2,
        borderRadius: BorderRadius.circular(PsRadii.input),
      ),
      padding: const EdgeInsets.all(3),
      child: Row(
        children: [
          for (final tab in _EditTab.values)
            Expanded(
              child: GestureDetector(
                key: Key('note.editTab.${tab.name}'),
                onTap: () => setState(() => _editTab = tab),
                child: Semantics(
                  button: true,
                  selected: tab == _editTab,
                  child: Container(
                    alignment: Alignment.center,
                    height: 48,
                    decoration: BoxDecoration(
                      color: tab == _editTab
                          ? PsColors.card
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Text(
                      labels[tab]!,
                      style: PsType.sans(
                        size: 13,
                        weight: tab == _editTab
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _editFields() => switch (_editTab) {
    _EditTab.details => [
      SizedBox(
        width: double.infinity,
        child: TextField(
          key: const Key('note.titleField'),
          controller: _title,
          onChanged: _onFieldChanged,
          style: PsType.heading(22),
          decoration: const InputDecoration(labelText: 'Title'),
        ),
      ),
      const SizedBox(height: 10),
      TextField(
        key: const Key('note.categoryField'),
        controller: _category,
        onChanged: _onFieldChanged,
        style: PsType.body(),
        decoration: const InputDecoration(labelText: 'Category'),
      ),
      const SizedBox(height: 12),
      _TagEditor(
        tags: _tags,
        onChanged: (next) {
          setState(() => _tags = next);
          _scheduleDraft();
        },
      ),
    ],
    _EditTab.summary => [
      TextField(
        key: const Key('note.summaryField'),
        controller: _summary,
        onChanged: _onFieldChanged,
        minLines: 4,
        maxLines: 12,
        style: PsType.body(),
        decoration: const InputDecoration(labelText: 'Summary'),
      ),
      if (!_note.isMeeting) ...[
        const SizedBox(height: 12),
        TextField(
          key: const Key('note.cleanedField'),
          controller: _cleaned,
          onChanged: _onFieldChanged,
          minLines: 4,
          maxLines: 12,
          style: PsType.body(),
          decoration: const InputDecoration(labelText: 'Cleaned note'),
        ),
      ],
    ],
    _EditTab.transcript => [
      TextField(
        key: const Key('note.transcriptField'),
        controller: _transcript,
        onChanged: _onFieldChanged,
        minLines: 6,
        maxLines: 16,
        style: PsType.body(),
        decoration: const InputDecoration(
          labelText: 'Transcript',
          alignLabelWithHint: true,
        ),
      ),
      const SizedBox(height: 6),
      Text(
        '${_transcript.text.length} characters',
        key: const Key('note.charCount'),
        style: PsType.mono(size: 11, color: PsColors.muted),
      ),
    ],
  };

  Widget _offlineBanner() {
    return Container(
      key: const Key('note.offlineBanner'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: PsColors.tint,
        borderRadius: BorderRadius.circular(PsRadii.card),
        border: Border.all(color: PsColors.accent),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Offline — draft saved on this device', style: PsType.body()),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              PsGhostButton(
                key: const Key('note.retrySave'),
                label: 'Retry save',
                onPressed: _saving ? null : _save,
              ),
              PsGhostButton(
                key: const Key('note.discardDraft'),
                label: 'Discard draft',
                onPressed: _saving ? null : _discardDraft,
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _onFieldChanged(String _) {
    setState(() {});
    _scheduleDraft();
  }

  void _scheduleDraft() {
    if (widget.cache == null || !_dirty) return;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(_persistDraft());
    });
  }

  List<Widget> _todos() {
    if (_note.todos.isEmpty) {
      return [
        Text(
          'No to-dos came out of this one.',
          key: const Key('note.noTodos'),
          style: PsType.body(color: PsColors.muted),
        ),
      ];
    }
    return [
      for (final todo in _note.todos)
        Padding(
          key: Key('note.todo.${todo.id}'),
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                todo.isDone ? Icons.check_circle : Icons.radio_button_unchecked,
                size: 18,
                color: todo.isDone ? PsColors.ok : PsColors.muted2,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  todo.text,
                  style: PsType.body(
                    color: todo.isDone ? PsColors.muted : PsColors.ink,
                  ),
                ),
              ),
              if (todo.dueDate != null) _Chip(label: _isoDate(todo.dueDate!)),
            ],
          ),
        ),
      const SizedBox(height: 6),
      Text(
        'Tick them off in To-dos.',
        style: PsType.mono(size: 11, color: PsColors.muted),
      ),
    ];
  }

  Widget _actions() {
    return Row(
      children: [
        if (!_editing)
          PsDefaultButton(
            key: const Key('note.edit'),
            label: 'Edit',
            onPressed: () => setState(() => _editing = true),
          ),
        const SizedBox(width: 10),
        PsGhostButton(
          key: const Key('note.rerun'),
          label: 'Re-run AI',
          onPressed: _rerun,
        ),
        const Spacer(),
        PsDangerButton(
          key: const Key('note.delete'),
          label: 'Delete',
          onPressed: _delete,
        ),
      ],
    );
  }

  Future<void> _save() async {
    if (!_dirty) {
      setState(() {
        _editing = false;
        _editError = null;
      });
      return;
    }
    setState(() {
      _saving = true;
      _editError = null;
      _deleted = false;
    });
    try {
      final saved = await widget.api.update(
        _note.id,
        title: _title.text != _note.title ? _title.text : null,
        category: _category.text != _note.category ? _category.text : null,
        tags: _sameList(_tags, _note.tags) ? null : _tags,
        summary: _summary.text != _note.summary ? _summary.text : null,
        cleanedText: _cleaned.text != _note.cleanedText ? _cleaned.text : null,
        rawTranscript: _transcript.text != _note.rawTranscript
            ? _transcript.text
            : null,
        expectedRev: _baseRev,
      );
      if (!mounted) return;
      await _deleteDraft();
      if (!mounted) return;
      _applySaved(saved);
      widget.onChanged?.call();
    } on ConflictFailure catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      await _handleConflict(e, restore: false);
    } on UnreachableFailure {
      await _keepOffline(
        'Editing a note needs a connection to your server. '
        'Your changes are still here — try again when you are back.',
      );
    } on NetworkFailure {
      await _keepOffline(
        'Editing a note needs a connection to your server. '
        'Your changes are still here — try again when you are back.',
      );
    } catch (e) {
      if (!mounted) return;
      final gone = e is ServerFailure && e.status == 404;
      setState(() {
        _saving = false;
        _deleted = gone;
        _editError = gone
            ? 'This note was deleted on another device.'
            : _describe(e);
      });
    }
  }

  Future<void> _keepOffline(String message) async {
    final saved = await _persistDraft();
    if (!mounted) return;
    setState(() {
      _saving = false;
      _draftSaved = saved && _dirty;
      _editError = message;
    });
  }

  void _applySaved(NoteDetail saved) {
    final cache = widget.cache;
    if (cache != null) {
      unawaited(cacheOpenedNote(cache, saved).catchError((_) {}));
    }
    setState(() {
      _note = saved;
      _baseRev = saved.noteRev;
      _editing = false;
      _saving = false;
      _draftSaved = false;
      _deleted = false;
      _editError = null;
      _resetFields();
    });
  }

  void _resetFields() {
    _title.text = _note.title;
    _category.text = _note.category;
    _summary.text = _note.summary;
    _cleaned.text = _note.cleanedText;
    _transcript.text = _note.rawTranscript;
    _tags = [..._note.tags];
  }

  Future<void> _cancelEdit() async {
    if (_dirty && !await _confirmDiscard()) return;
    if (!mounted) return;
    await _deleteDraft();
    if (!mounted) return;
    setState(() {
      _editing = false;
      _editError = null;
      _draftSaved = false;
      _resetFields();
    });
  }

  Future<void> _rerun() async {
    final confirmed = await _confirm(
      title: 'Re-run the AI?',
      body:
          'Re-running the AI uses your current transcript to rebuild the summary, '
          'topics, and note to-dos. Your transcript edits are kept, but any edited '
          'summary and note to-dos will be replaced.',
      confirmLabel: 'Re-run',
    );
    if (!confirmed || !mounted) return;
    try {
      await widget.api.reprocess(_note.id);
      if (!mounted) return;
      widget.onChanged?.call();
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      _say(_describe(e));
    }
  }

  Future<void> _delete() async {
    final confirmed = await _confirm(
      title: 'Delete this note?',
      body:
          'The note, its to-dos and its audio are removed from the server. '
          'This cannot be undone.',
      confirmLabel: 'Delete',
      danger: true,
    );
    if (!confirmed || !mounted) return;
    if (widget.onOptimisticDelete != null) {
      widget.onOptimisticDelete!();
      Navigator.of(context).pop();
      return;
    }
    try {
      await widget.api.delete(_note.id);
      if (!mounted) return;
      widget.onDeleted?.call();
      Navigator.of(context).pop();
    } on ServerFailure catch (e) {
      if (!mounted) return;
      if (e.status == 404) {
        widget.onDeleted?.call();
        Navigator.of(context).pop();
        return;
      }
      _say(_describe(e));
    } catch (e) {
      if (!mounted) return;
      _say(_describe(e));
    }
  }

  Future<void> _loadDraft() async {
    final cache = widget.cache;
    if (cache == null) return;
    final draft = await cache.draftFor(_note.id);
    if (!mounted || draft == null) return;
    setState(() {
      _draftSaved = true;
      _editing = true;
      _baseRev = draft.baseRev;
      _title.text = draft.title;
      _category.text = draft.category;
      _summary.text = draft.summary;
      _cleaned.text = draft.cleanedText;
      _transcript.text = draft.rawTranscript;
      _tags = _decodeTags(draft.tagsJson);
    });
  }

  List<String> _decodeTags(String raw) {
    try {
      final data = jsonDecode(raw);
      if (data is! List) return const [];
      return [
        for (final tag in data)
          if (tag is String) tag,
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<bool> _persistDraft() async {
    final cache = widget.cache;
    if (cache == null || !_dirty) return false;
    try {
      await cache.saveDraft(
        noteId: _note.id,
        baseRev: _baseRev,
        title: _title.text,
        category: _category.text,
        tagsJson: jsonEncode(_tags),
        summary: _summary.text,
        cleanedText: _cleaned.text,
        rawTranscript: _transcript.text,
      );
      return true;
    } catch (_) {
      if (mounted) _say('Could not save the draft on this phone.');
      return false;
    }
  }

  Future<void> _deleteDraft() async {
    _draftTimer?.cancel();
    final cache = widget.cache;
    if (cache == null) return;
    await cache.deleteDraft(_note.id);
  }

  Future<void> _discardDraft() async {
    final confirmed = await _confirm(
      title: 'Discard draft?',
      body: 'The copy saved on this phone will be deleted. The note on the server is unchanged.',
      confirmLabel: 'Discard draft',
    );
    if (!confirmed || !mounted) return;
    await _deleteDraft();
    if (!mounted) return;
    setState(() {
      _draftSaved = false;
      _editing = false;
      _editError = null;
      _resetFields();
    });
  }

  Future<bool> _confirmDiscard() async {
    final answer = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('note.discard'),
        backgroundColor: PsColors.card,
        title: Text('Discard unsaved changes?', style: PsType.heading(19)),
        actions: [
          TextButton(
            key: const Key('note.discard.keep'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text('Keep editing', style: PsType.body()),
          ),
          TextButton(
            key: const Key('note.discard.ok'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text('Discard', style: PsType.body(color: PsColors.danger)),
          ),
        ],
      ),
    );
    return answer ?? false;
  }

  Future<void> _restore(String target) async {
    final confirmed = await _confirm(
      title: 'Restore original?',
      body: target == 'transcript'
          ? 'This puts back the original transcript. The summary and to-dos stay as they are.'
          : 'This puts back the original summary. The transcript and to-dos stay as they are.',
      confirmLabel: 'Restore original',
    );
    if (!confirmed || !mounted) return;
    try {
      final saved = await widget.api.restoreOriginal(
        _note.id,
        target: target,
        expectedRev: _baseRev,
      );
      if (!mounted) return;
      _applySaved(saved);
      widget.onChanged?.call();
    } on ConflictFailure catch (e) {
      if (!mounted) return;
      await _handleConflict(e, restore: true);
    } catch (e) {
      if (!mounted) return;
      _say(
        e is ServerFailure && e.status == 404
            ? 'This note was deleted on another device.'
            : _describe(e),
      );
    }
  }

  Future<void> _handleConflict(
    ConflictFailure failure, {
    required bool restore,
  }) async {
    final current = failure.current;
    if (current == null) {
      _say(failure.message);
      return;
    }
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('note.conflict'),
        backgroundColor: PsColors.card,
        title: Text('Updated on another device', style: PsType.heading(19)),
        content: Text(
          'This note was updated on another device.',
          style: PsType.body(color: PsColors.muted),
        ),
        actions: [
          if (restore)
            TextButton(
              key: const Key('note.conflict.restore'),
              onPressed: () => Navigator.of(dialogContext).pop('keep'),
              child: Text(
                'Restore anyway',
                style: PsType.body(color: PsColors.accent),
              ),
            )
          else
            TextButton(
              key: const Key('note.conflict.keep'),
              onPressed: () => Navigator.of(dialogContext).pop('keep'),
              child: Text(
                'Keep mine (overwrite)',
                style: PsType.body(color: PsColors.accent),
              ),
            ),
          TextButton(
            key: const Key('note.conflict.load'),
            onPressed: () => Navigator.of(dialogContext).pop('load'),
            child: Text('Load latest', style: PsType.body()),
          ),
          if (!restore)
            TextButton(
              key: const Key('note.conflict.copy'),
              onPressed: () => Navigator.of(dialogContext).pop('copy'),
              child: Text('Copy my text', style: PsType.body()),
            ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    final rev = (current['note_rev'] as num?)?.toInt() ?? _baseRev;
    if (choice == 'load') {
      final latest = NoteDetail.fromJson(current);
      await _deleteDraft();
      if (!mounted) return;
      setState(() {
        _note = latest;
        _baseRev = latest.noteRev;
        _editing = false;
        _draftSaved = false;
        _editError = null;
        _resetFields();
      });
      return;
    }
    if (choice == 'copy') {
      await _copyMine();
      return;
    }
    _baseRev = rev;
    await _persistDraft();
    if (!mounted) return;
    if (restore) {
      try {
        final saved = await widget.api.restoreOriginal(
          _note.id,
          target: _segment == _Segment.transcript ? 'transcript' : 'summary',
          expectedRev: _baseRev,
        );
        if (!mounted) return;
        _applySaved(saved);
        widget.onChanged?.call();
      } on ConflictFailure catch (again) {
        if (!mounted) return;
        await _handleConflict(again, restore: true);
      } catch (e) {
        if (!mounted) return;
        _say(_describe(e));
      }
      return;
    }
    await _save();
  }

  Future<void> _copyMine() async {
    await Clipboard.setData(ClipboardData(text: _myTextBlock()));
    if (!mounted) return;
    _say('Copied to clipboard');
  }

  String _myTextBlock() {
    final fields = <(String, String, String)>[
      ('Title', _title.text, _note.title),
      ('Summary', _summary.text, _note.summary),
      ('Cleaned note', _cleaned.text, _note.cleanedText),
      ('Transcript', _transcript.text, _note.rawTranscript),
    ];
    final changed = [
      for (final (label, value, original) in fields)
        if (value != original) '$label\n$value',
    ];
    final chosen = changed.isNotEmpty
        ? changed
        : [
            for (final (label, value, _) in fields)
              if (value.trim().isNotEmpty) '$label\n$value',
          ];
    return chosen.join('\n\n');
  }

  bool _sameList(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<bool> _confirm({
    required String title,
    required String body,
    required String confirmLabel,
    bool danger = false,
  }) async {
    final answer = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('note.confirm'),
        backgroundColor: PsColors.card,
        title: Text(title, style: PsType.heading(19)),
        content: Text(body, style: PsType.body(color: PsColors.muted)),
        actions: [
          TextButton(
            key: const Key('note.confirm.cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text('Cancel', style: PsType.body(color: PsColors.muted)),
          ),
          TextButton(
            key: const Key('note.confirm.ok'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(
              confirmLabel,
              style: PsType.body(
                color: danger ? PsColors.danger : PsColors.accent,
              ),
            ),
          ),
        ],
      ),
    );
    return answer ?? false;
  }

  /// A failure in words. `ApiFailure` already carries one written for a
  /// person; anything else is not worth paraphrasing badly.
  static String _describe(Object error) =>
      error is ApiFailure ? error.message : 'Something went wrong.';

  void _say(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message, style: PsType.body(color: PsColors.onFill)),
        backgroundColor: PsColors.ink,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}

class _Grabber extends StatelessWidget {
  const _Grabber();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 4,
      margin: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        color: PsColors.line,
        borderRadius: BorderRadius.circular(PsRadii.pill),
      ),
    );
  }
}

/// The failure state, said plainly.
class _EnrichmentFailed extends StatelessWidget {
  const _EnrichmentFailed({required this.note, required this.onRerun});

  final NoteDetail note;
  final VoidCallback onRerun;

  /// The reason, in the words of somebody who has to decide what to do next.
  static String reasonFor(String status) => switch (status) {
    'no_engine' => 'No AI model is configured on your server.',
    'too_long' =>
      'This recording was longer than the model can summarise '
          'in one pass.',
    'failed' => 'The model was asked and did not return a usable summary.',
    _ => 'The summary could not be produced.',
  };

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('note.enrichFailed'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: PsColors.card,
        borderRadius: BorderRadius.circular(PsRadii.card),
        border: Border.all(color: PsColors.dangerTint),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            note.isMeeting ? 'No meeting summary' : 'No summary',
            style: PsType.sans(size: 16, weight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            reasonFor(note.enrichStatus),
            key: const Key('note.enrichReason'),
            style: PsType.body(color: PsColors.muted),
          ),
          const SizedBox(height: 10),
          Text(
            // The point of the whole screen in one line: the recording is not
            // lost, only its summary is missing.
            'The transcript is complete and unaffected.',
            key: const Key('note.transcriptUnaffected'),
            style: PsType.body(),
          ),
          const SizedBox(height: 14),
          PsDefaultButton(
            key: const Key('note.enrichFailed.rerun'),
            label: 'Re-run AI',
            onPressed: onRerun,
          ),
        ],
      ),
    );
  }
}

class _TopicCard extends StatelessWidget {
  const _TopicCard({required this.topic});

  final NoteTopic topic;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: PsColors.card,
        borderRadius: BorderRadius.circular(PsRadii.card),
        border: Border.all(color: PsColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            topic.headline,
            style: PsType.sans(size: 15, weight: FontWeight.w600),
          ),
          if (topic.discussion.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(topic.discussion, style: PsType.body(color: PsColors.muted)),
          ],
          if (topic.decisions.isNotEmpty) ...[
            const SizedBox(height: 10),
            // Kept apart from the discussion because the enrichment prompt is
            // explicit that "consider X" is not a decision. Merging them here
            // would undo that distinction on screen.
            Text(
              'decisions',
              key: const Key('note.decisionsHeading'),
              style: PsType.mono(size: 11, color: PsColors.tintInk),
            ),
            const SizedBox(height: 4),
            for (final decision in topic.decisions)
              _Bullet(key: const Key('note.decision'), text: decision),
          ],
        ],
      ),
    );
  }
}

class _Bullet extends StatelessWidget {
  const _Bullet({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('· ', style: PsType.body(color: PsColors.muted)),
          Expanded(child: Text(text, style: PsType.body())),
        ],
      ),
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(label, style: PsType.mono(size: 12, color: PsColors.muted)),
    );
  }
}

class _TagEditor extends StatefulWidget {
  const _TagEditor({required this.tags, required this.onChanged});

  final List<String> tags;
  final ValueChanged<List<String>> onChanged;

  @override
  State<_TagEditor> createState() => _TagEditorState();
}

class _TagEditorState extends State<_TagEditor> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _add() {
    final tag = _controller.text.trim().toLowerCase();
    if (tag.isEmpty || widget.tags.contains(tag)) return;
    widget.onChanged([...widget.tags, tag]);
    _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final tag in widget.tags)
          _Chip(
            label: tag,
            onRemove: () => widget.onChanged([
              for (final t in widget.tags)
                if (t != tag) t,
            ]),
          ),
        SizedBox(
          width: 130,
          child: TextField(
            key: const Key('note.tagField'),
            controller: _controller,
            style: PsType.mono(size: 12),
            onSubmitted: (_) => _add(),
            decoration: const InputDecoration(
              isDense: true,
              hintText: '+ tag',
              border: InputBorder.none,
            ),
          ),
        ),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, this.onRemove});

  final String label;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.only(
        left: 8,
        right: onRemove == null ? 8 : 4,
        top: 3,
        bottom: 3,
      ),
      decoration: BoxDecoration(
        color: PsColors.chipBg,
        borderRadius: BorderRadius.circular(PsRadii.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: PsType.mono(size: 11, color: PsColors.chipInk)),
          if (onRemove != null)
            GestureDetector(
              key: Key('note.removeTag.$label'),
              onTap: onRemove,
              child: const Padding(
                padding: EdgeInsets.only(left: 4),
                child: Icon(Icons.close, size: 13, color: PsColors.chipInk),
              ),
            ),
        ],
      ),
    );
  }
}

/// `Today 14:20 · 38 min · phone · schema v5`.
String _metaLine(NoteDetail note) {
  final parts = <String>[
    _when(note.date),
    if (note.durationSeconds > 0) '${(note.durationSeconds / 60).ceil()} min',
    note.isMeeting ? 'meeting' : 'quick note',
    if (note.language.isNotEmpty) note.language,
    if (note.edited) 'edited',
  ];
  return parts.join(' · ');
}

String _when(DateTime? when) {
  if (when == null) return 'unknown date';
  final now = DateTime.now();
  final time = '${_two(when.hour)}:${_two(when.minute)}';
  if (when.year == now.year && when.month == now.month && when.day == now.day) {
    return 'Today $time';
  }
  return '${when.year}-${_two(when.month)}-${_two(when.day)} $time';
}

String _two(int n) => n.toString().padLeft(2, '0');

String _isoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';
