import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/notes_api.dart';
import 'package:pocketscribe/api/todos_api.dart';
import 'package:pocketscribe/features/todos/todos_controller.dart';
import 'package:pocketscribe/features/todos/todos_screen.dart';
import 'package:pocketscribe/theme/theme.dart';
import 'package:pocketscribe/theme/tokens.dart';

class _Api implements TodosApi {
  _Api(this.reply, this.categories);

  List<TodoItem> reply;
  List<TodoCategory> categories;
  Completer<void>? gate;
  Object? categoryError;
  final List<List<int>> sets = [];
  TodoItem Function(TodoItem todo, List<int> ids)? savedAs;

  @override
  Future<List<TodoItem>> list({TodoFilter filter = TodoFilter.bySource}) async {
    return [
      for (final item in reply)
        if (filter.isDoneList == item.isDone) item,
    ];
  }

  @override
  Future<TodoItem> create({
    required String text,
    DateTime? dueDate,
    List<int>? categoryIds,
  }) => throw UnimplementedError();

  @override
  Future<List<TodoCategory>> listCategories() async => categories;

  @override
  Future<TodoItem> setCategories(TodoItem todo, List<int> categoryIds) async {
    sets.add(categoryIds);
    final pending = gate;
    if (pending != null) await pending.future;
    if (categoryError != null) throw categoryError!;
    final chosen =
        savedAs?.call(todo, categoryIds) ??
        todo.copyWith(
          categories: [
            for (final id in categoryIds)
              categories.firstWhere((category) => category.id == id),
          ],
        );
    return chosen;
  }

  @override
  Future<TodoItem> setDone(TodoItem todo, {required bool done}) async =>
      todo.copyWith(status: done ? TodoStatus.done : TodoStatus.open);

  @override
  Future<TodoItem> setDueDate(TodoItem todo, DateTime? due) async =>
      todo.copyWith(dueDate: due);

  @override
  Future<TodoItem> setText(TodoItem todo, String text) async =>
      todo.copyWith(text: text);

  @override
  Future<TodoCategory> createCategory(
    String name, {
    String colorKey = 'slate',
  }) => throw UnimplementedError();

  @override
  Future<void> deleteCategory(int id) => throw UnimplementedError();

  @override
  Future<TodoCategory> updateCategory(
    int id, {
    String? name,
    String? colorKey,
  }) => throw UnimplementedError();

  @override
  Future<int> backfillCategories() => throw UnimplementedError();

  @override
  Future<void> delete(int id) async {}
}

TodoCategory _cat(int id, String name, String color, {int position = 0}) =>
    TodoCategory(id: id, name: name, colorKey: color, position: position);

TodoItem _todo({
  required int id,
  required String text,
  TodoStatus status = TodoStatus.open,
  DateTime? due,
  List<TodoCategory> categories = const [],
  String noteTitle = 'Sprint Sync',
}) => TodoItem(
  id: id,
  text: text,
  owner: '',
  status: status,
  dueDate: due,
  dueFromTranscript: false,
  noteId: 7,
  noteTitle: noteTitle,
  noteMode: RecordingKind.meeting,
  categories: categories,
);

