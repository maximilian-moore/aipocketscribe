import 'dart:async';

import 'package:flutter/material.dart';

import '../../api/todos_api.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import 'todos_controller.dart';

/// The to-do list (design brief §5.4, MA-15).
///
/// Two rules shape it. **A ticked row does not vanish** — it fills, strikes
/// through and dims in place, so the UNDO in the snackbar has something to
/// point at and the user can see what they just did. And **no date appears
/// that nobody entered**: the pipeline does not parse spoken deadlines into
/// dates, so a row with no due date says `add due date` rather than guessing.
class TodosScreen extends StatefulWidget {
  const TodosScreen({
    super.key,
    required this.controller,
    this.onBack,
    this.onOpenNote,
    this.onManageCategories,
    this.today,
  });

  final TodosController controller;
  final VoidCallback? onBack;
  final void Function(int noteId)? onOpenNote;

  /// Opens Settings → Categories. The picker sheet offers the same door.
  final VoidCallback? onManageCategories;

  /// Injectable so "overdue" is testable without waiting for a date to pass.
  final DateTime? today;

  @override
  State<TodosScreen> createState() => _TodosScreenState();
}

class _TodosScreenState extends State<TodosScreen> {
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _deleteSnack;
  Object? _shownDeleteError;
  Object? _shownCreateError;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onController);
    WidgetsBinding.instance.addPostFrameCallback((_) => _announceFailures());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onController);
    // Close the UNDO SnackBar on the next frame (calling snack.close() directly
    // inside dispose() mutates ScaffoldMessenger while the tree is locked) so
    // the user cannot tap UNDO on a delete that was already committed.
    final snack = _deleteSnack;
    _deleteSnack = null;
    if (snack != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        try {
          snack.close();
        } catch (_) {}
      });
    }
    // Leaving the list ends the undo window. The controller outlives this
    // screen, so the flush has to happen here as well as in its dispose.
    unawaited(widget.controller.flushPendingDeletes());
    super.dispose();
  }

  void _onController() => _announceFailures();

  void _announceFailures() {
    _announceDeleteError();
    _announceCreateError();
  }

  void _announceDeleteError() {
    if (!mounted) return;
    final error = widget.controller.value.error;
    if (error is! TodoDeleteFailure || identical(error, _shownDeleteError)) {
      return;
    }
    _shownDeleteError = error;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Could not delete to-do',
          style: PsType.body(color: PsColors.onFill),
        ),
        backgroundColor: PsColors.ink,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _announceCreateError() {
    if (!mounted) return;
    final error = widget.controller.value.error;
    if (error is! TodoCreateFailure || identical(error, _shownCreateError)) {
      return;
    }
    _shownCreateError = error;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Could not add to-do',
          style: PsType.body(color: PsColors.onFill),
        ),
        backgroundColor: PsColors.ink,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _closeDeleteSnack() {
    final snack = _deleteSnack;
    _deleteSnack = null;
    if (snack == null) return;
    snack.close();
  }

  Future<void> _openAddSheet() {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: PsColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(PsRadii.card)),
      ),
      builder: (sheetContext) => _AddTodoSheet(controller: widget.controller),
    );
  }

  void _showDeleteUndo(PendingTodoDelete pending) {
    final messenger = ScaffoldMessenger.of(context);
    _deleteSnack = null;
    messenger.clearSnackBars();
    late final ScaffoldFeatureController<SnackBar, SnackBarClosedReason> snack;
    snack = messenger.showSnackBar(
      SnackBar(
        key: const Key('todos.deleteUndoBar'),
        content: Text('Deleted', style: PsType.body(color: PsColors.onFill)),
        backgroundColor: PsColors.ink,
        behavior: SnackBarBehavior.floating,
        // An action makes a SnackBar persist, which would hold the delete
        // open until the user left. The 5s window has to end on its own.
        persist: false,
        duration: const Duration(seconds: 5),
        action: SnackBarAction(
          label: 'UNDO',
          textColor: PsColors.accent,
          onPressed: () => widget.controller.undoDelete(pending),
        ),
      ),
    );
    _deleteSnack = snack;
    snack.closed.then((reason) {
      if (identical(_deleteSnack, snack)) _deleteSnack = null;
      if (reason == SnackBarClosedReason.action) return;
      unawaited(widget.controller.commitDelete(pending));
    });
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TodosState>(
      valueListenable: widget.controller,
      builder: (context, state, _) {
        final overdue = state.overdue(today: widget.today);
        final rest = state.rest(today: widget.today);

        return Scaffold(
          backgroundColor: PsColors.paper,
          body: SafeArea(
            child: Column(
              children: [
                _Header(onBack: widget.onBack, onAdd: _openAddSheet),
                _Segmented(
                  value: state.filter,
                  onChanged: (filter) {
                    _closeDeleteSnack();
                    widget.controller.setFilter(filter);
                  },
                ),
                _CategoryFilters(
                  categories: state.categories,
                  selectedId: state.selectedCategoryId,
                  onSelected: widget.controller.setCategory,
                ),
                if (state.error != null &&
                    state.error is! TodoDeleteFailure &&
                    state.error is! TodoCreateFailure)
                  const _StaleNotice(),
                Expanded(
                  child: RefreshIndicator(
                    color: PsColors.accent,
                    onRefresh: widget.controller.load,
                    child: _body(state, overdue, rest),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _body(TodosState state, List<TodoItem> overdue, List<TodoItem> rest) {
    if (state.items.isEmpty) {
      // Not during the first load: an empty state that flashes up and is
      // replaced reads as data that was there and then vanished.
      if (!state.loaded) return const SizedBox.shrink();
      return _Empty(filter: state.filter);
    }
    if (state.visible.isEmpty) {
      return _FilteredEmpty(
        message: _filteredEmpty(state),
        onShowAll: () => widget.controller.setCategory(null),
      );
    }

    if (state.filter == TodoFilter.bySource) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          for (final group in state.bySourceGroups) ...[
            _SourceHeading(
              key: Key('todos.group.${group.noteId ?? 0}'),
              title: group.title,
              noteId: group.noteId,
              onOpenNote: widget.onOpenNote,
            ),
            for (final todo in group.items)
              _TodoRow(
                key: Key('todos.row.${todo.id}'),
                todo: todo,
                overdue: todo.isOverdue(today: widget.today),
                controller: widget.controller,
                onOpenNote: widget.onOpenNote,
                onManageCategories: widget.onManageCategories,
                onStagedDelete: _showDeleteUndo,
              ),
            const SizedBox(height: 8),
          ],
        ],
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: [
        if (overdue.isNotEmpty) ...[
          const _GroupHeading(
            key: Key('todos.overdueHeading'),
            label: 'overdue',
            colour: PsColors.danger,
          ),
          for (final todo in overdue)
            _TodoRow(
              key: Key('todos.row.${todo.id}'),
              todo: todo,
              overdue: true,
              controller: widget.controller,
              onOpenNote: widget.onOpenNote,
              onManageCategories: widget.onManageCategories,
              onStagedDelete: _showDeleteUndo,
            ),
          const SizedBox(height: 8),
        ],
        for (final todo in rest)
          _TodoRow(
            key: Key('todos.row.${todo.id}'),
            todo: todo,
            overdue: false,
            controller: widget.controller,
            onOpenNote: widget.onOpenNote,
            onManageCategories: widget.onManageCategories,
            onStagedDelete: _showDeleteUndo,
          ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({this.onBack, required this.onAdd});

  final VoidCallback? onBack;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 16, 4),
      child: Row(
        children: [
          if (onBack != null)
            IconButton(
              key: const Key('todos.back'),
              tooltip: 'Library',
              onPressed: onBack,
              icon: const Icon(Icons.arrow_back, color: PsColors.muted),
            )
          else
            const SizedBox(width: 8),
          Text('To-dos', style: PsType.heading(24)),
          const Spacer(),
          TextButton(
            key: const Key('todos.add'),
            onPressed: onAdd,
            style: TextButton.styleFrom(
              backgroundColor: PsColors.accent,
              foregroundColor: PsColors.onFill,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              shape: const StadiumBorder(),
              textStyle: PsType.sans(size: 13.5, weight: FontWeight.w600),
            ),
            child: const Text('+ New'),
          ),
        ],
      ),
    );
  }
}

class _SourceHeading extends StatelessWidget {
  const _SourceHeading({
    super.key,
    required this.title,
    required this.noteId,
    required this.onOpenNote,
  });

  final String title;
  final int? noteId;
  final void Function(int noteId)? onOpenNote;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 0, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              key: Key('todos.groupTitle.${noteId ?? 0}'),
              style: PsType.sans(size: 13, weight: FontWeight.w600),
            ),
          ),
          if (noteId != null)
            TextButton(
              key: Key('todos.groupOpen.$noteId'),
              onPressed: () => onOpenNote?.call(noteId!),
              style: TextButton.styleFrom(
                foregroundColor: PsColors.tintInk,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                'Open note',
                style: PsType.sans(
                  size: 12.5,
                  weight: FontWeight.w600,
                  color: PsColors.tintInk,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Segmented extends StatelessWidget {
  const _Segmented({required this.value, required this.onChanged});

  final TodoFilter value;
  final ValueChanged<TodoFilter> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
      child: Container(
        decoration: BoxDecoration(
          color: PsColors.line2,
          borderRadius: BorderRadius.circular(PsRadii.input),
        ),
        padding: const EdgeInsets.all(3),
        child: Row(
          children: [
            for (final option in TodoFilter.values)
              Expanded(
                child: GestureDetector(
                  key: Key('todos.segment.${option.wire}'),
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

class _CategoryFilters extends StatelessWidget {
  const _CategoryFilters({
    required this.categories,
    required this.selectedId,
    required this.onSelected,
  });

  final List<TodoCategory> categories;
  final int? selectedId;
  final ValueChanged<int?> onSelected;

  @override
  Widget build(BuildContext context) {
    final pills = <Widget>[
      _FilterPill(
        key: const Key('todos.categoryFilter.all'),
        label: 'All',
        selected: selectedId == null,
        onTap: () => onSelected(null),
      ),
      for (final category in categories)
        _FilterPill(
          key: Key('todos.categoryFilter.${category.id}'),
          label: category.name,
          colorKey: category.colorKey,
          selected: selectedId == category.id,
          onTap: () => onSelected(category.id),
        ),
      _FilterPill(
        key: const Key('todos.categoryFilter.unassigned'),
        label: 'Unassigned',
        selected: selectedId == unassignedCategoryId,
        onTap: () => onSelected(unassignedCategoryId),
      ),
    ];
    return SizedBox(
      key: const Key('todos.categoryFilters'),
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
        children: [
          for (var i = 0; i < pills.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            pills[i],
          ],
        ],
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.colorKey,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final String? colorKey;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: Container(
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: selected ? PsColors.ink : PsColors.card,
            borderRadius: BorderRadius.circular(PsRadii.pill),
            border: Border.all(color: selected ? PsColors.ink : PsColors.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (colorKey != null) ...[
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: categoryAccent(colorKey!),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                style: PsType.mono(
                  size: 11,
                  color: selected ? PsColors.onFill : PsColors.ink,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GroupHeading extends StatelessWidget {
  const _GroupHeading({super.key, required this.label, required this.colour});

  final String label;
  final Color colour;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, top: 4),
      child: Text(label, style: PsType.mono(size: 12, color: colour)),
    );
  }
}

/// One to-do.
class _TodoRow extends StatefulWidget {
  const _TodoRow({
    super.key,
    required this.todo,
    required this.overdue,
    required this.controller,
    required this.onStagedDelete,
    this.onOpenNote,
    this.onManageCategories,
  });

  final TodoItem todo;
  final bool overdue;
  final TodosController controller;
  final void Function(PendingTodoDelete pending) onStagedDelete;
  final void Function(int noteId)? onOpenNote;
  final VoidCallback? onManageCategories;

  @override
  State<_TodoRow> createState() => _TodoRowState();
}

class _TodoRowState extends State<_TodoRow> {
  late final TextEditingController _text = TextEditingController(
    text: widget.todo.text,
  );
  final FocusNode _focus = FocusNode();
  bool _suppressBlurSave = false;

  @override
  void initState() {
    super.initState();
    // Saved on blur rather than per keystroke: a PATCH per character typed is
    // one request per character, and an interrupted edit would leave half a
    // sentence stored as the task.
    _focus.addListener(() {
      if (_focus.hasFocus) return;
      if (widget.controller.isPendingCreate(widget.todo.id)) return;
      if (_suppressBlurSave) {
        _suppressBlurSave = false;
        return;
      }
      widget.controller.setText(widget.todo, _text.text);
    });
  }

  @override
  void didUpdateWidget(_TodoRow old) {
    super.didUpdateWidget(old);
    // Only while the user is not editing: overwriting the field under a cursor
    // loses whatever they had typed.
    if (!_focus.hasFocus && widget.todo.text != _text.text) {
      _text.text = widget.todo.text;
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _stageDelete() {
    if (widget.controller.isPendingCreate(widget.todo.id)) return;
    _suppressBlurSave = true;
    final pending = widget.controller.stageDelete(widget.todo);
    widget.onStagedDelete(pending);
  }

  Future<void> _toggle() async {
    if (widget.controller.isPendingCreate(widget.todo.id)) return;
    final done = !widget.todo.isDone;
    final before = await widget.controller.setDone(widget.todo, done: done);
    if (!mounted || before == null || !done) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        key: const Key('todos.undoBar'),
        content: Text(
          'Marked done',
          style: PsType.body(color: PsColors.onFill),
        ),
        backgroundColor: PsColors.ink,
        behavior: SnackBarBehavior.floating,
        action: SnackBarAction(
          label: 'UNDO',
          textColor: PsColors.accent,
          onPressed: () => widget.controller.undo(before),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final todo = widget.todo;
    final due = todo.dueDate;
    final pending = widget.controller.isPendingCreate(todo.id);

    return Dismissible(
      key: Key('todos.dismiss.${todo.id}'),
      direction: pending ? DismissDirection.none : DismissDirection.endToStart,
      background: const SizedBox.shrink(),
      secondaryBackground: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          color: PsColors.danger,
          borderRadius: BorderRadius.circular(PsRadii.card),
        ),
        child: const Icon(Icons.delete_outline, color: PsColors.onFill),
      ),
      confirmDismiss: (_) async {
        if (pending) return false;
        _suppressBlurSave = true;
        return true;
      },
      onDismissed: (_) => _stageDelete(),
      child: AnimatedOpacity(
        // Dimmed rather than removed. A row that vanishes the instant it is
        // ticked takes the UNDO with it.
        opacity: todo.isDone ? 0.55 : 1,
        duration: const Duration(milliseconds: 200),
        child: Container(
          key: Key('todos.card.${todo.id}'),
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.fromLTRB(12, 14, 16, 14),
          decoration: BoxDecoration(
            color: PsColors.card,
            borderRadius: BorderRadius.circular(PsRadii.card),
            border: Border.all(
              color: widget.overdue ? PsColors.dangerTint : PsColors.line,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Checkbox(
                key: Key('todos.check.${todo.id}'),
                done: todo.isDone,
                label: todo.text,
                onTap: pending ? null : _toggle,
              ),
              SizedBox(key: Key('todos.gap.${todo.id}'), width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ListenableBuilder(
                      listenable: _focus,
                      builder: (context, _) {
                        final editing = _focus.hasFocus;
                        return TextField(
                          key: Key('todos.text.${todo.id}'),
                          controller: _text,
                          focusNode: _focus,
                          readOnly: pending,
                          enableInteractiveSelection: !pending,
                          maxLines: null,
                          onSubmitted: (_) => _focus.unfocus(),
                          style:
                              PsType.body(
                                color: todo.isDone
                                    ? PsColors.muted
                                    : PsColors.ink,
                              ).copyWith(
                                decoration: todo.isDone
                                    ? TextDecoration.lineThrough
                                    : TextDecoration.none,
                              ),
                          decoration: InputDecoration(
                            isDense: true,
                            filled: editing,
                            fillColor: PsColors.paper,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(
                                PsRadii.input,
                              ),
                              borderSide: const BorderSide(
                                color: PsColors.accent,
                                width: 2,
                              ),
                            ),
                            contentPadding: editing
                                ? const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 8,
                                  )
                                : EdgeInsets.zero,
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (pending)
                          Text(
                            'Adding…',
                            key: Key('todos.adding.${todo.id}'),
                            style: PsType.mono(
                              size: 11,
                              color: PsColors.muted2,
                            ),
                          ),
                        if (due == null)
                          _DueChip(
                            key: Key('todos.addDue.${todo.id}'),
                            label: 'add due date',
                            muted: true,
                            onTap: () => _pickDate(context, todo),
                          )
                        else
                          _DueChip(
                            key: Key('todos.due.${todo.id}'),
                            label: _isoDate(due),
                            overdue: widget.overdue,
                            onTap: () => _pickDate(context, todo),
                          ),
                        for (final category in todo.categories)
                          _TagPill(
                            key: Key('todos.tag.${todo.id}.${category.id}'),
                            label: category.name,
                            colorKey: category.colorKey,
                            onTap: () => _openCategories(context, todo),
                          ),
                        _TagPill(
                          key: Key('todos.addTag.${todo.id}'),
                          label: '+ tag',
                          muted: true,
                          onTap: () => _openCategories(context, todo),
                        ),
                        if (todo.owner.isNotEmpty)
                          Text(
                            todo.owner,
                            style: PsType.mono(size: 11, color: PsColors.muted),
                          ),
                        if (todo.noteId != null)
                          _OpenNotePill(
                            key: Key('todos.source.${todo.id}'),
                            onTap: () => widget.onOpenNote?.call(todo.noteId!),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pickDate(BuildContext context, TodoItem todo) async {
    if (widget.controller.isPendingCreate(todo.id)) return;
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: todo.dueDate ?? now,
      // Past dates are allowed: people set deadlines they have already missed,
      // and refusing them would only hide work that is genuinely overdue.
      firstDate: DateTime(now.year - 2),
      lastDate: DateTime(now.year + 5),
    );
    if (picked == null) return;
    await widget.controller.setDueDate(todo, picked);
  }

  Future<void> _openCategories(BuildContext context, TodoItem todo) async {
    if (widget.controller.isPendingCreate(todo.id)) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: PsColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(PsRadii.card)),
      ),
      builder: (sheetContext) => CategoryPickerSheet(
        todoId: todo.id,
        controller: widget.controller,
        onManageCategories: widget.onManageCategories == null
            ? null
            : () {
                Navigator.of(sheetContext).pop();
                widget.onManageCategories!.call();
              },
      ),
    );
  }
}

/// The 48dp target the design asks for, drawn at 24dp.
class _Checkbox extends StatelessWidget {
  const _Checkbox({
    super.key,
    required this.done,
    required this.label,
    required this.onTap,
  });

  final bool done;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      checked: done,
      label: label,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: SizedBox(
          // A 24dp circle with a 48dp reach. Anything smaller is a target
          // people miss while holding a phone one-handed. The circle sits at
          // the top of that reach so it lines up with the first line of text.
          width: PsSizes.minTouchTarget,
          height: PsSizes.minTouchTarget,
          child: Align(
            alignment: Alignment.topCenter,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: done ? PsColors.ok : Colors.transparent,
                border: Border.all(
                  color: done ? PsColors.ok : PsColors.line,
                  width: 2,
                ),
              ),
              child: done
                  ? const Icon(Icons.check, size: 16, color: PsColors.onFill)
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}

class _DueChip extends StatelessWidget {
  const _DueChip({
    super.key,
    required this.label,
    required this.onTap,
    this.overdue = false,
    this.muted = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool overdue;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final ink = overdue
        ? PsColors.danger
        : (muted ? PsColors.muted2 : PsColors.chipInk);
    return GestureDetector(
      onTap: onTap,
      child: Semantics(
        button: true,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: overdue ? PsColors.dangerTint : PsColors.chipBg,
            borderRadius: BorderRadius.circular(PsRadii.pill),
          ),
          child: Text(label, style: PsType.mono(size: 11, color: ink)),
        ),
      ),
    );
  }
}

class _StaleNotice extends StatelessWidget {
  const _StaleNotice();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        children: [
          const Icon(Icons.cloud_off, size: 15, color: PsColors.muted),
          const SizedBox(width: 6),
          Text(
            'showing what was here last · pull to retry',
            key: const Key('todos.staleNotice'),
            style: PsType.mono(size: 11, color: PsColors.muted),
          ),
        ],
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.filter});

  final TodoFilter filter;

  @override
  Widget build(BuildContext context) {
    // A ListView, so pull-to-refresh works on an empty screen — which is
    // exactly when somebody pulls.
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 60, 20, 20),
      children: [
        Text(
          switch (filter) {
            TodoFilter.bySource || TodoFilter.byDue => 'nothing open',
            TodoFilter.done => 'nothing finished yet',
          },
          key: const Key('todos.empty.title'),
          style: PsType.heading(20),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 10),
        Text(
          'To-dos come from what you record. Talk about something you '
          'have to do, and it turns up here.',
          key: const Key('todos.empty.body'),
          style: PsType.body(color: PsColors.muted),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

String _isoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

String _filteredEmpty(TodosState state) {
  final selected = state.selectedCategoryId;
  final name = selected == unassignedCategoryId
      ? 'Unassigned'
      : state.categories
                .where((category) => category.id == selected)
                .map((category) => category.name)
                .firstOrNull ??
            'that category';
  final kind = state.filter.isDoneList ? 'done' : 'open';
  return 'No $kind to-dos in $name';
}

class _FilteredEmpty extends StatelessWidget {
  const _FilteredEmpty({required this.message, required this.onShowAll});

  final String message;
  final VoidCallback onShowAll;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 60, 20, 20),
      children: [
        Text(
          message,
          key: const Key('todos.empty.filtered'),
          style: PsType.heading(20),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 16),
        Center(
          child: TextButton(
            key: const Key('todos.showAllCategories'),
            onPressed: onShowAll,
            child: Text(
              'Show all categories',
              style: PsType.body(color: PsColors.tintInk),
            ),
          ),
        ),
      ],
    );
  }
}

/// Option 2A: tinted `Open note` pill. Standalone rows omit it.
class _OpenNotePill extends StatelessWidget {
  const _OpenNotePill({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Semantics(
        button: true,
        label: 'Open note',
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: const Color(0xFFFFF1EA),
            borderRadius: BorderRadius.circular(PsRadii.pill),
            border: Border.all(color: PsColors.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Open note',
                style: PsType.sans(
                  size: 12.5,
                  weight: FontWeight.w600,
                  color: PsColors.tintInk,
                ),
              ),
              const SizedBox(width: 4),
              const Icon(Icons.open_in_new, size: 14, color: PsColors.tintInk),
            ],
          ),
        ),
      ),
    );
  }
}

class _AddTodoSheet extends StatefulWidget {
  const _AddTodoSheet({required this.controller});

  final TodosController controller;

  @override
  State<_AddTodoSheet> createState() => _AddTodoSheetState();
}

class _AddTodoSheetState extends State<_AddTodoSheet> {
  final TextEditingController _text = TextEditingController();
  final Set<int> _selected = <int>{};
  DateTime? _due;
  String _errorText = '';
  bool _saving = false;

  bool get _canAdd => _text.text.trim().isNotEmpty && !_saving;

  @override
  void initState() {
    super.initState();
    _text.addListener(_onTextChanged);
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _text.removeListener(_onTextChanged);
    _text.dispose();
    super.dispose();
  }

  Future<void> _pickDue() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _due ?? now,
      firstDate: DateTime(now.year - 2),
      lastDate: DateTime(now.year + 5),
    );
    if (picked == null || !mounted) return;
    setState(() => _due = picked);
  }

  void _submit() {
    if (_saving) return;
    if (_text.text.trim().isEmpty) {
      setState(() => _errorText = 'Add some text first.');
      return;
    }
    _saving = true;
    unawaited(
      widget.controller.addTodo(
        text: _text.text,
        dueDate: _due,
        categoryIds: _selected.isEmpty ? null : _selected.toList(),
      ),
    );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final categories = widget.controller.value.categories;
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 16, 20, 20 + bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Add to-do', style: PsType.heading(20)),
          const SizedBox(height: 12),
          TextField(
            key: const Key('todos.add.text'),
            controller: _text,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(hintText: 'What needs doing?'),
          ),
          const SizedBox(height: 8),
          TextButton(
            key: const Key('todos.add.due'),
            onPressed: _pickDue,
            child: Text(_due == null ? 'Add due date' : _isoDate(_due!)),
          ),
          if (categories.isNotEmpty) ...[
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final category in categories)
                  _AddCategoryPill(
                    key: Key('todos.add.category.${category.id}'),
                    label: category.name,
                    selected: _selected.contains(category.id),
                    onTap: () {
                      setState(() {
                        if (!_selected.add(category.id)) {
                          _selected.remove(category.id);
                        }
                      });
                    },
                  ),
              ],
            ),
          ],
          if (_errorText.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              _errorText,
              key: const Key('todos.add.error'),
              style: PsType.body(color: PsColors.danger),
            ),
          ],
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: TextButton(
              key: const Key('todos.add.submit'),
              onPressed: _canAdd ? _submit : null,
              style: TextButton.styleFrom(
                backgroundColor: PsColors.accent,
                foregroundColor: PsColors.ink,
                disabledBackgroundColor: PsColors.line2,
                disabledForegroundColor: PsColors.muted2,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                shape: const StadiumBorder(),
              ),
              child: Text(
                'Add task',
                textAlign: TextAlign.center,
                style: PsType.sans(
                  size: 15,
                  weight: FontWeight.w600,
                  color: _canAdd ? PsColors.ink : PsColors.muted2,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AddCategoryPill extends StatelessWidget {
  const _AddCategoryPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFFFFF1EA) : PsColors.chipBg,
          borderRadius: BorderRadius.circular(PsRadii.pill),
          border: Border.all(
            color: selected ? PsColors.tintInk : PsColors.line,
          ),
        ),
        child: Text(
          label,
          style: PsType.sans(
            size: 13,
            weight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? PsColors.tintInk : PsColors.chipInk,
          ),
        ),
      ),
    );
  }
}

class _TagPill extends StatelessWidget {
  const _TagPill({
    super.key,
    required this.label,
    required this.onTap,
    this.colorKey,
    this.muted = false,
  });

  final String label;
  final VoidCallback onTap;
  final String? colorKey;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Semantics(
        button: true,
        label: label,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 200),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: muted ? Colors.transparent : PsColors.chipBg,
            borderRadius: BorderRadius.circular(PsRadii.pill),
            border: muted ? Border.all(color: PsColors.dashed) : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (colorKey != null) ...[
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: categoryAccent(colorKey!),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 5),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PsType.mono(
                    size: 11,
                    color: muted ? PsColors.muted2 : PsColors.chipInk,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Multi-select of the user's categories for one to-do. A tap saves at once.
class CategoryPickerSheet extends StatelessWidget {
  const CategoryPickerSheet({
    super.key,
    required this.todoId,
    required this.controller,
    this.onManageCategories,
  });

  final int todoId;
  final TodosController controller;
  final VoidCallback? onManageCategories;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TodosState>(
      valueListenable: controller,
      builder: (context, state, _) {
        TodoItem? todo;
        for (final item in state.items) {
          if (item.id == todoId) todo = item;
        }
        final current = todo;
        if (current == null) return const SizedBox.shrink();
        final selected = {
          for (final category in current.categories) category.id,
        };
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Categories', style: PsType.heading(20)),
                const SizedBox(height: 8),
                Text(
                  current.text,
                  key: Key('todos.picker.preview.$todoId'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: PsType.body(color: PsColors.muted),
                ),
                const SizedBox(height: 12),
                for (final category in state.categories)
                  _PickerRow(
                    key: Key('todos.picker.cat.${category.id}'),
                    category: category,
                    selected: selected.contains(category.id),
                    onTap: () => _toggle(context, current, category.id),
                  ),
                if (onManageCategories != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      key: const Key('todos.picker.manage'),
                      onPressed: onManageCategories,
                      child: Text(
                        'Manage categories',
                        style: PsType.body(color: PsColors.tintInk),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _toggle(
    BuildContext context,
    TodoItem todo,
    int categoryId,
  ) async {
    final ids = [for (final category in todo.categories) category.id];
    if (ids.contains(categoryId)) {
      ids.remove(categoryId);
    } else {
      ids.add(categoryId);
    }
    final ok = await controller.setCategories(todo, ids);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          key: const Key('todos.categoryError'),
          content: Text(
            'Could not update categories',
            style: PsType.body(color: PsColors.onFill),
          ),
          backgroundColor: PsColors.ink,
        ),
      );
    }
  }
}

class _PickerRow extends StatelessWidget {
  const _PickerRow({
    super.key,
    required this.category,
    required this.selected,
    required this.onTap,
  });

  final TodoCategory category;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      checked: selected,
      label: category.name,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: PsSizes.minTouchTarget),
          child: Row(
            children: [
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: categoryAccent(category.colorKey),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(child: Text(category.name, style: PsType.body())),
              if (selected)
                const Icon(Icons.check, size: 18, color: PsColors.ink),
            ],
          ),
        ),
      ),
    );
  }
}
