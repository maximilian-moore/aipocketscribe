import 'package:flutter/material.dart';

import '../../api/notes_api.dart';
import '../../db/database.dart';
import '../../db/tables.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import 'library_controller.dart';

/// The main list (design brief §5.2, MA-13).
///
/// The screen everything else hangs off: until this existed the record button,
/// the recording screen and the processing screen were unreachable code.
///
/// Its one structural decision is that **a queued recording is a row in the
/// list, not a banner over it**. A global "you are offline" bar says the app is
/// broken; a card that says "queued, waiting for network" in the place the note
/// will appear says the recording is safe and the phone is doing its job. The
/// second is true and the first is not.
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.controller,
    this.onOpenNote,
    this.onOpenPending,
    this.onRecord,
    this.onOpenAccount,
    this.onOpenTodos,
    this.today,
  });

  final LibraryController controller;

  /// Local "today" for day headers. Tests pass a fixed clock; the app omits it.
  final DateTime? today;
  final void Function(NoteCard note)? onOpenNote;

  /// Opens a queued recording (MA-22).
  final void Function(LocalRecording recording)? onOpenPending;

  final VoidCallback? onRecord;
  final VoidCallback? onOpenAccount;

  /// Library and to-dos are one swipe apart. Also tappable — a gesture that is
  /// the only way to reach a screen is a screen some people never reach.
  final VoidCallback? onOpenTodos;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  late final TextEditingController _search = TextEditingController(
    text: widget.controller.value.query,
  );

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<LibraryState>(
      valueListenable: widget.controller,
      builder: (context, state, _) => Scaffold(
        backgroundColor: PsColors.paper,
        body: SafeArea(
          child: GestureDetector(
            // Only a deliberate leftward fling moves to to-dos. A low velocity
            // threshold turns every imprecise scroll into a screen change.
            onHorizontalDragEnd: (details) {
              if ((details.primaryVelocity ?? 0) < -300) {
                widget.onOpenTodos?.call();
              }
            },
            child: Column(
              children: [
                _AppBar(
                  queued: state.queuedCount,
                  onOpenAccount: widget.onOpenAccount,
                  onOpenTodos: widget.onOpenTodos,
                ),
                _SearchField(
                  controller: _search,
                  onChanged: widget.controller.search,
                ),
                _Segmented(
                  value: state.filter,
                  onChanged: widget.controller.setFilter,
                ),
                _FilterPills(
                  state: state,
                  onUnreadFirst: widget.controller.toggleUnreadFirst,
                  onOpenTodos: widget.controller.toggleOpenTodos,
                  onTag: widget.controller.setTag,
                ),
                if (state.error != null) const _StaleNotice(),
                Expanded(
                  child: RefreshIndicator(
                    color: PsColors.accent,
                    onRefresh: widget.controller.refresh,
                    child: _Body(
                      state: state,
                      today: widget.today,
                      onOpenNote: widget.onOpenNote,
                      onOpenPending: widget.onOpenPending,
                      onRecord: widget.onRecord,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AppBar extends StatelessWidget {
  const _AppBar({required this.queued, this.onOpenAccount, this.onOpenTodos});

  final int queued;
  final VoidCallback? onOpenAccount;
  final VoidCallback? onOpenTodos;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: PsColors.headerBg,
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
      child: Row(
        children: [
          Container(
            width: PsSizes.brandTile,
            height: PsSizes.brandTile,
            decoration: BoxDecoration(
              color: PsColors.accent,
              borderRadius: BorderRadius.circular(PsSizes.brandTileRadius),
            ),
            child: const Icon(Icons.graphic_eq, color: PsColors.onFill),
          ),
          const SizedBox(width: 10),
          Text('AI PocketScribe', style: PsType.wordmark()),
          const Spacer(),
          // Quiet, and only when there is something to say. A count that reads
          // "0 queued" is a permanent reminder of nothing.
          if (queued > 0)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Semantics(
                label:
                    '$queued ${queued == 1 ? 'recording' : 'recordings'} '
                    'waiting to upload',
                child: Container(
                  key: const Key('library.queuedCount'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: PsColors.tint,
                    borderRadius: BorderRadius.circular(PsRadii.pill),
                  ),
                  child: Text(
                    '$queued queued',
                    style: PsType.mono(size: 11, color: PsColors.tintInk),
                  ),
                ),
              ),
            ),
          IconButton(
            key: const Key('library.todos'),
            tooltip: 'To-dos',
            onPressed: onOpenTodos,
            icon: const Icon(Icons.checklist, color: PsColors.muted),
          ),
          GestureDetector(
            key: const Key('library.account'),
            onTap: onOpenAccount,
            child: Semantics(
              button: true,
              label: 'Device and account',
              child: Container(
                width: 36,
                height: 36,
                decoration: const BoxDecoration(
                  color: PsColors.avatarBg,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.person_outline,
                  size: 20,
                  color: PsColors.tintInk,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({required this.controller, required this.onChanged});

  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: TextField(
        key: const Key('library.search'),
        controller: controller,
        onChanged: onChanged,
        textInputAction: TextInputAction.search,
        style: PsType.body(),
        decoration: InputDecoration(
          hintText: 'Search your notes',
          hintStyle: PsType.body(color: PsColors.muted2),
          prefixIcon: const Icon(Icons.search, color: PsColors.muted),
          filled: true,
          fillColor: PsColors.card,
          contentPadding: const EdgeInsets.symmetric(vertical: 12),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(PsRadii.input),
            borderSide: const BorderSide(color: PsColors.line),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(PsRadii.input),
            borderSide: const BorderSide(color: PsColors.line),
          ),
        ),
      ),
    );
  }
}

class _Segmented extends StatelessWidget {
  const _Segmented({required this.value, required this.onChanged});

  final NoteFilter value;
  final ValueChanged<NoteFilter> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Container(
        decoration: BoxDecoration(
          color: PsColors.line2,
          borderRadius: BorderRadius.circular(PsRadii.input),
        ),
        padding: const EdgeInsets.all(3),
        child: Row(
          children: [
            for (final option in NoteFilter.values)
              Expanded(
                child: GestureDetector(
                  key: Key('library.segment.${option.wire}'),
                  onTap: () => onChanged(option),
                  child: Semantics(
                    button: true,
                    selected: option == value,
                    child: Container(
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      decoration: BoxDecoration(
                        color: option == value
                            ? PsColors.card
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(9),
                        boxShadow: option == value ? PsShadows.card : null,
                      ),
                      child: Text(
                        option.label,
                        style: PsType.sans(
                          size: 13,
                          weight: option == value
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: option == value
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
      ),
    );
  }
}

class _FilterPills extends StatelessWidget {
  const _FilterPills({
    required this.state,
    required this.onUnreadFirst,
    required this.onOpenTodos,
    required this.onTag,
  });

  final LibraryState state;
  final VoidCallback onUnreadFirst;
  final VoidCallback onOpenTodos;
  final ValueChanged<String?> onTag;

  @override
  Widget build(BuildContext context) {
    // From the last unfiltered answer, not from the notes on screen. Once a
    // tag is active the server returns only notes carrying it, so pills built
    // from the visible list would leave exactly one pill: the one already
    // selected, with no way to switch to another.
    final tags = state.knownTags;

    return SizedBox(
      height: 46,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
        children: [
          _Pill(
            key: const Key('library.pill.unread'),
            label: 'unread first',
            active: state.unreadFirst,
            onTap: onUnreadFirst,
          ),
          _Pill(
            key: const Key('library.pill.todos'),
            label: 'has open to-dos',
            active: state.hasOpenTodos,
            onTap: onOpenTodos,
          ),
          for (final tag in tags)
            _Pill(
              key: Key('library.pill.tag.$tag'),
              label: tag,
              active: state.tag == tag,
              onTap: () => onTag(tag),
            ),
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: GestureDetector(
        onTap: onTap,
        child: Semantics(
          button: true,
          selected: active,
          child: Container(
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: active ? PsColors.tint : PsColors.card,
              borderRadius: BorderRadius.circular(PsRadii.pill),
              border: Border.all(
                color: active ? PsColors.tintInk : PsColors.line,
              ),
            ),
            child: Text(
              label,
              style: PsType.mono(
                size: 12,
                color: active ? PsColors.tintInk : PsColors.muted,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shown when a refresh failed and the list on screen is therefore stale.
///
/// Not an "offline" takeover: the notes below are real, they are just possibly
/// out of date, and that is a much smaller thing to say.
class _StaleNotice extends StatelessWidget {
  const _StaleNotice();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Row(
        children: [
          const Icon(Icons.cloud_off, size: 15, color: PsColors.muted),
          const SizedBox(width: 6),
          Text(
            'showing what was here last · pull to retry',
            key: const Key('library.staleNotice'),
            style: PsType.mono(size: 11, color: PsColors.muted),
          ),
        ],
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({
    required this.state,
    this.today,
    this.onOpenNote,
    this.onOpenPending,
    this.onRecord,
  });

  final LibraryState state;
  final DateTime? today;
  final void Function(NoteCard note)? onOpenNote;
  final void Function(LocalRecording recording)? onOpenPending;
  final VoidCallback? onRecord;

  @override
  Widget build(BuildContext context) {
    if (state.isEmpty) {
      // Never during the first load: an empty state that flashes up and is
      // replaced reads as data that was there and then vanished.
      if (!state.loaded) return const SizedBox.shrink();
      return _EmptyState(filtered: state.filtered, onRecord: onRecord);
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
      children: [
        _CountTiles(notes: state.noteCount, meetings: state.meetingCount),
        const SizedBox(height: 14),
        // Pending first, because they are the most recent thing that happened
        // and the thing the user is most likely checking on.
        for (final row in state.pending)
          _PendingRow(
            recording: row,
            onTap: onOpenPending == null ? null : () => onOpenPending!(row),
          ),
        for (final group in clusterLibraryNotes(
          state.notes,
          today: today ?? DateTime.now(),
          unreadFirst: state.unreadFirst,
        )) ...[
          _DayHeader(label: group.label, headerKey: group.headerKey),
          for (final note in group.notes)
            _NoteCardTile(note: note, onTap: () => onOpenNote?.call(note)),
        ],
      ],
    );
  }
}

class _CountTiles extends StatelessWidget {
  const _CountTiles({required this.notes, required this.meetings});

  final int notes;
  final int meetings;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _CountTile(
            key: const Key('library.count.notes'),
            label: 'notes',
            value: notes,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _CountTile(
            key: const Key('library.count.meetings'),
            label: 'meetings',
            value: meetings,
          ),
        ),
      ],
    );
  }
}

class _CountTile extends StatelessWidget {
  const _CountTile({super.key, required this.label, required this.value});

  final String label;
  final int value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: PsColors.card,
        borderRadius: BorderRadius.circular(PsRadii.card),
        border: Border.all(color: PsColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$value', style: PsType.heading(22)),
          Text(label, style: PsType.mono(size: 11, color: PsColors.muted)),
        ],
      ),
    );
  }
}

/// What a pending recording is waiting for, in its own words.
///
/// **Every state gets its own sentence, and a failed one quotes the row.**
/// This used to say "queued, waiting for network" for everything that had not
/// failed and "still on this phone · will retry" for everything that had —
/// which was two lies at once. A recording that gave up permanently was
/// promised a retry, and a recording rejected for a bad pairing token, an
/// untrusted certificate or a 500 was all reported as a network problem, which
/// sent people to look at their Wi-Fi for a fault that was never there.
class _PendingStatus {
  const _PendingStatus({
    required this.chip,
    required this.detail,
    required this.bad,
  });

  factory _PendingStatus.of(LocalRecording r) {
    final reason = r.lastError?.trim();
    return switch (r.state) {
      RecordingState.queued => const _PendingStatus(
        chip: 'pending',
        detail: 'waiting to upload · the audio is safe on this phone',
        bad: false,
      ),
      RecordingState.uploading => _PendingStatus(
        chip: 'uploading',
        // Clamped: the row still says `uploading` for the moment between the
        // last chunk being acknowledged and the state moving on, and
        // "chunk 4 of 3" in that frame reads as a bug in the count.
        detail: r.chunksTotal > 0
            ? 'uploading · chunk '
                  '${(r.chunksAcked + 1).clamp(1, r.chunksTotal)} '
                  'of ${r.chunksTotal}'
            : 'uploading',
        bad: false,
      ),
      RecordingState.retryPending => _PendingStatus(
        chip: 'retrying',
        detail: reason == null || reason.isEmpty
            ? 'the last attempt failed · will retry'
            : '$reason · will retry',
        bad: true,
      ),
      RecordingState.processing => const _PendingStatus(
        chip: 'uploaded',
        detail: 'uploaded · the server is writing it up',
        bad: false,
      ),
      // Never "will retry": this is the state the worker moves a recording to
      // when no amount of retrying will help.
      RecordingState.failed => _PendingStatus(
        chip: 'not sent',
        detail: reason == null || reason.isEmpty
            ? 'not sent · still on this phone'
            : 'not sent · $reason',
        bad: true,
      ),
      RecordingState.deleting => const _PendingStatus(
        chip: 'deleting',
        detail: 'waiting for the server to confirm deletion',
        bad: false,
      ),
      RecordingState.deleted => const _PendingStatus(
        chip: 'deleted',
        detail: 'cleaning up audio on this phone',
        bad: false,
      ),
      // Not rendered — a done row has become a note, and the note is in the
      // list. Given a sentence anyway so this can never fall through to blank.
      RecordingState.done => const _PendingStatus(
        chip: 'done',
        detail: 'uploaded',
        bad: false,
      ),
    };
  }

  final String chip;
  final String detail;

  /// Whether this is a state the user might want to do something about.
  final bool bad;
}

/// A recording that has not reached the server yet.
///
/// It sits where its note will appear, not in a banner at the top. The two
/// things a person wants to know are that the audio is safe and that the phone
/// has not forgotten about it; both are said on the row itself.
class _PendingRow extends StatelessWidget {
  const _PendingRow({required this.recording, this.onTap});

  final LocalRecording recording;

  /// Opens the pending sheet (MA-22). Before it existed this row could not be
  /// tapped at all: the library said "queued" and there was no way to find out
  /// whether the audio behind it held anything.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final status = _PendingStatus.of(recording);
    return GestureDetector(
      onTap: onTap,
      child: Semantics(
        button: onTap != null,
        label:
            '${recording.mode == RecordingMode.meeting ? 'Meeting' : 'Quick note'}, '
            '${status.detail}',
        child: Container(
          key: Key('library.pending.${recording.uid}'),
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: PsColors.card,
            borderRadius: BorderRadius.circular(PsRadii.card),
            border: Border.all(color: PsColors.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      recording.mode == RecordingMode.meeting
                          ? 'Meeting'
                          : 'Quick note',
                      style: PsType.sans(size: 15, weight: FontWeight.w600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  _Chip(
                    label: status.chip,
                    background: status.bad
                        ? PsColors.dangerTint
                        : PsColors.chipBg,
                    foreground: status.bad ? PsColors.danger : PsColors.chipInk,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                // Never "lost". The upload worker does not delete audio on
                // failure, so the file is still on the phone and saying otherwise
                // would be false as well as alarming.
                status.detail,
                key: Key('library.pending.${recording.uid}.detail'),
                style: PsType.mono(
                  size: 12,
                  color: status.bad ? PsColors.danger : PsColors.muted,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '${_clock(Duration(seconds: recording.durationS))}'
                ' · ${_relative(recording.startedAt)}',
                style: PsType.mono(size: 11, color: PsColors.muted2),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NoteCardTile extends StatelessWidget {
  const _NoteCardTile({required this.note, required this.onTap});

  final NoteCard note;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: Key('library.note.${note.id}'),
      onTap: onTap,
      child: Semantics(
        button: true,
        label: note.unread ? 'Unread. ${note.displayTitle}' : note.displayTitle,
        child: Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: PsColors.card,
            borderRadius: BorderRadius.circular(PsRadii.card),
            border: Border.all(color: PsColors.line),
            boxShadow: PsShadows.card,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (note.unread) ...[
                    Container(
                      key: Key('library.note.${note.id}.unread'),
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                        color: PsColors.accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: Text(
                      note.displayTitle,
                      style: PsType.sans(size: 15, weight: FontWeight.w600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  _Chip(
                    label: note.mode == RecordingKind.meeting
                        ? 'Meeting'
                        : 'quicknote',
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  if (note.category.isNotEmpty) ...[
                    _Chip(label: note.category),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: Text(
                      [
                        if (noteTimeOfDay(note.date).isNotEmpty)
                          noteTimeOfDay(note.date),
                        if (note.openTodoCount > 0)
                          '${note.openTodoCount} open',
                      ].join(' · '),
                      style: PsType.mono(size: 11, color: PsColors.muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.label,
    this.background = PsColors.chipBg,
    this.foreground = PsColors.chipInk,
  });

  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(PsRadii.pill),
      ),
      child: Text(label, style: PsType.mono(size: 11, color: foreground)),
    );
  }
}

/// Day one, and the only screen most people judge the app on.
///
/// It teaches the gesture rather than decorating the absence of data: someone
/// who has just signed in does not know that holding the button records and
/// tapping it starts a meeting, and nothing else on screen will tell them.
class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.filtered, this.onRecord});

  /// Whether a filter is why this is empty. "No notes match" and "you have no
  /// notes" want completely different words, and showing the day-one teaching
  /// copy to someone with 200 notes and a typo in the search box is absurd.
  final bool filtered;

  final VoidCallback? onRecord;

  @override
  Widget build(BuildContext context) {
    // A ListView rather than a Center, so pull-to-refresh still works on a
    // screen with nothing in it — which is exactly when a user pulls.
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 40, 20, 20),
      children: [
        CustomPaint(
          painter: const _DashedBorderPainter(),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 30),
            child: Column(
              children: [
                Text(
                  filtered ? 'nothing matches' : 'nothing here yet',
                  key: const Key('library.empty.title'),
                  style: PsType.heading(20),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 10),
                Text(
                  filtered
                      ? 'Try a different search, or clear the filters.'
                      : 'Your library fills itself. You only have to talk.',
                  key: const Key('library.empty.body'),
                  style: PsType.body(color: PsColors.muted),
                  textAlign: TextAlign.center,
                ),
                if (!filtered) ...[
                  const SizedBox(height: 20),
                  GestureDetector(
                    key: const Key('library.empty.record'),
                    onTap: onRecord,
                    child: Semantics(
                      button: true,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: PsColors.accent,
                          borderRadius: BorderRadius.circular(PsRadii.pill),
                          boxShadow: PsShadows.accentGlow,
                        ),
                        child: Text(
                          'Record a first note',
                          style: PsType.sans(
                            size: 14,
                            weight: FontWeight.w600,
                            color: PsColors.onFill,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '~20 sec is plenty',
                    key: const Key('library.empty.hint'),
                    style: PsType.mono(size: 12, color: PsColors.muted2),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (!filtered) ...[
          const SizedBox(height: 22),
          Text(
            'Got the hardware? Pair your ESP32 under Device & account.',
            key: const Key('library.empty.pairing'),
            style: PsType.mono(size: 12, color: PsColors.muted),
            textAlign: TextAlign.center,
          ),
        ],
      ],
    );
  }
}

class _DashedBorderPainter extends CustomPainter {
  const _DashedBorderPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = PsColors.dashed
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final rect = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(PsRadii.card),
    );
    // Walked with a PathMetric rather than drawn as segments: the corners are
    // rounded, so evenly spaced dashes have to follow the curve.
    const dash = 6.0;
    const gap = 5.0;
    for (final metric in (Path()..addRRect(rect)).computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final next = (distance + dash).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance = next + gap;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorderPainter oldDelegate) => false;
}

String _clock(Duration d) {
  final m = d.inMinutes.toString().padLeft(2, '0');
  final s = (d.inSeconds % 60).toString().padLeft(2, '0');
  return '$m:$s';
}

/// Coarse on purpose. A library is skimmed, and "3 days ago" is read faster
/// than a date that has to be decoded into one.
String _relative(DateTime? when, {DateTime? now}) {
  if (when == null) return 'unknown date';
  final delta = (now ?? DateTime.now()).difference(when);
  if (delta.isNegative) return 'just now';
  if (delta.inMinutes < 1) return 'just now';
  if (delta.inMinutes < 60) return '${delta.inMinutes} min ago';
  if (delta.inHours < 24) {
    return '${delta.inHours} ${delta.inHours == 1 ? 'hour' : 'hours'} ago';
  }
  if (delta.inDays < 7) {
    return '${delta.inDays} ${delta.inDays == 1 ? 'day' : 'days'} ago';
  }
  return '${when.year}-${_two(when.month)}-${_two(when.day)}';
}

String _two(int n) => n.toString().padLeft(2, '0');

/// Exposed for tests: the relative-time wording is user-visible copy, and a
/// clock-dependent string is worth pinning to a fixed `now`.
@visibleForTesting
String relativeLabel(DateTime? when, {DateTime? now}) =>
    _relative(when, now: now);

class _DayHeader extends StatelessWidget {
  const _DayHeader({required this.label, required this.headerKey});

  final String label;
  final String headerKey;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 8),
      child: Text(
        label,
        key: Key('library.dayHeader.$headerKey'),
        style: PsType.sans(size: 15, weight: FontWeight.w600),
      ),
    );
  }
}

/// One library section: an Unread bucket, a calendar day, or Undated.
class LibraryDayGroup {
  const LibraryDayGroup({
    required this.label,
    required this.headerKey,
    required this.notes,
  });

  final String label;

  /// `YYYY-MM-DD`, `unread`, or `undated`.
  final String headerKey;
  final List<NoteCard> notes;
}

const _weekdays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// Local calendar-day label. [today] keeps tests off the wall clock.
@visibleForTesting
String dayClusterLabel(DateTime? when, {DateTime? today}) {
  if (when == null) return 'Undated';
  final local = when.toLocal();
  final day = DateTime(local.year, local.month, local.day);
  final now = (today ?? DateTime.now()).toLocal();
  final todayDay = DateTime(now.year, now.month, now.day);
  final diff = todayDay.difference(day).inDays;
  final rest =
      '${_weekdays[local.weekday - 1]}, ${_months[local.month - 1]} ${local.day}';
  if (diff == 0) return 'Today, $rest';
  if (diff == 1) return 'Yesterday, $rest';
  return rest;
}

/// Local 24-hour clock. Empty when the note has no date.
@visibleForTesting
String noteTimeOfDay(DateTime? when) {
  if (when == null) return '';
  final local = when.toLocal();
  return '${_two(local.hour)}:${_two(local.minute)}';
}

String _dayHeaderKey(DateTime when) {
  final local = when.toLocal();
  return '${local.year}-${_two(local.month)}-${_two(local.day)}';
}

@visibleForTesting
List<LibraryDayGroup> clusterLibraryNotes(
  List<NoteCard> notes, {
  required DateTime today,
  required bool unreadFirst,
}) {
  if (unreadFirst) {
    final unread = [
      for (final note in notes)
        if (note.unread) note,
    ];
    final read = [
      for (final note in notes)
        if (!note.unread) note,
    ];
    return [
      if (unread.isNotEmpty)
        LibraryDayGroup(label: 'Unread', headerKey: 'unread', notes: unread),
      ..._dayGroups(read, today),
    ];
  }
  return _dayGroups(notes, today);
}

List<LibraryDayGroup> _dayGroups(List<NoteCard> notes, DateTime today) {
  final groups = <LibraryDayGroup>[];
  final index = <String, List<NoteCard>>{};
  final undated = <NoteCard>[];
  for (final note in notes) {
    final when = note.date;
    if (when == null) {
      undated.add(note);
      continue;
    }
    final key = _dayHeaderKey(when);
    final existing = index[key];
    if (existing != null) {
      existing.add(note);
      continue;
    }
    final bucket = <NoteCard>[note];
    index[key] = bucket;
    groups.add(
      LibraryDayGroup(
        label: dayClusterLabel(when, today: today),
        headerKey: key,
        notes: bucket,
      ),
    );
  }
  if (undated.isNotEmpty) {
    groups.add(
      LibraryDayGroup(label: 'Undated', headerKey: 'undated', notes: undated),
    );
  }
  return groups;
}