void main() {
  final today = DateTime(2026, 9, 4);

  Future<TodosController> boot(
    WidgetTester tester,
    _Api api, {
    Size surface = const Size(800, 900),
  }) async {
    await tester.binding.setSurfaceSize(surface);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = TodosController(api: api);
    addTearDown(controller.dispose);
    await controller.load();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPsTheme(),
        home: TodosScreen(controller: controller, today: today),
      ),
    );
    await tester.pump();
    return controller;
  }

  testWidgets(
    'BL-013-T08 the check target is 48dp, 12dp from the text, and tags wrap at 320px',
    (tester) async {
      final work = _cat(2, 'A very long category name', 'terracotta');
      final api = _Api(
        [
          _todo(
            id: 1,
            text: 'Send the quarterly roadmap draft to the design team',
            due: DateTime(2026, 4, 12),
            categories: [work],
            noteTitle: 'Sprint planning session notes',
          ),
        ],
        [work],
      );
      await boot(tester, api, surface: const Size(320, 800));

      final check = tester.getSize(find.byKey(const Key('todos.check.1')));
      expect(check.width, greaterThanOrEqualTo(PsSizes.minTouchTarget));
      expect(check.height, greaterThanOrEqualTo(PsSizes.minTouchTarget));

      final gap = tester.widget<SizedBox>(find.byKey(const Key('todos.gap.1')));
      expect(gap.width, greaterThanOrEqualTo(12));

      final card = tester.widget<Container>(
        find.byKey(const Key('todos.card.1')),
      );
      expect(card.padding, const EdgeInsets.fromLTRB(12, 14, 16, 14));
      expect(find.byKey(const Key('todos.tag.1.2')), findsOneWidget);
      expect(find.byKey(const Key('todos.due.1')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration.zero);
    },
  );

  testWidgets(
    'BL-013-T09 the category row sits under Open/Done/All and combines with it',
    (tester) async {
      final private = _cat(1, 'Private', 'sage');
      final work = _cat(2, 'Work', 'terracotta', position: 1);
      final api = _Api(
        [
          _todo(id: 1, text: 'Email the client', categories: [work]),
          _todo(
            id: 2,
            text: 'Buy milk',
            status: TodoStatus.done,
            categories: [private],
          ),
          _todo(id: 3, text: 'Untagged errand'),
        ],
        [private, work],
      );
      await boot(tester, api);

      final segmentBottom = tester
          .getBottomLeft(find.byKey(const Key('todos.segment.bySource')))
          .dy;
      final filterTop = tester
          .getTopLeft(find.byKey(const Key('todos.categoryFilters')))
          .dy;
      expect(filterTop, greaterThan(segmentBottom - 1));
      expect(find.byKey(const Key('todos.categoryFilter.all')), findsOneWidget);
      expect(find.byKey(const Key('todos.categoryFilter.1')), findsOneWidget);
      expect(find.byKey(const Key('todos.categoryFilter.2')), findsOneWidget);
      expect(
        find.byKey(const Key('todos.categoryFilter.unassigned')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('todos.categoryFilter.2')));
      await tester.pump();
      expect(find.byKey(const Key('todos.row.1')), findsOneWidget);
      expect(find.byKey(const Key('todos.row.2')), findsNothing);
      expect(find.byKey(const Key('todos.row.3')), findsNothing);

      await tester.tap(find.byKey(const Key('todos.segment.done')));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('todos.row.1')), findsNothing);
      expect(find.text('No done to-dos in Work'), findsOneWidget);

      await tester.tap(find.byKey(const Key('todos.showAllCategories')));
      await tester.pump();
      expect(find.byKey(const Key('todos.row.2')), findsOneWidget);
      expect(find.byKey(const Key('todos.row.1')), findsNothing);

      await tester.tap(find.byKey(const Key('todos.categoryFilter.1')));
      await tester.pump();
      expect(find.byKey(const Key('todos.row.2')), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration.zero);
    },
  );

  testWidgets(
    'BL-013-T10 the picker saves at once, keeps the server categories, and reverts on failure',
    (tester) async {
      final private = _cat(1, 'Private', 'sage');
      final work = _cat(2, 'Work', 'terracotta', position: 1);
      final family = _cat(3, 'Family', 'ochre', position: 2);
      final api = _Api(
        [_todo(id: 1, text: 'Renew the passport')],
        [private, work, family],
      );
      api.savedAs = (todo, ids) => todo.copyWith(
        categories: [
          for (final id in ids)
            TodoCategory(
              id: id,
              name:
                  '${api.categories.firstWhere((c) => c.id == id).name} saved',
              colorKey: 'sage',
            ),
        ],
      );
      final controller = await boot(tester, api);

      await tester.tap(find.byKey(const Key('todos.addTag.1')));
      await tester.pumpAndSettle();
      expect(find.byType(CategoryPickerSheet), findsOneWidget);

      await tester.tap(find.byKey(const Key('todos.picker.cat.2')));
      await tester.pump();
      await tester.pump();
      expect(find.text('Work saved'), findsOneWidget);
      expect(api.sets.single, [2]);

      await tester.tap(find.byKey(const Key('todos.picker.cat.1')));
      await tester.pump();
      await tester.pump();
      expect(api.sets.last, [2, 1]);

      api.gate = Completer<void>();
      api.categoryError = Exception('offline');
      await tester.tap(find.byKey(const Key('todos.picker.cat.3')));
      await tester.pump();
      expect(find.text('Family'), findsWidgets);

      api.gate!.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text('Family saved'), findsNothing);
      expect(find.byKey(const Key('todos.categoryError')), findsOneWidget);
      expect(controller.value.items.single.categories.map((c) => c.id), [2, 1]);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration.zero);
    },
  );
}
