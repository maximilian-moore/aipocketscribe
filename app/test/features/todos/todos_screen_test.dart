import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/api/notes_api.dart';
import 'package:pocketscribe/api/todos_api.dart';
import 'package:pocketscribe/features/todos/todos_controller.dart';
import 'package:pocketscribe/features/todos/todos_screen.dart';
import 'package:pocketscribe/theme/theme.dart';
import 'package:pocketscribe/theme/tokens.dart';

/// Records every PATCH, because what the server was actually told is the whole
/// question for a checkbox: a tick that did not save is a task the user
/// believes is handled.
class FakeTodosApi implements TodosApi {
  List<TodoItem> reply = const [];
  Object? throws;
  final List<Map<String, Object?>> patches = [];

  @override
  Future<List<TodoItem>> list({TodoFilter filter = TodoFilter.bySource}) async {
    if (throws != null) throw throws!;
    return [
      for (final item in reply)
        if (filter.isDoneList == item.isDone) item,
    ];
  }

  @override
  Future<TodoItem> setDone(TodoItem todo, {required bool done}) async {
    patches.add({'id': todo.id, 'done': done});
    if (throws != null) throw throws!;
    return todo.copyWith(status: done ? TodoStatus.done : TodoStatus.open);
  }

  @override
  Future<TodoItem> setDueDate(TodoItem todo, DateTime? due) async {
    patches.add({'id': todo.id, 'due_date': due});
    if (throws != null) throw throws!;
    return todo.copyWith(dueDate: due);
  }

  @override
  Future<TodoItem> setText(TodoItem todo, String text) async {
    patches.add({'id': todo.id, 'text': text});
    if (throws != null) throw throws!;
    return todo.copyWith(text: text);
  }

  List<TodoCategory> categories = const [];

  @override
  Future<List<TodoCategory>> listCategories() async => categories;

  @override
  Future<TodoCategory> createCategory(
    String name, {
    String colorKey = 'slate',
  }) => throw UnimplementedError();

  @override
  Future<TodoCategory> updateCategory(
    int id, {
    String? name,
    String? colorKey,
  }) => throw UnimplementedError();

  @override
  Future<void> deleteCategory(int id) => throw UnimplementedError();

  @override
  Future<TodoItem> setCategories(TodoItem todo, List<int> categoryIds) =>
      throw UnimplementedError();

  @override
  Future<int> backfillCategories() => throw UnimplementedError();

  final List<int> deleted = [];

  @override
  Future<void> delete(int todoId) async {
    deleted.add(todoId);
  }

  final List<Map<String, Object?>> creates = [];
  Object? createError;
  Completer<void>? createHold;

  @override
  Future<TodoItem> create({
    required String text,
    DateTime? dueDate,
    List<int>? categoryIds,
  }) async {
    creates.add({
      'text': text,
      'due_date': dueDate,
      'category_ids': categoryIds,
    });
    final hold = createHold;
    if (hold != null) await hold.future;
    if (createError != null) throw createError!;
    final item = TodoItem(
      id: 90 + creates.length,
      text: text,
      owner: '',
      status: TodoStatus.open,
      dueDate: dueDate,
      dueFromTranscript: false,
      noteId: null,
      noteTitle: '',
      noteMode: RecordingKind.quicknote,
      categories: [
        for (final id in categoryIds ?? const <int>[])
          for (final category in categories)
            if (category.id == id) category,
      ],
    );
    reply = [...reply, item];
    return item;
  }
}

TodoItem _todo({
  int id = 1,
  String text = 'Send Sarah the report',
  TodoStatus status = TodoStatus.open,
  DateTime? due,
  int? noteId = 7,
  String noteTitle = 'Quarterly planning',
}) => TodoItem(
  id: id,
  text: text,
  owner: '',
  status: status,
  dueDate: due,
  dueFromTranscript: false,
  noteId: noteId,
  noteTitle: noteTitle,
  noteMode: RecordingKind.meeting,
);

