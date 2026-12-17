import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/todos_api.dart';
import 'package:pocketscribe/features/account/account_screen.dart';
import 'package:pocketscribe/theme/theme.dart';

class _Categories implements TodoCategoryApi {
  _Categories(this.rows);

  List<TodoCategory> rows;
  int nextId = 10;

  @override
  Future<List<TodoCategory>> listCategories() async => rows;

  @override
  Future<TodoCategory> createCategory(
    String name, {
    String colorKey = 'slate',
  }) async {
    final created = TodoCategory(
      id: nextId++,
      name: name,
      colorKey: colorKey,
      position: rows.length,
    );
    rows = [...rows, created];
    return created;
  }

  @override
  Future<TodoCategory> updateCategory(
    int id, {
    String? name,
    String? colorKey,
  }) async {
    rows = [
      for (final row in rows)
        if (row.id == id)
          TodoCategory(
            id: row.id,
            name: name ?? row.name,
            colorKey: colorKey ?? row.colorKey,
            position: row.position,
          )
        else
          row,
    ];
    return rows.firstWhere((row) => row.id == id);
  }

  @override
  Future<void> deleteCategory(int id) async {
    rows = [
      for (final row in rows)
        if (row.id != id) row,
    ];
  }

  @override
  Future<int> backfillCategories() async => 2;
}

void main() {
  testWidgets(
    'BL-013-T11 categories can be renamed, added up to 3, and deleted with a confirm',
    (tester) async {
      final api = _Categories([
        const TodoCategory(id: 1, name: 'Private', colorKey: 'sage'),
        const TodoCategory(
          id: 2,
          name: 'Work',
          colorKey: 'terracotta',
          position: 1,
        ),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPsTheme(),
          home: AccountScreen(
            email: 'alex@example.com',
            origin: 'https://scribe.example',
            devices: () async => const [],
            pendingCount: () async => 0,
            categoriesApi: api,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('account.categories')), findsOneWidget);
      expect(find.text('Private'), findsOneWidget);
      expect(find.text('Work'), findsOneWidget);
      expect(
        find.byKey(const Key('account.category.backfill')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('account.category.add')), findsOneWidget);

      await tester.tap(find.byKey(const Key('account.category.rename.1')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('account.category.nameField')),
        'Personal',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('account.category.save')));
      await tester.pumpAndSettle();
      expect(find.text('Personal'), findsOneWidget);

      await tester.tap(find.byKey(const Key('account.category.add')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('account.category.nameField')),
        'Family',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('account.category.save')));
      await tester.pumpAndSettle();
      expect(find.text('Family'), findsOneWidget);
      expect(find.text('3 / 5'), findsOneWidget);
      expect(find.byKey(const Key('account.category.add')), findsOneWidget);
      expect(find.byKey(const Key('account.category.cap')), findsNothing);

      await tester.tap(find.byKey(const Key('account.category.delete.10')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('account.category.confirmDelete')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const Key('account.category.confirmDeleteYes')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Family'), findsNothing);

      await tester.tap(find.byKey(const Key('account.category.delete.1')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('account.category.confirmDeleteYes')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('account.category.delete.2')), findsNothing);
      expect(find.text('Work'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration.zero);
    },
  );

  testWidgets('BL-015-T09 categories stop at 5 and offer the plum swatch', (
    tester,
  ) async {
    final api = _Categories([
      const TodoCategory(id: 1, name: 'Private', colorKey: 'sage'),
      const TodoCategory(
        id: 2,
        name: 'Work',
        colorKey: 'terracotta',
        position: 1,
      ),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPsTheme(),
        home: AccountScreen(
          email: 'alex@example.com',
          origin: 'https://scribe.example',
          devices: () async => const [],
          pendingCount: () async => 0,
          categoriesApi: api,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('2 / 5'), findsOneWidget);
    expect(find.text('+ Add category (2/5)'), findsOneWidget);

    await tester.tap(find.byKey(const Key('account.category.add')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('account.category.color.plum')),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    for (final name in ['Family', 'Health', 'Errands']) {
      await tester.tap(find.byKey(const Key('account.category.add')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('account.category.nameField')),
        name,
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('account.category.save')));
      await tester.pumpAndSettle();
    }

    expect(find.text('5 / 5'), findsOneWidget);
    expect(find.text('Maximum of 5 categories reached'), findsOneWidget);
    expect(find.byKey(const Key('account.category.add')), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(Duration.zero);
  });
}
