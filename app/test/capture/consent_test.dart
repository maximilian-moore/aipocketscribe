/// The consent rule, checked at the layer that actually stops a recording
/// leaving the phone (MA-07).
///
/// A meeting reaching the outbox is the moment consent stops being a promise
/// about the UI and becomes a fact about the data: the outbox is what the
/// upload worker drains, so a row in it is a recording on its way to a server.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/db/tables.dart';

late PsDatabase db;

LocalRecordingsCompanion _meeting({DateTime? consentAt}) =>
    LocalRecordingsCompanion.insert(
      uid: 'm1',
      mode: RecordingMode.meeting,
      startedAt: DateTime.utc(2026, 9, 3, 12),
      filePath: '/tmp/m1.pcm',
      consentAt: Value(consentAt),
    );

void main() {
  setUp(() => db = PsDatabase.memory());
  tearDown(() => db.close());

  test('a meeting row without consentAt is never uploaded', () async {
    // "Never uploaded" is enforced by the row never existing. The upload
    // worker drains the outbox, so a meeting that cannot be stored cannot be
    // sent — there is no window in which one exists un-consented and something
    // downstream has to remember to check.
    await expectLater(
      db.localRecordingsDao.enqueue(_meeting()),
      throwsA(isA<StateError>()),
    );
    expect(await db.localRecordingsDao.byUid('m1'), isNull);
    expect(await db.localRecordingsDao.nextPending(), isNull);
    expect(await db.localRecordingsDao.pendingCount(), 0);
  });

  test('and not by going around the DAO either', () async {
    // The DAO is one guard. Anything holding the database can insert directly,
    // so the rule is also a constraint on the table.
    await expectLater(
      db.into(db.localRecordings).insert(_meeting()),
      throwsA(anything),
    );
    expect(await db.localRecordingsDao.nextPending(), isNull);
  });

  test('nor by clearing consent after the fact', () async {
    await db.localRecordingsDao.enqueue(
      _meeting(consentAt: DateTime.utc(2026, 9, 3, 11, 59)),
    );
    await expectLater(
      (db.update(db.localRecordings)..where((r) => r.uid.equals('m1'))).write(
        const LocalRecordingsCompanion(consentAt: Value(null)),
      ),
      throwsA(anything),
    );
    expect((await db.localRecordingsDao.byUid('m1'))!.consentAt, isNotNull);
  });

  test('a consented meeting is queued normally', () async {
    // The gate refuses one thing and one thing only. A meeting somebody agreed
    // to has to go through without ceremony.
    await db.localRecordingsDao.enqueue(
      _meeting(consentAt: DateTime.utc(2026, 9, 3, 11, 59)),
    );
    final next = await db.localRecordingsDao.nextPending();
    expect(next!.uid, 'm1');
    expect(next.consentAt, isNotNull);
  });

  test('a quick note needs no consent, and gets none', () async {
    // A quick note lasts exactly as long as a thumb is on the button, so it
    // cannot become a recording of a room that was never asked. Stamping one
    // with a consent it never collected would make the column meaningless.
    await db.localRecordingsDao.enqueue(
      LocalRecordingsCompanion.insert(
        uid: 'q1',
        mode: RecordingMode.quicknote,
        startedAt: DateTime.utc(2026, 9, 3, 12),
        filePath: '/tmp/q1.pcm',
      ),
    );
    expect((await db.localRecordingsDao.byUid('q1'))!.consentAt, isNull);
  });
}