void main() {
  late FakeTodosApi api;
  late TodosController controller;

  final today = DateTime(2026, 9, 4);

  Future<void> boot(
    WidgetTester tester,
    List<TodoItem> items, {
    void Function(int)? onOpenNote,
    List<TodoCategory> categories = const [],
  }) async {
    api = FakeTodosApi()
      ..reply = items
      ..categories = categories;
    controller = TodosController(api: api);
    addTearDown(controller.dispose);
    await controller.load();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildPsTheme(),
        home: TodosScreen(
          controller: controller,
          today: today,
          onOpenNote: onOpenNote,
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> swipeLeft(WidgetTester tester, int id) async {
    final box = tester.getRect(find.byKey(Key('todos.card.$id')));
    await tester.dragFrom(
      Offset(box.left + 20, box.center.dy),
      const Offset(-800, 0),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('checking a todo calls PATCH with status done', (tester) async {
    await boot(tester, [_todo()]);

    await tester.tap(find.byKey(const Key('todos.check.1')));
    await tester.pump();
    await tester.pump();

    expect(api.patches, [
      {'id': 1, 'done': true},
    ]);
    expect(controller.value.items.single.isDone, isTrue);
  });

  testWidgets('a ticked todo stays on screen, dimmed and struck through', (
    tester,
  ) async {
    // A row that vanishes the instant it is ticked takes the UNDO with it, and
    // the user loses sight of what they just did.
    await boot(tester, [_todo()]);
    await tester.tap(find.byKey(const Key('todos.check.1')));
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const Key('todos.row.1')), findsOneWidget);
    final field = tester.widget<TextField>(
      find.byKey(const Key('todos.text.1')),
    );
    expect(field.style!.decoration, TextDecoration.lineThrough);
  });

  testWidgets('undo restores the previous status and calls PATCH again', (
    tester,
  ) async {
    await boot(tester, [_todo()]);

    await tester.tap(find.byKey(const Key('todos.check.1')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('todos.undoBar')), findsOneWidget);
    expect(find.text('Marked done'), findsOneWidget);

    // Let the bar finish sliding in. Tapping mid-animation lands where the
    // button is going to be, not where it is.
    await tester.pump(const Duration(milliseconds: 800));

    await tester.tap(find.text('UNDO'));
    await tester.pump();
    await tester.pump();

    expect(api.patches, [
      {'id': 1, 'done': true},
      {'id': 1, 'done': false},
    ]);
    expect(controller.value.items.single.isDone, isFalse);
  });

  testWidgets('a failed tick puts the row back', (tester) async {
    // Optimistic is fine; silently wrong is not. A checkbox that reverts is a
    // task the user can see is unfinished.
    await boot(tester, [_todo()]);
    api.throws = const UnreachableFailure();

    await tester.tap(find.byKey(const Key('todos.check.1')));
    await tester.pump();
    await tester.pump();

    expect(controller.value.items.single.isDone, isFalse);
    expect(
      find.byKey(const Key('todos.undoBar')),
      findsNothing,
      reason: 'nothing was marked done, so there is nothing to undo',
    );
  });

  testWidgets('overdue items are grouped first and coloured danger', (
    tester,
  ) async {
    await boot(tester, [
      _todo(id: 1, text: 'Not due yet', due: DateTime(2026, 12, 1)),
      _todo(id: 2, text: 'Was due', due: DateTime(2026, 8, 1)),
    ]);
    await tester.tap(find.byKey(const Key('todos.segment.byDue')));
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const Key('todos.overdueHeading')), findsOneWidget);

    final overdueY = tester.getTopLeft(find.byKey(const Key('todos.row.2'))).dy;
    final laterY = tester.getTopLeft(find.byKey(const Key('todos.row.1'))).dy;
    expect(overdueY, lessThan(laterY));

    final chip = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const Key('todos.due.2')),
        matching: find.byType(Text),
      ),
    );
    expect(chip.style!.color, PsColors.danger);
  });

  testWidgets('a finished todo past its date is not overdue', (tester) async {
    // Done after the deadline is done, not late. Colouring it red is nagging
    // about work that is finished.
    await boot(tester, [
      _todo(id: 1, due: DateTime(2026, 8, 1), status: TodoStatus.done),
    ]);

    expect(find.byKey(const Key('todos.overdueHeading')), findsNothing);
  });

  testWidgets('a todo with no due date shows the add-due-date affordance', (
    tester,
  ) async {
    // The pipeline does not parse spoken deadlines into dates, so the only
    // honest thing to show where none exists is an invitation to set one.
    await boot(tester, [_todo(id: 1)]);

    expect(find.byKey(const Key('todos.addDue.1')), findsOneWidget);
    expect(find.text('add due date'), findsOneWidget);
    expect(find.byKey(const Key('todos.due.1')), findsNothing);
  });

  testWidgets('editing the label inline saves on blur', (tester) async {
    // On blur, not per keystroke: a PATCH per character is one request per
    // character, and an interrupted edit would store half a sentence.
    await boot(tester, [_todo()]);

    await tester.tap(find.byKey(const Key('todos.text.1')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const Key('todos.text.1')),
      'Send Sarah the deck',
    );
    await tester.pump();
    expect(api.patches, isEmpty, reason: 'still typing');

    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.pump();

    expect(api.patches, [
      {'id': 1, 'text': 'Send Sarah the deck'},
    ]);
  });

  testWidgets('blurring without a change sends nothing', (tester) async {
    await boot(tester, [_todo()]);
    await tester.tap(find.byKey(const Key('todos.text.1')));
    await tester.pump();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.pump();

    expect(api.patches, isEmpty);
  });

  testWidgets('a blank label is refused rather than saved', (tester) async {
    // A to-do with no text is a row nobody can act on and nobody can find
    // again to delete.
    await boot(tester, [_todo()]);
    await tester.tap(find.byKey(const Key('todos.text.1')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('todos.text.1')), '   ');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.pump();

    expect(api.patches, isEmpty);
  });

  testWidgets('a row names the note it came from', (tester) async {
    var opened = 0;
    await boot(tester, [_todo()], onOpenNote: (_) => opened++);

    expect(find.text('Open note'), findsWidgets);
    await tester.tap(find.byKey(const Key('todos.source.1')));
    await tester.pump();
    expect(opened, 1);
  });

  testWidgets(
    'BL-015-T04 a to-do is borderless at rest and outlined while editing',
    (tester) async {
      await boot(tester, [_todo()]);

      final resting = tester.widget<TextField>(
        find.byKey(const Key('todos.text.1')),
      );
      expect(resting.decoration!.enabledBorder, InputBorder.none);
      expect(resting.decoration!.contentPadding, EdgeInsets.zero);
      expect(resting.decoration!.filled, isFalse);

      await tester.tap(find.byKey(const Key('todos.text.1')));
      await tester.pump();
      final editing = tester.widget<TextField>(
        find.byKey(const Key('todos.text.1')),
      );
      final border = editing.decoration!.focusedBorder! as OutlineInputBorder;
      expect(border.borderSide.color, PsColors.accent);
      expect(border.borderSide.width, 2);
      expect(
        editing.decoration!.contentPadding,
        const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      );
      expect(editing.decoration!.filled, isTrue);
      expect(editing.decoration!.fillColor, PsColors.paper);

      await tester.enterText(
        find.byKey(const Key('todos.text.1')),
        'Send Sarah the revised deck',
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tester.pump();
      expect(api.patches, [
        {'id': 1, 'text': 'Send Sarah the revised deck'},
      ]);

      final blurred = tester.widget<TextField>(
        find.byKey(const Key('todos.text.1')),
      );
      expect(blurred.decoration!.enabledBorder, InputBorder.none);
      expect(blurred.decoration!.contentPadding, EdgeInsets.zero);
    },
  );

  testWidgets(
    'BL-016-T06 swipe-left while editing shows Deleted · UNDO, undo sends no DELETE, and the edit is not PATCHED',
    (tester) async {
      await boot(tester, [_todo(), _todo(id: 2, text: 'Second task')]);
      await tester.tap(find.byKey(const Key('todos.text.1')));
      await tester.pump();

      await tester.enterText(
        find.byKey(const Key('todos.text.1')),
        'Send Sarah the revised report',
      );
      await tester.pump();
      await swipeLeft(tester, 1);

      expect(api.patches.where((patch) => patch.containsKey('text')), isEmpty);
      expect(find.byKey(const Key('todos.deleteUndoBar')), findsOneWidget);
      expect(find.text('Deleted'), findsOneWidget);
      expect(find.text('UNDO'), findsOneWidget);
      expect(api.deleted, isEmpty);
      expect(controller.value.items.map((item) => item.id), [2]);

      await tester.pump(const Duration(milliseconds: 800));
      await tester.tap(find.text('UNDO'));
      await tester.pump();
      await tester.pump();

      expect(api.deleted, isEmpty);
      expect(controller.value.items.map((item) => item.id), [1, 2]);
      expect(controller.value.items.first.text, 'Send Sarah the report');
    },
  );

  testWidgets(
    'BL-016-T06 swipe-left reveals red and shows Deleted · UNDO; the bar closing calls DELETE',
    (tester) async {
      await boot(tester, [_todo()]);
      final dismissible = tester.widget<Dismissible>(find.byType(Dismissible));
      expect(dismissible.direction, DismissDirection.endToStart);
      final reveal = dismissible.secondaryBackground! as Container;
      expect(
        (reveal.decoration! as BoxDecoration).color,
        const Color(0xFFDC2626),
      );

      await tester.drag(find.byType(Dismissible), const Offset(-800, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byKey(const Key('todos.row.1')), findsNothing);
      expect(find.text('Deleted'), findsOneWidget);
      expect(api.deleted, isEmpty);

      // One long pump does not arm the timer: it is created on the frame
      // after the bar finishes sliding in, and only later pumps can fire it.
      for (var i = 0; i < 70; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(api.deleted, [1]);
    },
  );

  testWidgets(
    'BL-016-T06 leaving TodosScreen after swipe-left closes the UNDO SnackBar before flushing',
    (tester) async {
      await boot(tester, [_todo(), _todo(id: 2, text: 'Second task')]);
      await tester.tap(find.byKey(const Key('todos.text.1')));
      await tester.pump();
      await swipeLeft(tester, 1);
      expect(find.byKey(const Key('todos.deleteUndoBar')), findsOneWidget);

      // Navigate away from TodosScreen while the shared ScaffoldMessenger stays alive.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPsTheme(),
          home: const Scaffold(body: Text('Other screen')),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('todos.deleteUndoBar')), findsNothing);
      expect(api.deleted, [1]);
    },
  );

  testWidgets(
    'BL-021-T02 focusing a to-do shows no Delete button, and swipe-left still offers UNDO',
    (tester) async {
      await boot(tester, [_todo(), _todo(id: 2, text: 'Second task')]);
      await tester.tap(find.byKey(const Key('todos.text.1')));
      await tester.pump();

      expect(find.byKey(const Key('todos.delete.1')), findsNothing);
      final editing = tester.widget<TextField>(
        find.byKey(const Key('todos.text.1')),
      );
      expect(editing.decoration!.suffixIcon, isNull);
      expect(
        find.descendant(
          of: find.byKey(const Key('todos.text.1')),
          matching: find.text('Delete'),
        ),
        findsNothing,
      );

      await swipeLeft(tester, 1);
      expect(find.byKey(const Key('todos.deleteUndoBar')), findsOneWidget);
      expect(find.text('UNDO'), findsOneWidget);

      // The bar is still sliding in after the dismiss animation. A tap during
      // that slide misses the action.
      await tester.pump(const Duration(milliseconds: 800));
      await tester.tap(find.text('UNDO'));
      await tester.pump();
      await tester.pump();
      expect(controller.value.items.map((item) => item.id), [1, 2]);
    },
  );

  testWidgets(
    'BL-016-T07 an untagged row shows + tag and a tagged row keeps + tag; tapping it opens the picker on phone and iPad',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final work = TodoCategory(id: 2, name: 'Work', colorKey: 'terracotta');
      final personal = TodoCategory(id: 1, name: 'Personal', colorKey: 'sage');
      final items = [
        _todo(id: 1, text: 'Buy milk'),
        _todo(
          id: 3,
          text: 'Email the client',
        ).copyWith(categories: [work, personal]),
      ];
      for (final size in const [Size(320, 844), Size(768, 1024)]) {
        await tester.binding.setSurfaceSize(size);
        api = FakeTodosApi()..reply = items;
        controller = TodosController(api: api);
        addTearDown(controller.dispose);
        await controller.load();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildPsTheme(),
            home: TodosScreen(controller: controller, today: today),
          ),
        );
        await tester.pump();

        expect(find.byKey(const Key('todos.addTag.1')), findsOneWidget);
        expect(find.byKey(const Key('todos.tag.3.2')), findsOneWidget);
        expect(find.byKey(const Key('todos.addTag.3')), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.ensureVisible(find.byKey(const Key('todos.addTag.3')));
        await tester.tap(find.byKey(const Key('todos.addTag.3')));
        await tester.pumpAndSettle();
        expect(find.byType(CategoryPickerSheet), findsOneWidget);
        Navigator.of(tester.element(find.byType(CategoryPickerSheet))).pop();
        await tester.pumpAndSettle();

        await tester.ensureVisible(find.byKey(const Key('todos.tag.3.2')));
        await tester.tap(find.byKey(const Key('todos.tag.3.2')));
        await tester.pumpAndSettle();
        expect(find.byType(CategoryPickerSheet), findsOneWidget);
        Navigator.of(tester.element(find.byType(CategoryPickerSheet))).pop();
        await tester.pumpAndSettle();
      }
    },
  );

  testWidgets(
    'BL-017-T03 TodosScreen shows By source, By due date, and Done, never All',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(800, 1400));
      await boot(tester, [
        _todo(id: 1, text: 'First beta', noteId: 2, noteTitle: 'Beta'),
        _todo(id: 2, text: 'Alpha task', noteId: 1, noteTitle: 'Alpha'),
        _todo(id: 3, text: 'Loose task', noteId: null, noteTitle: ''),
        _todo(id: 4, text: 'Second beta', noteId: 2, noteTitle: 'Beta'),
        _todo(id: 5, text: 'Past due', due: DateTime(2026, 8, 1)),
        _todo(id: 6, text: 'Future due', due: DateTime(2026, 12, 1)),
      ]);

      expect(find.text('By source'), findsOneWidget);
      expect(find.text('By due date'), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
      expect(find.byKey(const Key('todos.segment.all')), findsNothing);
      expect(find.byKey(const Key('todos.segment.open')), findsNothing);

      final beta = tester
          .getTopLeft(find.byKey(const Key('todos.groupTitle.2')))
          .dy;
      final alpha = tester
          .getTopLeft(find.byKey(const Key('todos.groupTitle.1')))
          .dy;
      final general = tester
          .getTopLeft(find.byKey(const Key('todos.groupTitle.0')))
          .dy;
      expect(beta, lessThan(alpha));
      expect(alpha, lessThan(general));
      expect(find.text('Manually added tasks'), findsOneWidget);
      expect(find.text('Untitled'), findsNothing);
      expect(
        tester.getTopLeft(find.byKey(const Key('todos.row.1'))).dy,
        lessThan(tester.getTopLeft(find.byKey(const Key('todos.row.4'))).dy),
      );
      expect(find.byKey(const Key('todos.groupOpen.2')), findsOneWidget);
      expect(find.byKey(const Key('todos.groupOpen.0')), findsNothing);

      await tester.tap(find.byKey(const Key('todos.segment.byDue')));
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('todos.overdueHeading')), findsOneWidget);
      expect(find.text('overdue'), findsOneWidget);
      final heading = tester
          .getTopLeft(find.byKey(const Key('todos.overdueHeading')))
          .dy;
      final past = tester.getTopLeft(find.byKey(const Key('todos.row.5'))).dy;
      final future = tester.getTopLeft(find.byKey(const Key('todos.row.6'))).dy;
      expect(heading, lessThan(past));
      expect(past, lessThan(future));
      expect(find.byKey(const Key('todos.groupTitle.2')), findsNothing);
    },
  );

  testWidgets(
    'BL-017-T04 a sourced to-do shows an Open note pill and a standalone row omits it',
    (tester) async {
      var opened = 0;
      await boot(tester, [
        _todo(id: 1, noteId: 7, noteTitle: 'Quarterly planning'),
        _todo(id: 2, text: 'Standalone', noteId: null, noteTitle: ''),
      ], onOpenNote: (id) => opened = id);

      expect(find.text('from Quarterly planning'), findsNothing);
      expect(find.byKey(const Key('todos.source.1')), findsOneWidget);
      expect(find.byKey(const Key('todos.source.2')), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const Key('todos.source.1')),
          matching: find.byIcon(Icons.open_in_new),
        ),
        findsOneWidget,
      );
      expect(find.text('Open note'), findsWidgets);

      await tester.tap(find.byKey(const Key('todos.source.1')));
      await tester.pump();
      expect(opened, 7);
    },
  );

  testWidgets(
    'BL-017-T05 + New refuses a blank to-do, sends text due date and categories, and rolls a failed create back',
    (tester) async {
      final work = TodoCategory(id: 4, name: 'Work', colorKey: 'terracotta');
      await boot(tester, [_todo()], categories: [work]);

      await tester.tap(find.byKey(const Key('todos.add')));
      await tester.pumpAndSettle();
      final blank = tester.widget<TextButton>(
        find.byKey(const Key('todos.add.submit')),
      );
      expect(blank.onPressed, isNull);
      await tester.tap(find.byKey(const Key('todos.add.submit')));
      await tester.pump();
      expect(find.byKey(const Key('todos.add.error')), findsNothing);
      expect(api.creates, isEmpty);
      expect(find.byKey(const Key('todos.add.text')), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('todos.add.text')),
        'Buy stamps',
      );
      await tester.tap(find.byKey(const Key('todos.add.category.4')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('todos.add.due')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('20').last);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('todos.add.submit')));
      await tester.pumpAndSettle();

      expect(api.creates, hasLength(1));
      expect(api.creates.single['text'], 'Buy stamps');
      expect(api.creates.single['category_ids'], [4]);
      final due = api.creates.single['due_date'] as DateTime;
      expect(due.day, 20);
      expect(find.text('Buy stamps'), findsOneWidget);
      expect(find.byKey(const Key('todos.add.text')), findsNothing);

      api.createError = const ServerFailure(
        'The server had a problem handling that.',
      );
      await tester.tap(find.byKey(const Key('todos.add')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('todos.add.text')),
        'Keep this text',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('todos.add.submit')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Keep this text'), findsNothing);
      expect(find.text('Could not add to-do'), findsOneWidget);
      expect(find.byKey(const Key('todos.staleNotice')), findsNothing);
      expect(find.byKey(const Key('todos.add.text')), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration.zero);
    },
  );

  testWidgets(
    'BL-017-T05 creating a to-do on Done switches to By due date and shows it',
    (tester) async {
      await boot(tester, [
        _todo(id: 1, text: 'Finished', status: TodoStatus.done),
      ]);
      controller.setFilter(TodoFilter.done);
      await tester.pump();
      await tester.pump();
      expect(find.text('Finished'), findsOneWidget);

      await tester.tap(find.byKey(const Key('todos.add')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('todos.add.text')),
        'Call Sam',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('todos.add.submit')));
      await tester.pumpAndSettle();

      expect(controller.value.filter, TodoFilter.byDue);
      expect(find.text('Call Sam'), findsOneWidget);
      expect(find.text('Finished'), findsNothing);
    },
  );

  testWidgets(
    'BL-019-T03 Add task is gray when empty, orange with black text when filled, and one tap creates one optimistic row',
    (tester) async {
      await boot(tester, [_todo(id: 1, text: 'Already here')]);

      await tester.tap(find.byKey(const Key('todos.add')));
      await tester.pumpAndSettle();

      Color? fill(TextButton button) {
        final states = button.onPressed == null
            ? const <WidgetState>{WidgetState.disabled}
            : const <WidgetState>{};
        return button.style?.backgroundColor?.resolve(states);
      }

      TextButton submit() =>
          tester.widget<TextButton>(find.byKey(const Key('todos.add.submit')));

      expect(submit().onPressed, isNull);
      expect(fill(submit()), PsColors.line2);
      expect(find.text('Add task'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('todos.add.text')), '   ');
      await tester.pump();
      expect(submit().onPressed, isNull);
      expect(fill(submit()), PsColors.line2);

      await tester.enterText(
        find.byKey(const Key('todos.add.text')),
        'Call Sam',
      );
      await tester.pump();
      final enabled = submit();
      expect(enabled.onPressed, isNotNull);
      expect(fill(enabled), PsColors.accent);
      expect(
        enabled.style?.foregroundColor?.resolve(const <WidgetState>{}),
        PsColors.ink,
      );
      final label = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const Key('todos.add.submit')),
          matching: find.text('Add task'),
        ),
      );
      expect(label.textAlign, TextAlign.center);
      expect(label.style?.color, PsColors.ink);
      expect(label.style?.fontWeight, FontWeight.w600);

      api.createHold = Completer<void>();
      enabled.onPressed!.call();
      enabled.onPressed!.call();
      await tester.pumpAndSettle();

      expect(api.creates, hasLength(1));
      expect(find.byKey(const Key('todos.add.text')), findsNothing);
      expect(find.text('Adding…'), findsOneWidget);
      final pending = controller.value.items
          .where((item) => item.text == 'Call Sam')
          .single;
      expect(pending.id, lessThan(0));
      expect(controller.isPendingCreate(pending.id), isTrue);
      final check = tester.widget<InkWell>(
        find.descendant(
          of: find.byKey(Key('todos.check.${pending.id}')),
          matching: find.byType(InkWell),
        ),
      );
      expect(check.onTap, isNull);
      final field = tester.widget<TextField>(
        find.byKey(Key('todos.text.${pending.id}')),
      );
      expect(field.readOnly, isTrue);

      await tester.tap(find.byKey(Key('todos.addTag.${pending.id}')));
      await tester.pump();
      expect(find.byType(CategoryPickerSheet), findsNothing);
      expect(api.patches, isEmpty);

      api.createHold!.complete();
      await tester.pump();
      await tester.pump();

      expect(find.text('Adding…'), findsNothing);
      expect(find.text('Call Sam'), findsOneWidget);
      expect(
        controller.value.items
            .where((item) => item.text == 'Call Sam')
            .single
            .id,
        greaterThan(0),
      );
      expect(api.creates, hasLength(1));

      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration.zero);
    },
  );

  testWidgets(
    'BL-019-T04 TodosScreen By source renders Manually added tasks for standalone to-dos',
    (tester) async {
      await boot(tester, [
        _todo(id: 1, text: 'From a note', noteId: 2, noteTitle: 'Beta'),
        _todo(id: 2, text: 'Loose task', noteId: null, noteTitle: ''),
      ]);

      expect(find.text('Manually added tasks'), findsOneWidget);
      expect(find.text('General tasks'), findsNothing);
      expect(find.text('General Tasks'), findsNothing);
      expect(find.text('Beta'), findsOneWidget);
    },
  );
}
