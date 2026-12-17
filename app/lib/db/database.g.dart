// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'database.dart';

// ignore_for_file: type=lint
class $LocalRecordingsTable extends LocalRecordings
    with TableInfo<$LocalRecordingsTable, LocalRecording> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LocalRecordingsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _uidMeta = const VerificationMeta('uid');
  @override
  late final GeneratedColumn<String> uid = GeneratedColumn<String>(
    'uid',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  @override
  late final GeneratedColumnWithTypeConverter<RecordingMode, String> mode =
      GeneratedColumn<String>(
        'mode',
        aliasedName,
        false,
        type: DriftSqlType.string,
        requiredDuringInsert: true,
      ).withConverter<RecordingMode>($LocalRecordingsTable.$convertermode);
  static const VerificationMeta _startedAtMeta = const VerificationMeta(
    'startedAt',
  );
  @override
  late final GeneratedColumn<DateTime> startedAt = GeneratedColumn<DateTime>(
    'started_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _durationSMeta = const VerificationMeta(
    'durationS',
  );
  @override
  late final GeneratedColumn<int> durationS = GeneratedColumn<int>(
    'duration_s',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _filePathMeta = const VerificationMeta(
    'filePath',
  );
  @override
  late final GeneratedColumn<String> filePath = GeneratedColumn<String>(
    'file_path',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _bytesTotalMeta = const VerificationMeta(
    'bytesTotal',
  );
  @override
  late final GeneratedColumn<int> bytesTotal = GeneratedColumn<int>(
    'bytes_total',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _chunksTotalMeta = const VerificationMeta(
    'chunksTotal',
  );
  @override
  late final GeneratedColumn<int> chunksTotal = GeneratedColumn<int>(
    'chunks_total',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _chunksAckedMeta = const VerificationMeta(
    'chunksAcked',
  );
  @override
  late final GeneratedColumn<int> chunksAcked = GeneratedColumn<int>(
    'chunks_acked',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  @override
  late final GeneratedColumnWithTypeConverter<RecordingState, String> state =
      GeneratedColumn<String>(
        'state',
        aliasedName,
        false,
        type: DriftSqlType.string,
        requiredDuringInsert: false,
        defaultValue: Constant(RecordingState.queued.name),
      ).withConverter<RecordingState>($LocalRecordingsTable.$converterstate);
  static const VerificationMeta _consentAtMeta = const VerificationMeta(
    'consentAt',
  );
  @override
  late final GeneratedColumn<DateTime> consentAt = GeneratedColumn<DateTime>(
    'consent_at',
    aliasedName,
    true,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _lastErrorMeta = const VerificationMeta(
    'lastError',
  );
  @override
  late final GeneratedColumn<String> lastError = GeneratedColumn<String>(
    'last_error',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _attemptCountMeta = const VerificationMeta(
    'attemptCount',
  );
  @override
  late final GeneratedColumn<int> attemptCount = GeneratedColumn<int>(
    'attempt_count',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _captureSourceMeta = const VerificationMeta(
    'captureSource',
  );
  @override
  late final GeneratedColumn<String> captureSource = GeneratedColumn<String>(
    'capture_source',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _peakLevelMeta = const VerificationMeta(
    'peakLevel',
  );
  @override
  late final GeneratedColumn<double> peakLevel = GeneratedColumn<double>(
    'peak_level',
    aliasedName,
    false,
    type: DriftSqlType.double,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _deletionAccountMeta = const VerificationMeta(
    'deletionAccount',
  );
  @override
  late final GeneratedColumn<String> deletionAccount = GeneratedColumn<String>(
    'deletion_account',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _noteIdMeta = const VerificationMeta('noteId');
  @override
  late final GeneratedColumn<int> noteId = GeneratedColumn<int>(
    'note_id',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    uid,
    mode,
    startedAt,
    durationS,
    filePath,
    bytesTotal,
    chunksTotal,
    chunksAcked,
    state,
    consentAt,
    lastError,
    attemptCount,
    captureSource,
    peakLevel,
    deletionAccount,
    noteId,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'local_recordings';
  @override
  VerificationContext validateIntegrity(
    Insertable<LocalRecording> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('uid')) {
      context.handle(
        _uidMeta,
        uid.isAcceptableOrUnknown(data['uid']!, _uidMeta),
      );
    } else if (isInserting) {
      context.missing(_uidMeta);
    }
    if (data.containsKey('started_at')) {
      context.handle(
        _startedAtMeta,
        startedAt.isAcceptableOrUnknown(data['started_at']!, _startedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_startedAtMeta);
    }
    if (data.containsKey('duration_s')) {
      context.handle(
        _durationSMeta,
        durationS.isAcceptableOrUnknown(data['duration_s']!, _durationSMeta),
      );
    }
    if (data.containsKey('file_path')) {
      context.handle(
        _filePathMeta,
        filePath.isAcceptableOrUnknown(data['file_path']!, _filePathMeta),
      );
    } else if (isInserting) {
      context.missing(_filePathMeta);
    }
    if (data.containsKey('bytes_total')) {
      context.handle(
        _bytesTotalMeta,
        bytesTotal.isAcceptableOrUnknown(data['bytes_total']!, _bytesTotalMeta),
      );
    }
    if (data.containsKey('chunks_total')) {
      context.handle(
        _chunksTotalMeta,
        chunksTotal.isAcceptableOrUnknown(
          data['chunks_total']!,
          _chunksTotalMeta,
        ),
      );
    }
    if (data.containsKey('chunks_acked')) {
      context.handle(
        _chunksAckedMeta,
        chunksAcked.isAcceptableOrUnknown(
          data['chunks_acked']!,
          _chunksAckedMeta,
        ),
      );
    }
    if (data.containsKey('consent_at')) {
      context.handle(
        _consentAtMeta,
        consentAt.isAcceptableOrUnknown(data['consent_at']!, _consentAtMeta),
      );
    }
    if (data.containsKey('last_error')) {
      context.handle(
        _lastErrorMeta,
        lastError.isAcceptableOrUnknown(data['last_error']!, _lastErrorMeta),
      );
    }
    if (data.containsKey('attempt_count')) {
      context.handle(
        _attemptCountMeta,
        attemptCount.isAcceptableOrUnknown(
          data['attempt_count']!,
          _attemptCountMeta,
        ),
      );
    }
    if (data.containsKey('capture_source')) {
      context.handle(
        _captureSourceMeta,
        captureSource.isAcceptableOrUnknown(
          data['capture_source']!,
          _captureSourceMeta,
        ),
      );
    }
    if (data.containsKey('peak_level')) {
      context.handle(
        _peakLevelMeta,
        peakLevel.isAcceptableOrUnknown(data['peak_level']!, _peakLevelMeta),
      );
    }
    if (data.containsKey('deletion_account')) {
      context.handle(
        _deletionAccountMeta,
        deletionAccount.isAcceptableOrUnknown(
          data['deletion_account']!,
          _deletionAccountMeta,
        ),
      );
    }
    if (data.containsKey('note_id')) {
      context.handle(
        _noteIdMeta,
        noteId.isAcceptableOrUnknown(data['note_id']!, _noteIdMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {uid};
  @override
  LocalRecording map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LocalRecording(
      uid: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}uid'],
      )!,
      mode: $LocalRecordingsTable.$convertermode.fromSql(
        attachedDatabase.typeMapping.read(
          DriftSqlType.string,
          data['${effectivePrefix}mode'],
        )!,
      ),
      startedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}started_at'],
      )!,
      durationS: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}duration_s'],
      )!,
      filePath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}file_path'],
      )!,
      bytesTotal: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}bytes_total'],
      )!,
      chunksTotal: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}chunks_total'],
      )!,
      chunksAcked: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}chunks_acked'],
      )!,
      state: $LocalRecordingsTable.$converterstate.fromSql(
        attachedDatabase.typeMapping.read(
          DriftSqlType.string,
          data['${effectivePrefix}state'],
        )!,
      ),
      consentAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}consent_at'],
      ),
      lastError: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}last_error'],
      ),
      attemptCount: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}attempt_count'],
      )!,
      captureSource: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}capture_source'],
      )!,
      peakLevel: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}peak_level'],
      )!,
      deletionAccount: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}deletion_account'],
      ),
      noteId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}note_id'],
      ),
    );
  }

  @override
  $LocalRecordingsTable createAlias(String alias) {
    return $LocalRecordingsTable(attachedDatabase, alias);
  }

  static JsonTypeConverter2<RecordingMode, String, String> $convertermode =
      const EnumNameConverter<RecordingMode>(RecordingMode.values);
  static JsonTypeConverter2<RecordingState, String, String> $converterstate =
      const EnumNameConverter<RecordingState>(RecordingState.values);
}

class LocalRecording extends DataClass implements Insertable<LocalRecording> {
  final String uid;
  final RecordingMode mode;
  final DateTime startedAt;
  final int durationS;

  /// The local PCM file. The durable copy: it is complete on disk before the
  /// first byte is uploaded, so a network failure can never cost audio.
  final String filePath;
  final int bytesTotal;
  final int chunksTotal;

  /// The resume point — how many chunks the server has acknowledged. Advanced
  /// only after a 2xx, so it is crash-safe by construction.
  final int chunksAcked;
  final RecordingState state;

  /// When the user agreed to record a meeting. Non-null is a **precondition**
  /// for a meeting row existing at all — see `LocalRecordingsDao.enqueue`.
  final DateTime? consentAt;
  final String? lastError;
  final int attemptCount;

  /// Which audio source actually opened — `mic`, `voiceRecognition`, or one of
  /// those noting which failure it followed. Empty when the capture predates
  /// MA-24 or never opened at all.
  ///
  /// Kept with the recording rather than only shown live, because the question
  /// it answers ("was the microphone working when this was made?") is normally
  /// asked afterwards, about a recording that has already turned out to be
  /// empty.
  final String captureSource;

  /// The loudest input level seen while recording, 0..1. Zero means every
  /// sample was digital silence — which is a different failure from no audio
  /// at all, and has a different cause.
  final double peakLevel;

  /// The origin and account allowed to retry an outstanding cancellation.
  final String? deletionAccount;

  /// Set once the server confirms the note exists.
  final int? noteId;
  const LocalRecording({
    required this.uid,
    required this.mode,
    required this.startedAt,
    required this.durationS,
    required this.filePath,
    required this.bytesTotal,
    required this.chunksTotal,
    required this.chunksAcked,
    required this.state,
    this.consentAt,
    this.lastError,
    required this.attemptCount,
    required this.captureSource,
    required this.peakLevel,
    this.deletionAccount,
    this.noteId,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['uid'] = Variable<String>(uid);
    {
      map['mode'] = Variable<String>(
        $LocalRecordingsTable.$convertermode.toSql(mode),
      );
    }
    map['started_at'] = Variable<DateTime>(startedAt);
    map['duration_s'] = Variable<int>(durationS);
    map['file_path'] = Variable<String>(filePath);
    map['bytes_total'] = Variable<int>(bytesTotal);
    map['chunks_total'] = Variable<int>(chunksTotal);
    map['chunks_acked'] = Variable<int>(chunksAcked);
    {
      map['state'] = Variable<String>(
        $LocalRecordingsTable.$converterstate.toSql(state),
      );
    }
    if (!nullToAbsent || consentAt != null) {
      map['consent_at'] = Variable<DateTime>(consentAt);
    }
    if (!nullToAbsent || lastError != null) {
      map['last_error'] = Variable<String>(lastError);
    }
    map['attempt_count'] = Variable<int>(attemptCount);
    map['capture_source'] = Variable<String>(captureSource);
    map['peak_level'] = Variable<double>(peakLevel);
    if (!nullToAbsent || deletionAccount != null) {
      map['deletion_account'] = Variable<String>(deletionAccount);
    }
    if (!nullToAbsent || noteId != null) {
      map['note_id'] = Variable<int>(noteId);
    }
    return map;
  }

  LocalRecordingsCompanion toCompanion(bool nullToAbsent) {
    return LocalRecordingsCompanion(
      uid: Value(uid),
      mode: Value(mode),
      startedAt: Value(startedAt),
      durationS: Value(durationS),
      filePath: Value(filePath),
      bytesTotal: Value(bytesTotal),
      chunksTotal: Value(chunksTotal),
      chunksAcked: Value(chunksAcked),
      state: Value(state),
      consentAt: consentAt == null && nullToAbsent
          ? const Value.absent()
          : Value(consentAt),
      lastError: lastError == null && nullToAbsent
          ? const Value.absent()
          : Value(lastError),
      attemptCount: Value(attemptCount),
      captureSource: Value(captureSource),
      peakLevel: Value(peakLevel),
      deletionAccount: deletionAccount == null && nullToAbsent
          ? const Value.absent()
          : Value(deletionAccount),
      noteId: noteId == null && nullToAbsent
          ? const Value.absent()
          : Value(noteId),
    );
  }

  factory LocalRecording.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LocalRecording(
      uid: serializer.fromJson<String>(json['uid']),
      mode: $LocalRecordingsTable.$convertermode.fromJson(
        serializer.fromJson<String>(json['mode']),
      ),
      startedAt: serializer.fromJson<DateTime>(json['startedAt']),
      durationS: serializer.fromJson<int>(json['durationS']),
      filePath: serializer.fromJson<String>(json['filePath']),
      bytesTotal: serializer.fromJson<int>(json['bytesTotal']),
      chunksTotal: serializer.fromJson<int>(json['chunksTotal']),
      chunksAcked: serializer.fromJson<int>(json['chunksAcked']),
      state: $LocalRecordingsTable.$converterstate.fromJson(
        serializer.fromJson<String>(json['state']),
      ),
      consentAt: serializer.fromJson<DateTime?>(json['consentAt']),
      lastError: serializer.fromJson<String?>(json['lastError']),
      attemptCount: serializer.fromJson<int>(json['attemptCount']),
      captureSource: serializer.fromJson<String>(json['captureSource']),
      peakLevel: serializer.fromJson<double>(json['peakLevel']),
      deletionAccount: serializer.fromJson<String?>(json['deletionAccount']),
      noteId: serializer.fromJson<int?>(json['noteId']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'uid': serializer.toJson<String>(uid),
      'mode': serializer.toJson<String>(
        $LocalRecordingsTable.$convertermode.toJson(mode),
      ),
      'startedAt': serializer.toJson<DateTime>(startedAt),
      'durationS': serializer.toJson<int>(durationS),
      'filePath': serializer.toJson<String>(filePath),
      'bytesTotal': serializer.toJson<int>(bytesTotal),
      'chunksTotal': serializer.toJson<int>(chunksTotal),
      'chunksAcked': serializer.toJson<int>(chunksAcked),
      'state': serializer.toJson<String>(
        $LocalRecordingsTable.$converterstate.toJson(state),
      ),
      'consentAt': serializer.toJson<DateTime?>(consentAt),
      'lastError': serializer.toJson<String?>(lastError),
      'attemptCount': serializer.toJson<int>(attemptCount),
      'captureSource': serializer.toJson<String>(captureSource),
      'peakLevel': serializer.toJson<double>(peakLevel),
      'deletionAccount': serializer.toJson<String?>(deletionAccount),
      'noteId': serializer.toJson<int?>(noteId),
    };
  }

  LocalRecording copyWith({
    String? uid,
    RecordingMode? mode,
    DateTime? startedAt,
    int? durationS,
    String? filePath,
    int? bytesTotal,
    int? chunksTotal,
    int? chunksAcked,
    RecordingState? state,
    Value<DateTime?> consentAt = const Value.absent(),
    Value<String?> lastError = const Value.absent(),
    int? attemptCount,
    String? captureSource,
    double? peakLevel,
    Value<String?> deletionAccount = const Value.absent(),
    Value<int?> noteId = const Value.absent(),
  }) => LocalRecording(
    uid: uid ?? this.uid,
    mode: mode ?? this.mode,
    startedAt: startedAt ?? this.startedAt,
    durationS: durationS ?? this.durationS,
    filePath: filePath ?? this.filePath,
    bytesTotal: bytesTotal ?? this.bytesTotal,
    chunksTotal: chunksTotal ?? this.chunksTotal,
    chunksAcked: chunksAcked ?? this.chunksAcked,
    state: state ?? this.state,
    consentAt: consentAt.present ? consentAt.value : this.consentAt,
    lastError: lastError.present ? lastError.value : this.lastError,
    attemptCount: attemptCount ?? this.attemptCount,
    captureSource: captureSource ?? this.captureSource,
    peakLevel: peakLevel ?? this.peakLevel,
    deletionAccount: deletionAccount.present
        ? deletionAccount.value
        : this.deletionAccount,
    noteId: noteId.present ? noteId.value : this.noteId,
  );
  LocalRecording copyWithCompanion(LocalRecordingsCompanion data) {
    return LocalRecording(
      uid: data.uid.present ? data.uid.value : this.uid,
      mode: data.mode.present ? data.mode.value : this.mode,
      startedAt: data.startedAt.present ? data.startedAt.value : this.startedAt,
      durationS: data.durationS.present ? data.durationS.value : this.durationS,
      filePath: data.filePath.present ? data.filePath.value : this.filePath,
      bytesTotal: data.bytesTotal.present
          ? data.bytesTotal.value
          : this.bytesTotal,
      chunksTotal: data.chunksTotal.present
          ? data.chunksTotal.value
          : this.chunksTotal,
      chunksAcked: data.chunksAcked.present
          ? data.chunksAcked.value
          : this.chunksAcked,
      state: data.state.present ? data.state.value : this.state,
      consentAt: data.consentAt.present ? data.consentAt.value : this.consentAt,
      lastError: data.lastError.present ? data.lastError.value : this.lastError,
      attemptCount: data.attemptCount.present
          ? data.attemptCount.value
          : this.attemptCount,
      captureSource: data.captureSource.present
          ? data.captureSource.value
          : this.captureSource,
      peakLevel: data.peakLevel.present ? data.peakLevel.value : this.peakLevel,
      deletionAccount: data.deletionAccount.present
          ? data.deletionAccount.value
          : this.deletionAccount,
      noteId: data.noteId.present ? data.noteId.value : this.noteId,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LocalRecording(')
          ..write('uid: $uid, ')
          ..write('mode: $mode, ')
          ..write('startedAt: $startedAt, ')
          ..write('durationS: $durationS, ')
          ..write('filePath: $filePath, ')
          ..write('bytesTotal: $bytesTotal, ')
          ..write('chunksTotal: $chunksTotal, ')
          ..write('chunksAcked: $chunksAcked, ')
          ..write('state: $state, ')
          ..write('consentAt: $consentAt, ')
          ..write('lastError: $lastError, ')
          ..write('attemptCount: $attemptCount, ')
          ..write('captureSource: $captureSource, ')
          ..write('peakLevel: $peakLevel, ')
          ..write('deletionAccount: $deletionAccount, ')
          ..write('noteId: $noteId')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    uid,
    mode,
    startedAt,
    durationS,
    filePath,
    bytesTotal,
    chunksTotal,
    chunksAcked,
    state,
    consentAt,
    lastError,
    attemptCount,
    captureSource,
    peakLevel,
    deletionAccount,
    noteId,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocalRecording &&
          other.uid == this.uid &&
          other.mode == this.mode &&
          other.startedAt == this.startedAt &&
          other.durationS == this.durationS &&
          other.filePath == this.filePath &&
          other.bytesTotal == this.bytesTotal &&
          other.chunksTotal == this.chunksTotal &&
          other.chunksAcked == this.chunksAcked &&
          other.state == this.state &&
          other.consentAt == this.consentAt &&
          other.lastError == this.lastError &&
          other.attemptCount == this.attemptCount &&
          other.captureSource == this.captureSource &&
          other.peakLevel == this.peakLevel &&
          other.deletionAccount == this.deletionAccount &&
          other.noteId == this.noteId);
}

class LocalRecordingsCompanion extends UpdateCompanion<LocalRecording> {
  final Value<String> uid;
  final Value<RecordingMode> mode;
  final Value<DateTime> startedAt;
  final Value<int> durationS;
  final Value<String> filePath;
  final Value<int> bytesTotal;
  final Value<int> chunksTotal;
  final Value<int> chunksAcked;
  final Value<RecordingState> state;
  final Value<DateTime?> consentAt;
  final Value<String?> lastError;
  final Value<int> attemptCount;
  final Value<String> captureSource;
  final Value<double> peakLevel;
  final Value<String?> deletionAccount;
  final Value<int?> noteId;
  final Value<int> rowid;
  const LocalRecordingsCompanion({
    this.uid = const Value.absent(),
    this.mode = const Value.absent(),
    this.startedAt = const Value.absent(),
    this.durationS = const Value.absent(),
    this.filePath = const Value.absent(),
    this.bytesTotal = const Value.absent(),
    this.chunksTotal = const Value.absent(),
    this.chunksAcked = const Value.absent(),
    this.state = const Value.absent(),
    this.consentAt = const Value.absent(),
    this.lastError = const Value.absent(),
    this.attemptCount = const Value.absent(),
    this.captureSource = const Value.absent(),
    this.peakLevel = const Value.absent(),
    this.deletionAccount = const Value.absent(),
    this.noteId = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  LocalRecordingsCompanion.insert({
    required String uid,
    required RecordingMode mode,
    required DateTime startedAt,
    this.durationS = const Value.absent(),
    required String filePath,
    this.bytesTotal = const Value.absent(),
    this.chunksTotal = const Value.absent(),
    this.chunksAcked = const Value.absent(),
    this.state = const Value.absent(),
    this.consentAt = const Value.absent(),
    this.lastError = const Value.absent(),
    this.attemptCount = const Value.absent(),
    this.captureSource = const Value.absent(),
    this.peakLevel = const Value.absent(),
    this.deletionAccount = const Value.absent(),
    this.noteId = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : uid = Value(uid),
       mode = Value(mode),
       startedAt = Value(startedAt),
       filePath = Value(filePath);
  static Insertable<LocalRecording> custom({
    Expression<String>? uid,
    Expression<String>? mode,
    Expression<DateTime>? startedAt,
    Expression<int>? durationS,
    Expression<String>? filePath,
    Expression<int>? bytesTotal,
    Expression<int>? chunksTotal,
    Expression<int>? chunksAcked,
    Expression<String>? state,
    Expression<DateTime>? consentAt,
    Expression<String>? lastError,
    Expression<int>? attemptCount,
    Expression<String>? captureSource,
    Expression<double>? peakLevel,
    Expression<String>? deletionAccount,
    Expression<int>? noteId,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (uid != null) 'uid': uid,
      if (mode != null) 'mode': mode,
      if (startedAt != null) 'started_at': startedAt,
      if (durationS != null) 'duration_s': durationS,
      if (filePath != null) 'file_path': filePath,
      if (bytesTotal != null) 'bytes_total': bytesTotal,
      if (chunksTotal != null) 'chunks_total': chunksTotal,
      if (chunksAcked != null) 'chunks_acked': chunksAcked,
      if (state != null) 'state': state,
      if (consentAt != null) 'consent_at': consentAt,
      if (lastError != null) 'last_error': lastError,
      if (attemptCount != null) 'attempt_count': attemptCount,
      if (captureSource != null) 'capture_source': captureSource,
      if (peakLevel != null) 'peak_level': peakLevel,
      if (deletionAccount != null) 'deletion_account': deletionAccount,
      if (noteId != null) 'note_id': noteId,
      if (rowid != null) 'rowid': rowid,
    });
  }

  LocalRecordingsCompanion copyWith({
    Value<String>? uid,
    Value<RecordingMode>? mode,
    Value<DateTime>? startedAt,
    Value<int>? durationS,
    Value<String>? filePath,
    Value<int>? bytesTotal,
    Value<int>? chunksTotal,
    Value<int>? chunksAcked,
    Value<RecordingState>? state,
    Value<DateTime?>? consentAt,
    Value<String?>? lastError,
    Value<int>? attemptCount,
    Value<String>? captureSource,
    Value<double>? peakLevel,
    Value<String?>? deletionAccount,
    Value<int?>? noteId,
    Value<int>? rowid,
  }) {
    return LocalRecordingsCompanion(
      uid: uid ?? this.uid,
      mode: mode ?? this.mode,
      startedAt: startedAt ?? this.startedAt,
      durationS: durationS ?? this.durationS,
      filePath: filePath ?? this.filePath,
      bytesTotal: bytesTotal ?? this.bytesTotal,
      chunksTotal: chunksTotal ?? this.chunksTotal,
      chunksAcked: chunksAcked ?? this.chunksAcked,
      state: state ?? this.state,
      consentAt: consentAt ?? this.consentAt,
      lastError: lastError ?? this.lastError,
      attemptCount: attemptCount ?? this.attemptCount,
      captureSource: captureSource ?? this.captureSource,
      peakLevel: peakLevel ?? this.peakLevel,
      deletionAccount: deletionAccount ?? this.deletionAccount,
      noteId: noteId ?? this.noteId,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (uid.present) {
      map['uid'] = Variable<String>(uid.value);
    }
    if (mode.present) {
      map['mode'] = Variable<String>(
        $LocalRecordingsTable.$convertermode.toSql(mode.value),
      );
    }
    if (startedAt.present) {
      map['started_at'] = Variable<DateTime>(startedAt.value);
    }
    if (durationS.present) {
      map['duration_s'] = Variable<int>(durationS.value);
    }
    if (filePath.present) {
      map['file_path'] = Variable<String>(filePath.value);
    }
    if (bytesTotal.present) {
      map['bytes_total'] = Variable<int>(bytesTotal.value);
    }
    if (chunksTotal.present) {
      map['chunks_total'] = Variable<int>(chunksTotal.value);
    }
    if (chunksAcked.present) {
      map['chunks_acked'] = Variable<int>(chunksAcked.value);
    }
    if (state.present) {
      map['state'] = Variable<String>(
        $LocalRecordingsTable.$converterstate.toSql(state.value),
      );
    }
    if (consentAt.present) {
      map['consent_at'] = Variable<DateTime>(consentAt.value);
    }
    if (lastError.present) {
      map['last_error'] = Variable<String>(lastError.value);
    }
    if (attemptCount.present) {
      map['attempt_count'] = Variable<int>(attemptCount.value);
    }
    if (captureSource.present) {
      map['capture_source'] = Variable<String>(captureSource.value);
    }
    if (peakLevel.present) {
      map['peak_level'] = Variable<double>(peakLevel.value);
    }
    if (deletionAccount.present) {
      map['deletion_account'] = Variable<String>(deletionAccount.value);
    }
    if (noteId.present) {
      map['note_id'] = Variable<int>(noteId.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LocalRecordingsCompanion(')
          ..write('uid: $uid, ')
          ..write('mode: $mode, ')
          ..write('startedAt: $startedAt, ')
          ..write('durationS: $durationS, ')
          ..write('filePath: $filePath, ')
          ..write('bytesTotal: $bytesTotal, ')
          ..write('chunksTotal: $chunksTotal, ')
          ..write('chunksAcked: $chunksAcked, ')
          ..write('state: $state, ')
          ..write('consentAt: $consentAt, ')
          ..write('lastError: $lastError, ')
          ..write('attemptCount: $attemptCount, ')
          ..write('captureSource: $captureSource, ')
          ..write('peakLevel: $peakLevel, ')
          ..write('deletionAccount: $deletionAccount, ')
          ..write('noteId: $noteId, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $LocalNotesTable extends LocalNotes
    with TableInfo<$LocalNotesTable, LocalNote> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LocalNotesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _uidMeta = const VerificationMeta('uid');
  @override
  late final GeneratedColumn<String> uid = GeneratedColumn<String>(
    'uid',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _categoryMeta = const VerificationMeta(
    'category',
  );
  @override
  late final GeneratedColumn<String> category = GeneratedColumn<String>(
    'category',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  @override
  late final GeneratedColumnWithTypeConverter<RecordingMode, String> mode =
      GeneratedColumn<String>(
        'mode',
        aliasedName,
        false,
        type: DriftSqlType.string,
        requiredDuringInsert: true,
      ).withConverter<RecordingMode>($LocalNotesTable.$convertermode);
  static const VerificationMeta _tagsMeta = const VerificationMeta('tags');
  @override
  late final GeneratedColumn<String> tags = GeneratedColumn<String>(
    'tags',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _bodyMeta = const VerificationMeta('body');
  @override
  late final GeneratedColumn<String> body = GeneratedColumn<String>(
    'body',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<DateTime> createdAt = GeneratedColumn<DateTime>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _durationSMeta = const VerificationMeta(
    'durationS',
  );
  @override
  late final GeneratedColumn<int> durationS = GeneratedColumn<int>(
    'duration_s',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _unreadMeta = const VerificationMeta('unread');
  @override
  late final GeneratedColumn<bool> unread = GeneratedColumn<bool>(
    'unread',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("unread" IN (0, 1))',
    ),
    defaultValue: const Constant(true),
  );
  static const VerificationMeta _enrichStatusMeta = const VerificationMeta(
    'enrichStatus',
  );
  @override
  late final GeneratedColumn<String> enrichStatus = GeneratedColumn<String>(
    'enrich_status',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('ok'),
  );
  static const VerificationMeta _openTodoCountMeta = const VerificationMeta(
    'openTodoCount',
  );
  @override
  late final GeneratedColumn<int> openTodoCount = GeneratedColumn<int>(
    'open_todo_count',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _syncedAtMeta = const VerificationMeta(
    'syncedAt',
  );
  @override
  late final GeneratedColumn<DateTime> syncedAt = GeneratedColumn<DateTime>(
    'synced_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _rawTranscriptMeta = const VerificationMeta(
    'rawTranscript',
  );
  @override
  late final GeneratedColumn<String> rawTranscript = GeneratedColumn<String>(
    'raw_transcript',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _cleanedTextMeta = const VerificationMeta(
    'cleanedText',
  );
  @override
  late final GeneratedColumn<String> cleanedText = GeneratedColumn<String>(
    'cleaned_text',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _summaryMeta = const VerificationMeta(
    'summary',
  );
  @override
  late final GeneratedColumn<String> summary = GeneratedColumn<String>(
    'summary',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _topicsJsonMeta = const VerificationMeta(
    'topicsJson',
  );
  @override
  late final GeneratedColumn<String> topicsJson = GeneratedColumn<String>(
    'topics_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _openJsonMeta = const VerificationMeta(
    'openJson',
  );
  @override
  late final GeneratedColumn<String> openJson = GeneratedColumn<String>(
    'open_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _noteRevMeta = const VerificationMeta(
    'noteRev',
  );
  @override
  late final GeneratedColumn<int> noteRev = GeneratedColumn<int>(
    'note_rev',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _editedAtMeta = const VerificationMeta(
    'editedAt',
  );
  @override
  late final GeneratedColumn<DateTime> editedAt = GeneratedColumn<DateTime>(
    'edited_at',
    aliasedName,
    true,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _canRestoreOriginalTranscriptMeta =
      const VerificationMeta('canRestoreOriginalTranscript');
  @override
  late final GeneratedColumn<bool> canRestoreOriginalTranscript =
      GeneratedColumn<bool>(
        'can_restore_original_transcript',
        aliasedName,
        false,
        type: DriftSqlType.bool,
        requiredDuringInsert: false,
        defaultConstraints: GeneratedColumn.constraintIsAlways(
          'CHECK ("can_restore_original_transcript" IN (0, 1))',
        ),
        defaultValue: const Constant(false),
      );
  static const VerificationMeta _canRestoreOriginalSummaryMeta =
      const VerificationMeta('canRestoreOriginalSummary');
  @override
  late final GeneratedColumn<bool> canRestoreOriginalSummary =
      GeneratedColumn<bool>(
        'can_restore_original_summary',
        aliasedName,
        false,
        type: DriftSqlType.bool,
        requiredDuringInsert: false,
        defaultConstraints: GeneratedColumn.constraintIsAlways(
          'CHECK ("can_restore_original_summary" IN (0, 1))',
        ),
        defaultValue: const Constant(false),
      );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    uid,
    title,
    category,
    mode,
    tags,
    body,
    createdAt,
    durationS,
    unread,
    enrichStatus,
    openTodoCount,
    syncedAt,
    rawTranscript,
    cleanedText,
    summary,
    topicsJson,
    openJson,
    noteRev,
    editedAt,
    canRestoreOriginalTranscript,
    canRestoreOriginalSummary,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'local_notes';
  @override
  VerificationContext validateIntegrity(
    Insertable<LocalNote> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('uid')) {
      context.handle(
        _uidMeta,
        uid.isAcceptableOrUnknown(data['uid']!, _uidMeta),
      );
    } else if (isInserting) {
      context.missing(_uidMeta);
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    }
    if (data.containsKey('category')) {
      context.handle(
        _categoryMeta,
        category.isAcceptableOrUnknown(data['category']!, _categoryMeta),
      );
    }
    if (data.containsKey('tags')) {
      context.handle(
        _tagsMeta,
        tags.isAcceptableOrUnknown(data['tags']!, _tagsMeta),
      );
    }
    if (data.containsKey('body')) {
      context.handle(
        _bodyMeta,
        body.isAcceptableOrUnknown(data['body']!, _bodyMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('duration_s')) {
      context.handle(
        _durationSMeta,
        durationS.isAcceptableOrUnknown(data['duration_s']!, _durationSMeta),
      );
    }
    if (data.containsKey('unread')) {
      context.handle(
        _unreadMeta,
        unread.isAcceptableOrUnknown(data['unread']!, _unreadMeta),
      );
    }
    if (data.containsKey('enrich_status')) {
      context.handle(
        _enrichStatusMeta,
        enrichStatus.isAcceptableOrUnknown(
          data['enrich_status']!,
          _enrichStatusMeta,
        ),
      );
    }
    if (data.containsKey('open_todo_count')) {
      context.handle(
        _openTodoCountMeta,
        openTodoCount.isAcceptableOrUnknown(
          data['open_todo_count']!,
          _openTodoCountMeta,
        ),
      );
    }
    if (data.containsKey('synced_at')) {
      context.handle(
        _syncedAtMeta,
        syncedAt.isAcceptableOrUnknown(data['synced_at']!, _syncedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_syncedAtMeta);
    }
    if (data.containsKey('raw_transcript')) {
      context.handle(
        _rawTranscriptMeta,
        rawTranscript.isAcceptableOrUnknown(
          data['raw_transcript']!,
          _rawTranscriptMeta,
        ),
      );
    }
    if (data.containsKey('cleaned_text')) {
      context.handle(
        _cleanedTextMeta,
        cleanedText.isAcceptableOrUnknown(
          data['cleaned_text']!,
          _cleanedTextMeta,
        ),
      );
    }
    if (data.containsKey('summary')) {
      context.handle(
        _summaryMeta,
        summary.isAcceptableOrUnknown(data['summary']!, _summaryMeta),
      );
    }
    if (data.containsKey('topics_json')) {
      context.handle(
        _topicsJsonMeta,
        topicsJson.isAcceptableOrUnknown(data['topics_json']!, _topicsJsonMeta),
      );
    }
    if (data.containsKey('open_json')) {
      context.handle(
        _openJsonMeta,
        openJson.isAcceptableOrUnknown(data['open_json']!, _openJsonMeta),
      );
    }
    if (data.containsKey('note_rev')) {
      context.handle(
        _noteRevMeta,
        noteRev.isAcceptableOrUnknown(data['note_rev']!, _noteRevMeta),
      );
    }
    if (data.containsKey('edited_at')) {
      context.handle(
        _editedAtMeta,
        editedAt.isAcceptableOrUnknown(data['edited_at']!, _editedAtMeta),
      );
    }
    if (data.containsKey('can_restore_original_transcript')) {
      context.handle(
        _canRestoreOriginalTranscriptMeta,
        canRestoreOriginalTranscript.isAcceptableOrUnknown(
          data['can_restore_original_transcript']!,
          _canRestoreOriginalTranscriptMeta,
        ),
      );
    }
    if (data.containsKey('can_restore_original_summary')) {
      context.handle(
        _canRestoreOriginalSummaryMeta,
        canRestoreOriginalSummary.isAcceptableOrUnknown(
          data['can_restore_original_summary']!,
          _canRestoreOriginalSummaryMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  LocalNote map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LocalNote(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      uid: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}uid'],
      )!,
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      )!,
      category: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}category'],
      )!,
      mode: $LocalNotesTable.$convertermode.fromSql(
        attachedDatabase.typeMapping.read(
          DriftSqlType.string,
          data['${effectivePrefix}mode'],
        )!,
      ),
      tags: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}tags'],
      )!,
      body: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}body'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}created_at'],
      )!,
      durationS: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}duration_s'],
      )!,
      unread: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}unread'],
      )!,
      enrichStatus: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}enrich_status'],
      )!,
      openTodoCount: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}open_todo_count'],
      )!,
      syncedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}synced_at'],
      )!,
      rawTranscript: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}raw_transcript'],
      )!,
      cleanedText: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}cleaned_text'],
      )!,
      summary: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}summary'],
      )!,
      topicsJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}topics_json'],
      )!,
      openJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}open_json'],
      )!,
      noteRev: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}note_rev'],
      )!,
      editedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}edited_at'],
      ),
      canRestoreOriginalTranscript: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}can_restore_original_transcript'],
      )!,
      canRestoreOriginalSummary: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}can_restore_original_summary'],
      )!,
    );
  }

  @override
  $LocalNotesTable createAlias(String alias) {
    return $LocalNotesTable(attachedDatabase, alias);
  }

  static JsonTypeConverter2<RecordingMode, String, String> $convertermode =
      const EnumNameConverter<RecordingMode>(RecordingMode.values);
}

class LocalNote extends DataClass implements Insertable<LocalNote> {
  final int id;
  final String uid;
  final String title;
  final String category;
  final RecordingMode mode;

  /// Comma-separated, the same shape the API returns.
  final String tags;
  final String body;
  final DateTime createdAt;
  final int durationS;

  /// Unread state is server-side (`POST /api/notes/{id}/read`). Cached here
  /// only so the list can render offline; the server is what decides.
  final bool unread;

  /// "ok" | "no_engine" | "failed" | "too_long". A meeting that could not be
  /// summarised must say which, never show a silently degraded summary.
  final String enrichStatus;
  final int openTodoCount;
  final DateTime syncedAt;

  /// Detail fields, filled when the note is opened. A list refresh must not
  /// wipe them: the library payload does not carry the transcript.
  final String rawTranscript;
  final String cleanedText;
  final String summary;
  final String topicsJson;
  final String openJson;
  final int noteRev;
  final DateTime? editedAt;
  final bool canRestoreOriginalTranscript;
  final bool canRestoreOriginalSummary;
  const LocalNote({
    required this.id,
    required this.uid,
    required this.title,
    required this.category,
    required this.mode,
    required this.tags,
    required this.body,
    required this.createdAt,
    required this.durationS,
    required this.unread,
    required this.enrichStatus,
    required this.openTodoCount,
    required this.syncedAt,
    required this.rawTranscript,
    required this.cleanedText,
    required this.summary,
    required this.topicsJson,
    required this.openJson,
    required this.noteRev,
    this.editedAt,
    required this.canRestoreOriginalTranscript,
    required this.canRestoreOriginalSummary,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['uid'] = Variable<String>(uid);
    map['title'] = Variable<String>(title);
    map['category'] = Variable<String>(category);
    {
      map['mode'] = Variable<String>(
        $LocalNotesTable.$convertermode.toSql(mode),
      );
    }
    map['tags'] = Variable<String>(tags);
    map['body'] = Variable<String>(body);
    map['created_at'] = Variable<DateTime>(createdAt);
    map['duration_s'] = Variable<int>(durationS);
    map['unread'] = Variable<bool>(unread);
    map['enrich_status'] = Variable<String>(enrichStatus);
    map['open_todo_count'] = Variable<int>(openTodoCount);
    map['synced_at'] = Variable<DateTime>(syncedAt);
    map['raw_transcript'] = Variable<String>(rawTranscript);
    map['cleaned_text'] = Variable<String>(cleanedText);
    map['summary'] = Variable<String>(summary);
    map['topics_json'] = Variable<String>(topicsJson);
    map['open_json'] = Variable<String>(openJson);
    map['note_rev'] = Variable<int>(noteRev);
    if (!nullToAbsent || editedAt != null) {
      map['edited_at'] = Variable<DateTime>(editedAt);
    }
    map['can_restore_original_transcript'] = Variable<bool>(
      canRestoreOriginalTranscript,
    );
    map['can_restore_original_summary'] = Variable<bool>(
      canRestoreOriginalSummary,
    );
    return map;
  }

  LocalNotesCompanion toCompanion(bool nullToAbsent) {
    return LocalNotesCompanion(
      id: Value(id),
      uid: Value(uid),
      title: Value(title),
      category: Value(category),
      mode: Value(mode),
      tags: Value(tags),
      body: Value(body),
      createdAt: Value(createdAt),
      durationS: Value(durationS),
      unread: Value(unread),
      enrichStatus: Value(enrichStatus),
      openTodoCount: Value(openTodoCount),
      syncedAt: Value(syncedAt),
      rawTranscript: Value(rawTranscript),
      cleanedText: Value(cleanedText),
      summary: Value(summary),
      topicsJson: Value(topicsJson),
      openJson: Value(openJson),
      noteRev: Value(noteRev),
      editedAt: editedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(editedAt),
      canRestoreOriginalTranscript: Value(canRestoreOriginalTranscript),
      canRestoreOriginalSummary: Value(canRestoreOriginalSummary),
    );
  }

  factory LocalNote.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LocalNote(
      id: serializer.fromJson<int>(json['id']),
      uid: serializer.fromJson<String>(json['uid']),
      title: serializer.fromJson<String>(json['title']),
      category: serializer.fromJson<String>(json['category']),
      mode: $LocalNotesTable.$convertermode.fromJson(
        serializer.fromJson<String>(json['mode']),
      ),
      tags: serializer.fromJson<String>(json['tags']),
      body: serializer.fromJson<String>(json['body']),
      createdAt: serializer.fromJson<DateTime>(json['createdAt']),
      durationS: serializer.fromJson<int>(json['durationS']),
      unread: serializer.fromJson<bool>(json['unread']),
      enrichStatus: serializer.fromJson<String>(json['enrichStatus']),
      openTodoCount: serializer.fromJson<int>(json['openTodoCount']),
      syncedAt: serializer.fromJson<DateTime>(json['syncedAt']),
      rawTranscript: serializer.fromJson<String>(json['rawTranscript']),
      cleanedText: serializer.fromJson<String>(json['cleanedText']),
      summary: serializer.fromJson<String>(json['summary']),
      topicsJson: serializer.fromJson<String>(json['topicsJson']),
      openJson: serializer.fromJson<String>(json['openJson']),
      noteRev: serializer.fromJson<int>(json['noteRev']),
      editedAt: serializer.fromJson<DateTime?>(json['editedAt']),
      canRestoreOriginalTranscript: serializer.fromJson<bool>(
        json['canRestoreOriginalTranscript'],
      ),
      canRestoreOriginalSummary: serializer.fromJson<bool>(
        json['canRestoreOriginalSummary'],
      ),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'uid': serializer.toJson<String>(uid),
      'title': serializer.toJson<String>(title),
      'category': serializer.toJson<String>(category),
      'mode': serializer.toJson<String>(
        $LocalNotesTable.$convertermode.toJson(mode),
      ),
      'tags': serializer.toJson<String>(tags),
      'body': serializer.toJson<String>(body),
      'createdAt': serializer.toJson<DateTime>(createdAt),
      'durationS': serializer.toJson<int>(durationS),
      'unread': serializer.toJson<bool>(unread),
      'enrichStatus': serializer.toJson<String>(enrichStatus),
      'openTodoCount': serializer.toJson<int>(openTodoCount),
      'syncedAt': serializer.toJson<DateTime>(syncedAt),
      'rawTranscript': serializer.toJson<String>(rawTranscript),
      'cleanedText': serializer.toJson<String>(cleanedText),
      'summary': serializer.toJson<String>(summary),
      'topicsJson': serializer.toJson<String>(topicsJson),
      'openJson': serializer.toJson<String>(openJson),
      'noteRev': serializer.toJson<int>(noteRev),
      'editedAt': serializer.toJson<DateTime?>(editedAt),
      'canRestoreOriginalTranscript': serializer.toJson<bool>(
        canRestoreOriginalTranscript,
      ),
      'canRestoreOriginalSummary': serializer.toJson<bool>(
        canRestoreOriginalSummary,
      ),
    };
  }

  LocalNote copyWith({
    int? id,
    String? uid,
    String? title,
    String? category,
    RecordingMode? mode,
    String? tags,
    String? body,
    DateTime? createdAt,
    int? durationS,
    bool? unread,
    String? enrichStatus,
    int? openTodoCount,
    DateTime? syncedAt,
    String? rawTranscript,
    String? cleanedText,
    String? summary,
    String? topicsJson,
    String? openJson,
    int? noteRev,
    Value<DateTime?> editedAt = const Value.absent(),
    bool? canRestoreOriginalTranscript,
    bool? canRestoreOriginalSummary,
  }) => LocalNote(
    id: id ?? this.id,
    uid: uid ?? this.uid,
    title: title ?? this.title,
    category: category ?? this.category,
    mode: mode ?? this.mode,
    tags: tags ?? this.tags,
    body: body ?? this.body,
    createdAt: createdAt ?? this.createdAt,
    durationS: durationS ?? this.durationS,
    unread: unread ?? this.unread,
    enrichStatus: enrichStatus ?? this.enrichStatus,
    openTodoCount: openTodoCount ?? this.openTodoCount,
    syncedAt: syncedAt ?? this.syncedAt,
    rawTranscript: rawTranscript ?? this.rawTranscript,
    cleanedText: cleanedText ?? this.cleanedText,
    summary: summary ?? this.summary,
    topicsJson: topicsJson ?? this.topicsJson,
    openJson: openJson ?? this.openJson,
    noteRev: noteRev ?? this.noteRev,
    editedAt: editedAt.present ? editedAt.value : this.editedAt,
    canRestoreOriginalTranscript:
        canRestoreOriginalTranscript ?? this.canRestoreOriginalTranscript,
    canRestoreOriginalSummary:
        canRestoreOriginalSummary ?? this.canRestoreOriginalSummary,
  );
  LocalNote copyWithCompanion(LocalNotesCompanion data) {
    return LocalNote(
      id: data.id.present ? data.id.value : this.id,
      uid: data.uid.present ? data.uid.value : this.uid,
      title: data.title.present ? data.title.value : this.title,
      category: data.category.present ? data.category.value : this.category,
      mode: data.mode.present ? data.mode.value : this.mode,
      tags: data.tags.present ? data.tags.value : this.tags,
      body: data.body.present ? data.body.value : this.body,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      durationS: data.durationS.present ? data.durationS.value : this.durationS,
      unread: data.unread.present ? data.unread.value : this.unread,
      enrichStatus: data.enrichStatus.present
          ? data.enrichStatus.value
          : this.enrichStatus,
      openTodoCount: data.openTodoCount.present
          ? data.openTodoCount.value
          : this.openTodoCount,
      syncedAt: data.syncedAt.present ? data.syncedAt.value : this.syncedAt,
      rawTranscript: data.rawTranscript.present
          ? data.rawTranscript.value
          : this.rawTranscript,
      cleanedText: data.cleanedText.present
          ? data.cleanedText.value
          : this.cleanedText,
      summary: data.summary.present ? data.summary.value : this.summary,
      topicsJson: data.topicsJson.present
          ? data.topicsJson.value
          : this.topicsJson,
      openJson: data.openJson.present ? data.openJson.value : this.openJson,
      noteRev: data.noteRev.present ? data.noteRev.value : this.noteRev,
      editedAt: data.editedAt.present ? data.editedAt.value : this.editedAt,
      canRestoreOriginalTranscript: data.canRestoreOriginalTranscript.present
          ? data.canRestoreOriginalTranscript.value
          : this.canRestoreOriginalTranscript,
      canRestoreOriginalSummary: data.canRestoreOriginalSummary.present
          ? data.canRestoreOriginalSummary.value
          : this.canRestoreOriginalSummary,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LocalNote(')
          ..write('id: $id, ')
          ..write('uid: $uid, ')
          ..write('title: $title, ')
          ..write('category: $category, ')
          ..write('mode: $mode, ')
          ..write('tags: $tags, ')
          ..write('body: $body, ')
          ..write('createdAt: $createdAt, ')
          ..write('durationS: $durationS, ')
          ..write('unread: $unread, ')
          ..write('enrichStatus: $enrichStatus, ')
          ..write('openTodoCount: $openTodoCount, ')
          ..write('syncedAt: $syncedAt, ')
          ..write('rawTranscript: $rawTranscript, ')
          ..write('cleanedText: $cleanedText, ')
          ..write('summary: $summary, ')
          ..write('topicsJson: $topicsJson, ')
          ..write('openJson: $openJson, ')
          ..write('noteRev: $noteRev, ')
          ..write('editedAt: $editedAt, ')
          ..write(
            'canRestoreOriginalTranscript: $canRestoreOriginalTranscript, ',
          )
          ..write('canRestoreOriginalSummary: $canRestoreOriginalSummary')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hashAll([
    id,
    uid,
    title,
    category,
    mode,
    tags,
    body,
    createdAt,
    durationS,
    unread,
    enrichStatus,
    openTodoCount,
    syncedAt,
    rawTranscript,
    cleanedText,
    summary,
    topicsJson,
    openJson,
    noteRev,
    editedAt,
    canRestoreOriginalTranscript,
    canRestoreOriginalSummary,
  ]);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocalNote &&
          other.id == this.id &&
          other.uid == this.uid &&
          other.title == this.title &&
          other.category == this.category &&
          other.mode == this.mode &&
          other.tags == this.tags &&
          other.body == this.body &&
          other.createdAt == this.createdAt &&
          other.durationS == this.durationS &&
          other.unread == this.unread &&
          other.enrichStatus == this.enrichStatus &&
          other.openTodoCount == this.openTodoCount &&
          other.syncedAt == this.syncedAt &&
          other.rawTranscript == this.rawTranscript &&
          other.cleanedText == this.cleanedText &&
          other.summary == this.summary &&
          other.topicsJson == this.topicsJson &&
          other.openJson == this.openJson &&
          other.noteRev == this.noteRev &&
          other.editedAt == this.editedAt &&
          other.canRestoreOriginalTranscript ==
              this.canRestoreOriginalTranscript &&
          other.canRestoreOriginalSummary == this.canRestoreOriginalSummary);
}

class LocalNotesCompanion extends UpdateCompanion<LocalNote> {
  final Value<int> id;
  final Value<String> uid;
  final Value<String> title;
  final Value<String> category;
  final Value<RecordingMode> mode;
  final Value<String> tags;
  final Value<String> body;
  final Value<DateTime> createdAt;
  final Value<int> durationS;
  final Value<bool> unread;
  final Value<String> enrichStatus;
  final Value<int> openTodoCount;
  final Value<DateTime> syncedAt;
  final Value<String> rawTranscript;
  final Value<String> cleanedText;
  final Value<String> summary;
  final Value<String> topicsJson;
  final Value<String> openJson;
  final Value<int> noteRev;
  final Value<DateTime?> editedAt;
  final Value<bool> canRestoreOriginalTranscript;
  final Value<bool> canRestoreOriginalSummary;
  const LocalNotesCompanion({
    this.id = const Value.absent(),
    this.uid = const Value.absent(),
    this.title = const Value.absent(),
    this.category = const Value.absent(),
    this.mode = const Value.absent(),
    this.tags = const Value.absent(),
    this.body = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.durationS = const Value.absent(),
    this.unread = const Value.absent(),
    this.enrichStatus = const Value.absent(),
    this.openTodoCount = const Value.absent(),
    this.syncedAt = const Value.absent(),
    this.rawTranscript = const Value.absent(),
    this.cleanedText = const Value.absent(),
    this.summary = const Value.absent(),
    this.topicsJson = const Value.absent(),
    this.openJson = const Value.absent(),
    this.noteRev = const Value.absent(),
    this.editedAt = const Value.absent(),
    this.canRestoreOriginalTranscript = const Value.absent(),
    this.canRestoreOriginalSummary = const Value.absent(),
  });
  LocalNotesCompanion.insert({
    this.id = const Value.absent(),
    required String uid,
    this.title = const Value.absent(),
    this.category = const Value.absent(),
    required RecordingMode mode,
    this.tags = const Value.absent(),
    this.body = const Value.absent(),
    required DateTime createdAt,
    this.durationS = const Value.absent(),
    this.unread = const Value.absent(),
    this.enrichStatus = const Value.absent(),
    this.openTodoCount = const Value.absent(),
    required DateTime syncedAt,
    this.rawTranscript = const Value.absent(),
    this.cleanedText = const Value.absent(),
    this.summary = const Value.absent(),
    this.topicsJson = const Value.absent(),
    this.openJson = const Value.absent(),
    this.noteRev = const Value.absent(),
    this.editedAt = const Value.absent(),
    this.canRestoreOriginalTranscript = const Value.absent(),
    this.canRestoreOriginalSummary = const Value.absent(),
  }) : uid = Value(uid),
       mode = Value(mode),
       createdAt = Value(createdAt),
       syncedAt = Value(syncedAt);
  static Insertable<LocalNote> custom({
    Expression<int>? id,
    Expression<String>? uid,
    Expression<String>? title,
    Expression<String>? category,
    Expression<String>? mode,
    Expression<String>? tags,
    Expression<String>? body,
    Expression<DateTime>? createdAt,
    Expression<int>? durationS,
    Expression<bool>? unread,
    Expression<String>? enrichStatus,
    Expression<int>? openTodoCount,
    Expression<DateTime>? syncedAt,
    Expression<String>? rawTranscript,
    Expression<String>? cleanedText,
    Expression<String>? summary,
    Expression<String>? topicsJson,
    Expression<String>? openJson,
    Expression<int>? noteRev,
    Expression<DateTime>? editedAt,
    Expression<bool>? canRestoreOriginalTranscript,
    Expression<bool>? canRestoreOriginalSummary,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (uid != null) 'uid': uid,
      if (title != null) 'title': title,
      if (category != null) 'category': category,
      if (mode != null) 'mode': mode,
      if (tags != null) 'tags': tags,
      if (body != null) 'body': body,
      if (createdAt != null) 'created_at': createdAt,
      if (durationS != null) 'duration_s': durationS,
      if (unread != null) 'unread': unread,
      if (enrichStatus != null) 'enrich_status': enrichStatus,
      if (openTodoCount != null) 'open_todo_count': openTodoCount,
      if (syncedAt != null) 'synced_at': syncedAt,
      if (rawTranscript != null) 'raw_transcript': rawTranscript,
      if (cleanedText != null) 'cleaned_text': cleanedText,
      if (summary != null) 'summary': summary,
      if (topicsJson != null) 'topics_json': topicsJson,
      if (openJson != null) 'open_json': openJson,
      if (noteRev != null) 'note_rev': noteRev,
      if (editedAt != null) 'edited_at': editedAt,
      if (canRestoreOriginalTranscript != null)
        'can_restore_original_transcript': canRestoreOriginalTranscript,
      if (canRestoreOriginalSummary != null)
        'can_restore_original_summary': canRestoreOriginalSummary,
    });
  }

  LocalNotesCompanion copyWith({
    Value<int>? id,
    Value<String>? uid,
    Value<String>? title,
    Value<String>? category,
    Value<RecordingMode>? mode,
    Value<String>? tags,
    Value<String>? body,
    Value<DateTime>? createdAt,
    Value<int>? durationS,
    Value<bool>? unread,
    Value<String>? enrichStatus,
    Value<int>? openTodoCount,
    Value<DateTime>? syncedAt,
    Value<String>? rawTranscript,
    Value<String>? cleanedText,
    Value<String>? summary,
    Value<String>? topicsJson,
    Value<String>? openJson,
    Value<int>? noteRev,
    Value<DateTime?>? editedAt,
    Value<bool>? canRestoreOriginalTranscript,
    Value<bool>? canRestoreOriginalSummary,
  }) {
    return LocalNotesCompanion(
      id: id ?? this.id,
      uid: uid ?? this.uid,
      title: title ?? this.title,
      category: category ?? this.category,
      mode: mode ?? this.mode,
      tags: tags ?? this.tags,
      body: body ?? this.body,
      createdAt: createdAt ?? this.createdAt,
      durationS: durationS ?? this.durationS,
      unread: unread ?? this.unread,
      enrichStatus: enrichStatus ?? this.enrichStatus,
      openTodoCount: openTodoCount ?? this.openTodoCount,
      syncedAt: syncedAt ?? this.syncedAt,
      rawTranscript: rawTranscript ?? this.rawTranscript,
      cleanedText: cleanedText ?? this.cleanedText,
      summary: summary ?? this.summary,
      topicsJson: topicsJson ?? this.topicsJson,
      openJson: openJson ?? this.openJson,
      noteRev: noteRev ?? this.noteRev,
      editedAt: editedAt ?? this.editedAt,
      canRestoreOriginalTranscript:
          canRestoreOriginalTranscript ?? this.canRestoreOriginalTranscript,
      canRestoreOriginalSummary:
          canRestoreOriginalSummary ?? this.canRestoreOriginalSummary,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (uid.present) {
      map['uid'] = Variable<String>(uid.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (category.present) {
      map['category'] = Variable<String>(category.value);
    }
    if (mode.present) {
      map['mode'] = Variable<String>(
        $LocalNotesTable.$convertermode.toSql(mode.value),
      );
    }
    if (tags.present) {
      map['tags'] = Variable<String>(tags.value);
    }
    if (body.present) {
      map['body'] = Variable<String>(body.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<DateTime>(createdAt.value);
    }
    if (durationS.present) {
      map['duration_s'] = Variable<int>(durationS.value);
    }
    if (unread.present) {
      map['unread'] = Variable<bool>(unread.value);
    }
    if (enrichStatus.present) {
      map['enrich_status'] = Variable<String>(enrichStatus.value);
    }
    if (openTodoCount.present) {
      map['open_todo_count'] = Variable<int>(openTodoCount.value);
    }
    if (syncedAt.present) {
      map['synced_at'] = Variable<DateTime>(syncedAt.value);
    }
    if (rawTranscript.present) {
      map['raw_transcript'] = Variable<String>(rawTranscript.value);
    }
    if (cleanedText.present) {
      map['cleaned_text'] = Variable<String>(cleanedText.value);
    }
    if (summary.present) {
      map['summary'] = Variable<String>(summary.value);
    }
    if (topicsJson.present) {
      map['topics_json'] = Variable<String>(topicsJson.value);
    }
    if (openJson.present) {
      map['open_json'] = Variable<String>(openJson.value);
    }
    if (noteRev.present) {
      map['note_rev'] = Variable<int>(noteRev.value);
    }
    if (editedAt.present) {
      map['edited_at'] = Variable<DateTime>(editedAt.value);
    }
    if (canRestoreOriginalTranscript.present) {
      map['can_restore_original_transcript'] = Variable<bool>(
        canRestoreOriginalTranscript.value,
      );
    }
    if (canRestoreOriginalSummary.present) {
      map['can_restore_original_summary'] = Variable<bool>(
        canRestoreOriginalSummary.value,
      );
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LocalNotesCompanion(')
          ..write('id: $id, ')
          ..write('uid: $uid, ')
          ..write('title: $title, ')
          ..write('category: $category, ')
          ..write('mode: $mode, ')
          ..write('tags: $tags, ')
          ..write('body: $body, ')
          ..write('createdAt: $createdAt, ')
          ..write('durationS: $durationS, ')
          ..write('unread: $unread, ')
          ..write('enrichStatus: $enrichStatus, ')
          ..write('openTodoCount: $openTodoCount, ')
          ..write('syncedAt: $syncedAt, ')
          ..write('rawTranscript: $rawTranscript, ')
          ..write('cleanedText: $cleanedText, ')
          ..write('summary: $summary, ')
          ..write('topicsJson: $topicsJson, ')
          ..write('openJson: $openJson, ')
          ..write('noteRev: $noteRev, ')
          ..write('editedAt: $editedAt, ')
          ..write(
            'canRestoreOriginalTranscript: $canRestoreOriginalTranscript, ',
          )
          ..write('canRestoreOriginalSummary: $canRestoreOriginalSummary')
          ..write(')'))
        .toString();
  }
}

class $LocalTodosTable extends LocalTodos
    with TableInfo<$LocalTodosTable, LocalTodo> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LocalTodosTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _noteIdMeta = const VerificationMeta('noteId');
  @override
  late final GeneratedColumn<int> noteId = GeneratedColumn<int>(
    'note_id',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _labelMeta = const VerificationMeta('label');
  @override
  late final GeneratedColumn<String> label = GeneratedColumn<String>(
    'label',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
    'status',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('open'),
  );
  static const VerificationMeta _ownerMeta = const VerificationMeta('owner');
  @override
  late final GeneratedColumn<String> owner = GeneratedColumn<String>(
    'owner',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _dueDateMeta = const VerificationMeta(
    'dueDate',
  );
  @override
  late final GeneratedColumn<String> dueDate = GeneratedColumn<String>(
    'due_date',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _dueFromTranscriptMeta = const VerificationMeta(
    'dueFromTranscript',
  );
  @override
  late final GeneratedColumn<bool> dueFromTranscript = GeneratedColumn<bool>(
    'due_from_transcript',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("due_from_transcript" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _noteTitleMeta = const VerificationMeta(
    'noteTitle',
  );
  @override
  late final GeneratedColumn<String> noteTitle = GeneratedColumn<String>(
    'note_title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  @override
  late final GeneratedColumnWithTypeConverter<RecordingMode, String> noteMode =
      GeneratedColumn<String>(
        'note_mode',
        aliasedName,
        false,
        type: DriftSqlType.string,
        requiredDuringInsert: false,
        defaultValue: Constant(RecordingMode.quicknote.name),
      ).withConverter<RecordingMode>($LocalTodosTable.$converternoteMode);
  static const VerificationMeta _categoryIdsJsonMeta = const VerificationMeta(
    'categoryIdsJson',
  );
  @override
  late final GeneratedColumn<String> categoryIdsJson = GeneratedColumn<String>(
    'category_ids_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('[]'),
  );
  static const VerificationMeta _syncedAtMeta = const VerificationMeta(
    'syncedAt',
  );
  @override
  late final GeneratedColumn<DateTime> syncedAt = GeneratedColumn<DateTime>(
    'synced_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    noteId,
    label,
    status,
    owner,
    dueDate,
    dueFromTranscript,
    noteTitle,
    noteMode,
    categoryIdsJson,
    syncedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'local_todos';
  @override
  VerificationContext validateIntegrity(
    Insertable<LocalTodo> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('note_id')) {
      context.handle(
        _noteIdMeta,
        noteId.isAcceptableOrUnknown(data['note_id']!, _noteIdMeta),
      );
    }
    if (data.containsKey('label')) {
      context.handle(
        _labelMeta,
        label.isAcceptableOrUnknown(data['label']!, _labelMeta),
      );
    } else if (isInserting) {
      context.missing(_labelMeta);
    }
    if (data.containsKey('status')) {
      context.handle(
        _statusMeta,
        status.isAcceptableOrUnknown(data['status']!, _statusMeta),
      );
    }
    if (data.containsKey('owner')) {
      context.handle(
        _ownerMeta,
        owner.isAcceptableOrUnknown(data['owner']!, _ownerMeta),
      );
    }
    if (data.containsKey('due_date')) {
      context.handle(
        _dueDateMeta,
        dueDate.isAcceptableOrUnknown(data['due_date']!, _dueDateMeta),
      );
    }
    if (data.containsKey('due_from_transcript')) {
      context.handle(
        _dueFromTranscriptMeta,
        dueFromTranscript.isAcceptableOrUnknown(
          data['due_from_transcript']!,
          _dueFromTranscriptMeta,
        ),
      );
    }
    if (data.containsKey('note_title')) {
      context.handle(
        _noteTitleMeta,
        noteTitle.isAcceptableOrUnknown(data['note_title']!, _noteTitleMeta),
      );
    }
    if (data.containsKey('category_ids_json')) {
      context.handle(
        _categoryIdsJsonMeta,
        categoryIdsJson.isAcceptableOrUnknown(
          data['category_ids_json']!,
          _categoryIdsJsonMeta,
        ),
      );
    }
    if (data.containsKey('synced_at')) {
      context.handle(
        _syncedAtMeta,
        syncedAt.isAcceptableOrUnknown(data['synced_at']!, _syncedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_syncedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  LocalTodo map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LocalTodo(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      noteId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}note_id'],
      ),
      label: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}label'],
      )!,
      status: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}status'],
      )!,
      owner: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}owner'],
      )!,
      dueDate: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}due_date'],
      ),
      dueFromTranscript: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}due_from_transcript'],
      )!,
      noteTitle: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}note_title'],
      )!,
      noteMode: $LocalTodosTable.$converternoteMode.fromSql(
        attachedDatabase.typeMapping.read(
          DriftSqlType.string,
          data['${effectivePrefix}note_mode'],
        )!,
      ),
      categoryIdsJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}category_ids_json'],
      )!,
      syncedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}synced_at'],
      )!,
    );
  }

  @override
  $LocalTodosTable createAlias(String alias) {
    return $LocalTodosTable(attachedDatabase, alias);
  }

  static JsonTypeConverter2<RecordingMode, String, String> $converternoteMode =
      const EnumNameConverter<RecordingMode>(RecordingMode.values);
}

class LocalTodo extends DataClass implements Insertable<LocalTodo> {
  final int id;

  /// Nullable, because the server's is: a to-do can outlive the note it came
  /// from.
  final int? noteId;

  /// The to-do itself. Named `label` rather than `text` because a getter called
  /// `text` would shadow Drift's own `text()` column builder — the class then
  /// silently produces no schema at all rather than failing to compile.
  final String label;
  final String status;
  final String owner;

  /// ISO `YYYY-MM-DD`. Either the user's own, or one the pipeline heard in the
  /// transcript — which [dueFromTranscript] then marks as such, because the
  /// difference is the whole reason spoken deadlines are not silently adopted.
  final String? dueDate;
  final bool dueFromTranscript;
  final String noteTitle;
  final RecordingMode noteMode;

  /// JSON array of category ids, `[]` when the to-do has none. Ids the cache
  /// no longer has a category row for are dropped when the list is read back.
  final String categoryIdsJson;
  final DateTime syncedAt;
  const LocalTodo({
    required this.id,
    this.noteId,
    required this.label,
    required this.status,
    required this.owner,
    this.dueDate,
    required this.dueFromTranscript,
    required this.noteTitle,
    required this.noteMode,
    required this.categoryIdsJson,
    required this.syncedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    if (!nullToAbsent || noteId != null) {
      map['note_id'] = Variable<int>(noteId);
    }
    map['label'] = Variable<String>(label);
    map['status'] = Variable<String>(status);
    map['owner'] = Variable<String>(owner);
    if (!nullToAbsent || dueDate != null) {
      map['due_date'] = Variable<String>(dueDate);
    }
    map['due_from_transcript'] = Variable<bool>(dueFromTranscript);
    map['note_title'] = Variable<String>(noteTitle);
    {
      map['note_mode'] = Variable<String>(
        $LocalTodosTable.$converternoteMode.toSql(noteMode),
      );
    }
    map['category_ids_json'] = Variable<String>(categoryIdsJson);
    map['synced_at'] = Variable<DateTime>(syncedAt);
    return map;
  }

  LocalTodosCompanion toCompanion(bool nullToAbsent) {
    return LocalTodosCompanion(
      id: Value(id),
      noteId: noteId == null && nullToAbsent
          ? const Value.absent()
          : Value(noteId),
      label: Value(label),
      status: Value(status),
      owner: Value(owner),
      dueDate: dueDate == null && nullToAbsent
          ? const Value.absent()
          : Value(dueDate),
      dueFromTranscript: Value(dueFromTranscript),
      noteTitle: Value(noteTitle),
      noteMode: Value(noteMode),
      categoryIdsJson: Value(categoryIdsJson),
      syncedAt: Value(syncedAt),
    );
  }

  factory LocalTodo.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LocalTodo(
      id: serializer.fromJson<int>(json['id']),
      noteId: serializer.fromJson<int?>(json['noteId']),
      label: serializer.fromJson<String>(json['label']),
      status: serializer.fromJson<String>(json['status']),
      owner: serializer.fromJson<String>(json['owner']),
      dueDate: serializer.fromJson<String?>(json['dueDate']),
      dueFromTranscript: serializer.fromJson<bool>(json['dueFromTranscript']),
      noteTitle: serializer.fromJson<String>(json['noteTitle']),
      noteMode: $LocalTodosTable.$converternoteMode.fromJson(
        serializer.fromJson<String>(json['noteMode']),
      ),
      categoryIdsJson: serializer.fromJson<String>(json['categoryIdsJson']),
      syncedAt: serializer.fromJson<DateTime>(json['syncedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'noteId': serializer.toJson<int?>(noteId),
      'label': serializer.toJson<String>(label),
      'status': serializer.toJson<String>(status),
      'owner': serializer.toJson<String>(owner),
      'dueDate': serializer.toJson<String?>(dueDate),
      'dueFromTranscript': serializer.toJson<bool>(dueFromTranscript),
      'noteTitle': serializer.toJson<String>(noteTitle),
      'noteMode': serializer.toJson<String>(
        $LocalTodosTable.$converternoteMode.toJson(noteMode),
      ),
      'categoryIdsJson': serializer.toJson<String>(categoryIdsJson),
      'syncedAt': serializer.toJson<DateTime>(syncedAt),
    };
  }

  LocalTodo copyWith({
    int? id,
    Value<int?> noteId = const Value.absent(),
    String? label,
    String? status,
    String? owner,
    Value<String?> dueDate = const Value.absent(),
    bool? dueFromTranscript,
    String? noteTitle,
    RecordingMode? noteMode,
    String? categoryIdsJson,
    DateTime? syncedAt,
  }) => LocalTodo(
    id: id ?? this.id,
    noteId: noteId.present ? noteId.value : this.noteId,
    label: label ?? this.label,
    status: status ?? this.status,
    owner: owner ?? this.owner,
    dueDate: dueDate.present ? dueDate.value : this.dueDate,
    dueFromTranscript: dueFromTranscript ?? this.dueFromTranscript,
    noteTitle: noteTitle ?? this.noteTitle,
    noteMode: noteMode ?? this.noteMode,
    categoryIdsJson: categoryIdsJson ?? this.categoryIdsJson,
    syncedAt: syncedAt ?? this.syncedAt,
  );
  LocalTodo copyWithCompanion(LocalTodosCompanion data) {
    return LocalTodo(
      id: data.id.present ? data.id.value : this.id,
      noteId: data.noteId.present ? data.noteId.value : this.noteId,
      label: data.label.present ? data.label.value : this.label,
      status: data.status.present ? data.status.value : this.status,
      owner: data.owner.present ? data.owner.value : this.owner,
      dueDate: data.dueDate.present ? data.dueDate.value : this.dueDate,
      dueFromTranscript: data.dueFromTranscript.present
          ? data.dueFromTranscript.value
          : this.dueFromTranscript,
      noteTitle: data.noteTitle.present ? data.noteTitle.value : this.noteTitle,
      noteMode: data.noteMode.present ? data.noteMode.value : this.noteMode,
      categoryIdsJson: data.categoryIdsJson.present
          ? data.categoryIdsJson.value
          : this.categoryIdsJson,
      syncedAt: data.syncedAt.present ? data.syncedAt.value : this.syncedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LocalTodo(')
          ..write('id: $id, ')
          ..write('noteId: $noteId, ')
          ..write('label: $label, ')
          ..write('status: $status, ')
          ..write('owner: $owner, ')
          ..write('dueDate: $dueDate, ')
          ..write('dueFromTranscript: $dueFromTranscript, ')
          ..write('noteTitle: $noteTitle, ')
          ..write('noteMode: $noteMode, ')
          ..write('categoryIdsJson: $categoryIdsJson, ')
          ..write('syncedAt: $syncedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    noteId,
    label,
    status,
    owner,
    dueDate,
    dueFromTranscript,
    noteTitle,
    noteMode,
    categoryIdsJson,
    syncedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocalTodo &&
          other.id == this.id &&
          other.noteId == this.noteId &&
          other.label == this.label &&
          other.status == this.status &&
          other.owner == this.owner &&
          other.dueDate == this.dueDate &&
          other.dueFromTranscript == this.dueFromTranscript &&
          other.noteTitle == this.noteTitle &&
          other.noteMode == this.noteMode &&
          other.categoryIdsJson == this.categoryIdsJson &&
          other.syncedAt == this.syncedAt);
}

class LocalTodosCompanion extends UpdateCompanion<LocalTodo> {
  final Value<int> id;
  final Value<int?> noteId;
  final Value<String> label;
  final Value<String> status;
  final Value<String> owner;
  final Value<String?> dueDate;
  final Value<bool> dueFromTranscript;
  final Value<String> noteTitle;
  final Value<RecordingMode> noteMode;
  final Value<String> categoryIdsJson;
  final Value<DateTime> syncedAt;
  const LocalTodosCompanion({
    this.id = const Value.absent(),
    this.noteId = const Value.absent(),
    this.label = const Value.absent(),
    this.status = const Value.absent(),
    this.owner = const Value.absent(),
    this.dueDate = const Value.absent(),
    this.dueFromTranscript = const Value.absent(),
    this.noteTitle = const Value.absent(),
    this.noteMode = const Value.absent(),
    this.categoryIdsJson = const Value.absent(),
    this.syncedAt = const Value.absent(),
  });
  LocalTodosCompanion.insert({
    this.id = const Value.absent(),
    this.noteId = const Value.absent(),
    required String label,
    this.status = const Value.absent(),
    this.owner = const Value.absent(),
    this.dueDate = const Value.absent(),
    this.dueFromTranscript = const Value.absent(),
    this.noteTitle = const Value.absent(),
    this.noteMode = const Value.absent(),
    this.categoryIdsJson = const Value.absent(),
    required DateTime syncedAt,
  }) : label = Value(label),
       syncedAt = Value(syncedAt);
  static Insertable<LocalTodo> custom({
    Expression<int>? id,
    Expression<int>? noteId,
    Expression<String>? label,
    Expression<String>? status,
    Expression<String>? owner,
    Expression<String>? dueDate,
    Expression<bool>? dueFromTranscript,
    Expression<String>? noteTitle,
    Expression<String>? noteMode,
    Expression<String>? categoryIdsJson,
    Expression<DateTime>? syncedAt,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (noteId != null) 'note_id': noteId,
      if (label != null) 'label': label,
      if (status != null) 'status': status,
      if (owner != null) 'owner': owner,
      if (dueDate != null) 'due_date': dueDate,
      if (dueFromTranscript != null) 'due_from_transcript': dueFromTranscript,
      if (noteTitle != null) 'note_title': noteTitle,
      if (noteMode != null) 'note_mode': noteMode,
      if (categoryIdsJson != null) 'category_ids_json': categoryIdsJson,
      if (syncedAt != null) 'synced_at': syncedAt,
    });
  }

  LocalTodosCompanion copyWith({
    Value<int>? id,
    Value<int?>? noteId,
    Value<String>? label,
    Value<String>? status,
    Value<String>? owner,
    Value<String?>? dueDate,
    Value<bool>? dueFromTranscript,
    Value<String>? noteTitle,
    Value<RecordingMode>? noteMode,
    Value<String>? categoryIdsJson,
    Value<DateTime>? syncedAt,
  }) {
    return LocalTodosCompanion(
      id: id ?? this.id,
      noteId: noteId ?? this.noteId,
      label: label ?? this.label,
      status: status ?? this.status,
      owner: owner ?? this.owner,
      dueDate: dueDate ?? this.dueDate,
      dueFromTranscript: dueFromTranscript ?? this.dueFromTranscript,
      noteTitle: noteTitle ?? this.noteTitle,
      noteMode: noteMode ?? this.noteMode,
      categoryIdsJson: categoryIdsJson ?? this.categoryIdsJson,
      syncedAt: syncedAt ?? this.syncedAt,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (noteId.present) {
      map['note_id'] = Variable<int>(noteId.value);
    }
    if (label.present) {
      map['label'] = Variable<String>(label.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (owner.present) {
      map['owner'] = Variable<String>(owner.value);
    }
    if (dueDate.present) {
      map['due_date'] = Variable<String>(dueDate.value);
    }
    if (dueFromTranscript.present) {
      map['due_from_transcript'] = Variable<bool>(dueFromTranscript.value);
    }
    if (noteTitle.present) {
      map['note_title'] = Variable<String>(noteTitle.value);
    }
    if (noteMode.present) {
      map['note_mode'] = Variable<String>(
        $LocalTodosTable.$converternoteMode.toSql(noteMode.value),
      );
    }
    if (categoryIdsJson.present) {
      map['category_ids_json'] = Variable<String>(categoryIdsJson.value);
    }
    if (syncedAt.present) {
      map['synced_at'] = Variable<DateTime>(syncedAt.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LocalTodosCompanion(')
          ..write('id: $id, ')
          ..write('noteId: $noteId, ')
          ..write('label: $label, ')
          ..write('status: $status, ')
          ..write('owner: $owner, ')
          ..write('dueDate: $dueDate, ')
          ..write('dueFromTranscript: $dueFromTranscript, ')
          ..write('noteTitle: $noteTitle, ')
          ..write('noteMode: $noteMode, ')
          ..write('categoryIdsJson: $categoryIdsJson, ')
          ..write('syncedAt: $syncedAt')
          ..write(')'))
        .toString();
  }
}

class $LocalTodoCategoriesTable extends LocalTodoCategories
    with TableInfo<$LocalTodoCategoriesTable, LocalTodoCategory> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LocalTodoCategoriesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _colorKeyMeta = const VerificationMeta(
    'colorKey',
  );
  @override
  late final GeneratedColumn<String> colorKey = GeneratedColumn<String>(
    'color_key',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _positionMeta = const VerificationMeta(
    'position',
  );
  @override
  late final GeneratedColumn<int> position = GeneratedColumn<int>(
    'position',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _syncedAtMeta = const VerificationMeta(
    'syncedAt',
  );
  @override
  late final GeneratedColumn<DateTime> syncedAt = GeneratedColumn<DateTime>(
    'synced_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    name,
    colorKey,
    position,
    syncedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'local_todo_categories';
  @override
  VerificationContext validateIntegrity(
    Insertable<LocalTodoCategory> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('color_key')) {
      context.handle(
        _colorKeyMeta,
        colorKey.isAcceptableOrUnknown(data['color_key']!, _colorKeyMeta),
      );
    } else if (isInserting) {
      context.missing(_colorKeyMeta);
    }
    if (data.containsKey('position')) {
      context.handle(
        _positionMeta,
        position.isAcceptableOrUnknown(data['position']!, _positionMeta),
      );
    }
    if (data.containsKey('synced_at')) {
      context.handle(
        _syncedAtMeta,
        syncedAt.isAcceptableOrUnknown(data['synced_at']!, _syncedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_syncedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  LocalTodoCategory map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LocalTodoCategory(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      colorKey: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}color_key'],
      )!,
      position: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}position'],
      )!,
      syncedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}synced_at'],
      )!,
    );
  }

  @override
  $LocalTodoCategoriesTable createAlias(String alias) {
    return $LocalTodoCategoriesTable(attachedDatabase, alias);
  }
}

class LocalTodoCategory extends DataClass
    implements Insertable<LocalTodoCategory> {
  final int id;
  final String name;
  final String colorKey;
  final int position;
  final DateTime syncedAt;
  const LocalTodoCategory({
    required this.id,
    required this.name,
    required this.colorKey,
    required this.position,
    required this.syncedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['name'] = Variable<String>(name);
    map['color_key'] = Variable<String>(colorKey);
    map['position'] = Variable<int>(position);
    map['synced_at'] = Variable<DateTime>(syncedAt);
    return map;
  }

  LocalTodoCategoriesCompanion toCompanion(bool nullToAbsent) {
    return LocalTodoCategoriesCompanion(
      id: Value(id),
      name: Value(name),
      colorKey: Value(colorKey),
      position: Value(position),
      syncedAt: Value(syncedAt),
    );
  }

  factory LocalTodoCategory.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LocalTodoCategory(
      id: serializer.fromJson<int>(json['id']),
      name: serializer.fromJson<String>(json['name']),
      colorKey: serializer.fromJson<String>(json['colorKey']),
      position: serializer.fromJson<int>(json['position']),
      syncedAt: serializer.fromJson<DateTime>(json['syncedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'name': serializer.toJson<String>(name),
      'colorKey': serializer.toJson<String>(colorKey),
      'position': serializer.toJson<int>(position),
      'syncedAt': serializer.toJson<DateTime>(syncedAt),
    };
  }

  LocalTodoCategory copyWith({
    int? id,
    String? name,
    String? colorKey,
    int? position,
    DateTime? syncedAt,
  }) => LocalTodoCategory(
    id: id ?? this.id,
    name: name ?? this.name,
    colorKey: colorKey ?? this.colorKey,
    position: position ?? this.position,
    syncedAt: syncedAt ?? this.syncedAt,
  );
  LocalTodoCategory copyWithCompanion(LocalTodoCategoriesCompanion data) {
    return LocalTodoCategory(
      id: data.id.present ? data.id.value : this.id,
      name: data.name.present ? data.name.value : this.name,
      colorKey: data.colorKey.present ? data.colorKey.value : this.colorKey,
      position: data.position.present ? data.position.value : this.position,
      syncedAt: data.syncedAt.present ? data.syncedAt.value : this.syncedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LocalTodoCategory(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('colorKey: $colorKey, ')
          ..write('position: $position, ')
          ..write('syncedAt: $syncedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(id, name, colorKey, position, syncedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocalTodoCategory &&
          other.id == this.id &&
          other.name == this.name &&
          other.colorKey == this.colorKey &&
          other.position == this.position &&
          other.syncedAt == this.syncedAt);
}

class LocalTodoCategoriesCompanion extends UpdateCompanion<LocalTodoCategory> {
  final Value<int> id;
  final Value<String> name;
  final Value<String> colorKey;
  final Value<int> position;
  final Value<DateTime> syncedAt;
  const LocalTodoCategoriesCompanion({
    this.id = const Value.absent(),
    this.name = const Value.absent(),
    this.colorKey = const Value.absent(),
    this.position = const Value.absent(),
    this.syncedAt = const Value.absent(),
  });
  LocalTodoCategoriesCompanion.insert({
    this.id = const Value.absent(),
    required String name,
    required String colorKey,
    this.position = const Value.absent(),
    required DateTime syncedAt,
  }) : name = Value(name),
       colorKey = Value(colorKey),
       syncedAt = Value(syncedAt);
  static Insertable<LocalTodoCategory> custom({
    Expression<int>? id,
    Expression<String>? name,
    Expression<String>? colorKey,
    Expression<int>? position,
    Expression<DateTime>? syncedAt,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (name != null) 'name': name,
      if (colorKey != null) 'color_key': colorKey,
      if (position != null) 'position': position,
      if (syncedAt != null) 'synced_at': syncedAt,
    });
  }

  LocalTodoCategoriesCompanion copyWith({
    Value<int>? id,
    Value<String>? name,
    Value<String>? colorKey,
    Value<int>? position,
    Value<DateTime>? syncedAt,
  }) {
    return LocalTodoCategoriesCompanion(
      id: id ?? this.id,
      name: name ?? this.name,
      colorKey: colorKey ?? this.colorKey,
      position: position ?? this.position,
      syncedAt: syncedAt ?? this.syncedAt,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (colorKey.present) {
      map['color_key'] = Variable<String>(colorKey.value);
    }
    if (position.present) {
      map['position'] = Variable<int>(position.value);
    }
    if (syncedAt.present) {
      map['synced_at'] = Variable<DateTime>(syncedAt.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LocalTodoCategoriesCompanion(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('colorKey: $colorKey, ')
          ..write('position: $position, ')
          ..write('syncedAt: $syncedAt')
          ..write(')'))
        .toString();
  }
}

class $LocalNoteDraftsTable extends LocalNoteDrafts
    with TableInfo<$LocalNoteDraftsTable, LocalNoteDraft> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LocalNoteDraftsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _noteIdMeta = const VerificationMeta('noteId');
  @override
  late final GeneratedColumn<int> noteId = GeneratedColumn<int>(
    'note_id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _baseRevMeta = const VerificationMeta(
    'baseRev',
  );
  @override
  late final GeneratedColumn<int> baseRev = GeneratedColumn<int>(
    'base_rev',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _categoryMeta = const VerificationMeta(
    'category',
  );
  @override
  late final GeneratedColumn<String> category = GeneratedColumn<String>(
    'category',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _tagsJsonMeta = const VerificationMeta(
    'tagsJson',
  );
  @override
  late final GeneratedColumn<String> tagsJson = GeneratedColumn<String>(
    'tags_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('[]'),
  );
  static const VerificationMeta _summaryMeta = const VerificationMeta(
    'summary',
  );
  @override
  late final GeneratedColumn<String> summary = GeneratedColumn<String>(
    'summary',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _cleanedTextMeta = const VerificationMeta(
    'cleanedText',
  );
  @override
  late final GeneratedColumn<String> cleanedText = GeneratedColumn<String>(
    'cleaned_text',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _rawTranscriptMeta = const VerificationMeta(
    'rawTranscript',
  );
  @override
  late final GeneratedColumn<String> rawTranscript = GeneratedColumn<String>(
    'raw_transcript',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<DateTime> updatedAt = GeneratedColumn<DateTime>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    noteId,
    baseRev,
    title,
    category,
    tagsJson,
    summary,
    cleanedText,
    rawTranscript,
    updatedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'local_note_drafts';
  @override
  VerificationContext validateIntegrity(
    Insertable<LocalNoteDraft> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('note_id')) {
      context.handle(
        _noteIdMeta,
        noteId.isAcceptableOrUnknown(data['note_id']!, _noteIdMeta),
      );
    }
    if (data.containsKey('base_rev')) {
      context.handle(
        _baseRevMeta,
        baseRev.isAcceptableOrUnknown(data['base_rev']!, _baseRevMeta),
      );
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    }
    if (data.containsKey('category')) {
      context.handle(
        _categoryMeta,
        category.isAcceptableOrUnknown(data['category']!, _categoryMeta),
      );
    }
    if (data.containsKey('tags_json')) {
      context.handle(
        _tagsJsonMeta,
        tagsJson.isAcceptableOrUnknown(data['tags_json']!, _tagsJsonMeta),
      );
    }
    if (data.containsKey('summary')) {
      context.handle(
        _summaryMeta,
        summary.isAcceptableOrUnknown(data['summary']!, _summaryMeta),
      );
    }
    if (data.containsKey('cleaned_text')) {
      context.handle(
        _cleanedTextMeta,
        cleanedText.isAcceptableOrUnknown(
          data['cleaned_text']!,
          _cleanedTextMeta,
        ),
      );
    }
    if (data.containsKey('raw_transcript')) {
      context.handle(
        _rawTranscriptMeta,
        rawTranscript.isAcceptableOrUnknown(
          data['raw_transcript']!,
          _rawTranscriptMeta,
        ),
      );
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {noteId};
  @override
  LocalNoteDraft map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LocalNoteDraft(
      noteId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}note_id'],
      )!,
      baseRev: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}base_rev'],
      )!,
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      )!,
      category: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}category'],
      )!,
      tagsJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}tags_json'],
      )!,
      summary: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}summary'],
      )!,
      cleanedText: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}cleaned_text'],
      )!,
      rawTranscript: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}raw_transcript'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}updated_at'],
      )!,
    );
  }

  @override
  $LocalNoteDraftsTable createAlias(String alias) {
    return $LocalNoteDraftsTable(attachedDatabase, alias);
  }
}

class LocalNoteDraft extends DataClass implements Insertable<LocalNoteDraft> {
  final int noteId;
  final int baseRev;
  final String title;
  final String category;
  final String tagsJson;
  final String summary;
  final String cleanedText;
  final String rawTranscript;
  final DateTime updatedAt;
  const LocalNoteDraft({
    required this.noteId,
    required this.baseRev,
    required this.title,
    required this.category,
    required this.tagsJson,
    required this.summary,
    required this.cleanedText,
    required this.rawTranscript,
    required this.updatedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['note_id'] = Variable<int>(noteId);
    map['base_rev'] = Variable<int>(baseRev);
    map['title'] = Variable<String>(title);
    map['category'] = Variable<String>(category);
    map['tags_json'] = Variable<String>(tagsJson);
    map['summary'] = Variable<String>(summary);
    map['cleaned_text'] = Variable<String>(cleanedText);
    map['raw_transcript'] = Variable<String>(rawTranscript);
    map['updated_at'] = Variable<DateTime>(updatedAt);
    return map;
  }

  LocalNoteDraftsCompanion toCompanion(bool nullToAbsent) {
    return LocalNoteDraftsCompanion(
      noteId: Value(noteId),
      baseRev: Value(baseRev),
      title: Value(title),
      category: Value(category),
      tagsJson: Value(tagsJson),
      summary: Value(summary),
      cleanedText: Value(cleanedText),
      rawTranscript: Value(rawTranscript),
      updatedAt: Value(updatedAt),
    );
  }

  factory LocalNoteDraft.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LocalNoteDraft(
      noteId: serializer.fromJson<int>(json['noteId']),
      baseRev: serializer.fromJson<int>(json['baseRev']),
      title: serializer.fromJson<String>(json['title']),
      category: serializer.fromJson<String>(json['category']),
      tagsJson: serializer.fromJson<String>(json['tagsJson']),
      summary: serializer.fromJson<String>(json['summary']),
      cleanedText: serializer.fromJson<String>(json['cleanedText']),
      rawTranscript: serializer.fromJson<String>(json['rawTranscript']),
      updatedAt: serializer.fromJson<DateTime>(json['updatedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'noteId': serializer.toJson<int>(noteId),
      'baseRev': serializer.toJson<int>(baseRev),
      'title': serializer.toJson<String>(title),
      'category': serializer.toJson<String>(category),
      'tagsJson': serializer.toJson<String>(tagsJson),
      'summary': serializer.toJson<String>(summary),
      'cleanedText': serializer.toJson<String>(cleanedText),
      'rawTranscript': serializer.toJson<String>(rawTranscript),
      'updatedAt': serializer.toJson<DateTime>(updatedAt),
    };
  }

  LocalNoteDraft copyWith({
    int? noteId,
    int? baseRev,
    String? title,
    String? category,
    String? tagsJson,
    String? summary,
    String? cleanedText,
    String? rawTranscript,
    DateTime? updatedAt,
  }) => LocalNoteDraft(
    noteId: noteId ?? this.noteId,
    baseRev: baseRev ?? this.baseRev,
    title: title ?? this.title,
    category: category ?? this.category,
    tagsJson: tagsJson ?? this.tagsJson,
    summary: summary ?? this.summary,
    cleanedText: cleanedText ?? this.cleanedText,
    rawTranscript: rawTranscript ?? this.rawTranscript,
    updatedAt: updatedAt ?? this.updatedAt,
  );
  LocalNoteDraft copyWithCompanion(LocalNoteDraftsCompanion data) {
    return LocalNoteDraft(
      noteId: data.noteId.present ? data.noteId.value : this.noteId,
      baseRev: data.baseRev.present ? data.baseRev.value : this.baseRev,
      title: data.title.present ? data.title.value : this.title,
      category: data.category.present ? data.category.value : this.category,
      tagsJson: data.tagsJson.present ? data.tagsJson.value : this.tagsJson,
      summary: data.summary.present ? data.summary.value : this.summary,
      cleanedText: data.cleanedText.present
          ? data.cleanedText.value
          : this.cleanedText,
      rawTranscript: data.rawTranscript.present
          ? data.rawTranscript.value
          : this.rawTranscript,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LocalNoteDraft(')
          ..write('noteId: $noteId, ')
          ..write('baseRev: $baseRev, ')
          ..write('title: $title, ')
          ..write('category: $category, ')
          ..write('tagsJson: $tagsJson, ')
          ..write('summary: $summary, ')
          ..write('cleanedText: $cleanedText, ')
          ..write('rawTranscript: $rawTranscript, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    noteId,
    baseRev,
    title,
    category,
    tagsJson,
    summary,
    cleanedText,
    rawTranscript,
    updatedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocalNoteDraft &&
          other.noteId == this.noteId &&
          other.baseRev == this.baseRev &&
          other.title == this.title &&
          other.category == this.category &&
          other.tagsJson == this.tagsJson &&
          other.summary == this.summary &&
          other.cleanedText == this.cleanedText &&
          other.rawTranscript == this.rawTranscript &&
          other.updatedAt == this.updatedAt);
}

class LocalNoteDraftsCompanion extends UpdateCompanion<LocalNoteDraft> {
  final Value<int> noteId;
  final Value<int> baseRev;
  final Value<String> title;
  final Value<String> category;
  final Value<String> tagsJson;
  final Value<String> summary;
  final Value<String> cleanedText;
  final Value<String> rawTranscript;
  final Value<DateTime> updatedAt;
  const LocalNoteDraftsCompanion({
    this.noteId = const Value.absent(),
    this.baseRev = const Value.absent(),
    this.title = const Value.absent(),
    this.category = const Value.absent(),
    this.tagsJson = const Value.absent(),
    this.summary = const Value.absent(),
    this.cleanedText = const Value.absent(),
    this.rawTranscript = const Value.absent(),
    this.updatedAt = const Value.absent(),
  });
  LocalNoteDraftsCompanion.insert({
    this.noteId = const Value.absent(),
    this.baseRev = const Value.absent(),
    this.title = const Value.absent(),
    this.category = const Value.absent(),
    this.tagsJson = const Value.absent(),
    this.summary = const Value.absent(),
    this.cleanedText = const Value.absent(),
    this.rawTranscript = const Value.absent(),
    required DateTime updatedAt,
  }) : updatedAt = Value(updatedAt);
  static Insertable<LocalNoteDraft> custom({
    Expression<int>? noteId,
    Expression<int>? baseRev,
    Expression<String>? title,
    Expression<String>? category,
    Expression<String>? tagsJson,
    Expression<String>? summary,
    Expression<String>? cleanedText,
    Expression<String>? rawTranscript,
    Expression<DateTime>? updatedAt,
  }) {
    return RawValuesInsertable({
      if (noteId != null) 'note_id': noteId,
      if (baseRev != null) 'base_rev': baseRev,
      if (title != null) 'title': title,
      if (category != null) 'category': category,
      if (tagsJson != null) 'tags_json': tagsJson,
      if (summary != null) 'summary': summary,
      if (cleanedText != null) 'cleaned_text': cleanedText,
      if (rawTranscript != null) 'raw_transcript': rawTranscript,
      if (updatedAt != null) 'updated_at': updatedAt,
    });
  }

  LocalNoteDraftsCompanion copyWith({
    Value<int>? noteId,
    Value<int>? baseRev,
    Value<String>? title,
    Value<String>? category,
    Value<String>? tagsJson,
    Value<String>? summary,
    Value<String>? cleanedText,
    Value<String>? rawTranscript,
    Value<DateTime>? updatedAt,
  }) {
    return LocalNoteDraftsCompanion(
      noteId: noteId ?? this.noteId,
      baseRev: baseRev ?? this.baseRev,
      title: title ?? this.title,
      category: category ?? this.category,
      tagsJson: tagsJson ?? this.tagsJson,
      summary: summary ?? this.summary,
      cleanedText: cleanedText ?? this.cleanedText,
      rawTranscript: rawTranscript ?? this.rawTranscript,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (noteId.present) {
      map['note_id'] = Variable<int>(noteId.value);
    }
    if (baseRev.present) {
      map['base_rev'] = Variable<int>(baseRev.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (category.present) {
      map['category'] = Variable<String>(category.value);
    }
    if (tagsJson.present) {
      map['tags_json'] = Variable<String>(tagsJson.value);
    }
    if (summary.present) {
      map['summary'] = Variable<String>(summary.value);
    }
    if (cleanedText.present) {
      map['cleaned_text'] = Variable<String>(cleanedText.value);
    }
    if (rawTranscript.present) {
      map['raw_transcript'] = Variable<String>(rawTranscript.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<DateTime>(updatedAt.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LocalNoteDraftsCompanion(')
          ..write('noteId: $noteId, ')
          ..write('baseRev: $baseRev, ')
          ..write('title: $title, ')
          ..write('category: $category, ')
          ..write('tagsJson: $tagsJson, ')
          ..write('summary: $summary, ')
          ..write('cleanedText: $cleanedText, ')
          ..write('rawTranscript: $rawTranscript, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }
}

abstract class _$PsDatabase extends GeneratedDatabase {
  _$PsDatabase(QueryExecutor e) : super(e);
  $PsDatabaseManager get managers => $PsDatabaseManager(this);
  late final $LocalRecordingsTable localRecordings = $LocalRecordingsTable(
    this,
  );
  late final $LocalNotesTable localNotes = $LocalNotesTable(this);
  late final $LocalTodosTable localTodos = $LocalTodosTable(this);
  late final $LocalTodoCategoriesTable localTodoCategories =
      $LocalTodoCategoriesTable(this);
  late final $LocalNoteDraftsTable localNoteDrafts = $LocalNoteDraftsTable(
    this,
  );
  late final LocalRecordingsDao localRecordingsDao = LocalRecordingsDao(
    this as PsDatabase,
  );
  late final LibraryCacheDao libraryCacheDao = LibraryCacheDao(
    this as PsDatabase,
  );
  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      allSchemaEntities.whereType<TableInfo<Table, Object?>>();
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [
    localRecordings,
    localNotes,
    localTodos,
    localTodoCategories,
    localNoteDrafts,
  ];
}

typedef $$LocalRecordingsTableCreateCompanionBuilder =
    LocalRecordingsCompanion Function({
      required String uid,
      required RecordingMode mode,
      required DateTime startedAt,
      Value<int> durationS,
      required String filePath,
      Value<int> bytesTotal,
      Value<int> chunksTotal,
      Value<int> chunksAcked,
      Value<RecordingState> state,
      Value<DateTime?> consentAt,
      Value<String?> lastError,
      Value<int> attemptCount,
      Value<String> captureSource,
      Value<double> peakLevel,
      Value<String?> deletionAccount,
      Value<int?> noteId,
      Value<int> rowid,
    });
typedef $$LocalRecordingsTableUpdateCompanionBuilder =
    LocalRecordingsCompanion Function({
      Value<String> uid,
      Value<RecordingMode> mode,
      Value<DateTime> startedAt,
      Value<int> durationS,
      Value<String> filePath,
      Value<int> bytesTotal,
      Value<int> chunksTotal,
      Value<int> chunksAcked,
      Value<RecordingState> state,
      Value<DateTime?> consentAt,
      Value<String?> lastError,
      Value<int> attemptCount,
      Value<String> captureSource,
      Value<double> peakLevel,
      Value<String?> deletionAccount,
      Value<int?> noteId,
      Value<int> rowid,
    });

class $$LocalRecordingsTableFilterComposer
    extends Composer<_$PsDatabase, $LocalRecordingsTable> {
  $$LocalRecordingsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get uid => $composableBuilder(
    column: $table.uid,
    builder: (column) => ColumnFilters(column),
  );

  ColumnWithTypeConverterFilters<RecordingMode, RecordingMode, String>
  get mode => $composableBuilder(
    column: $table.mode,
    builder: (column) => ColumnWithTypeConverterFilters(column),
  );

  ColumnFilters<DateTime> get startedAt => $composableBuilder(
    column: $table.startedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get durationS => $composableBuilder(
    column: $table.durationS,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get filePath => $composableBuilder(
    column: $table.filePath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get bytesTotal => $composableBuilder(
    column: $table.bytesTotal,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get chunksTotal => $composableBuilder(
    column: $table.chunksTotal,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get chunksAcked => $composableBuilder(
    column: $table.chunksAcked,
    builder: (column) => ColumnFilters(column),
  );

  ColumnWithTypeConverterFilters<RecordingState, RecordingState, String>
  get state => $composableBuilder(
    column: $table.state,
    builder: (column) => ColumnWithTypeConverterFilters(column),
  );

  ColumnFilters<DateTime> get consentAt => $composableBuilder(
    column: $table.consentAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get lastError => $composableBuilder(
    column: $table.lastError,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get attemptCount => $composableBuilder(
    column: $table.attemptCount,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get captureSource => $composableBuilder(
    column: $table.captureSource,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get peakLevel => $composableBuilder(
    column: $table.peakLevel,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get deletionAccount => $composableBuilder(
    column: $table.deletionAccount,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get noteId => $composableBuilder(
    column: $table.noteId,
    builder: (column) => ColumnFilters(column),
  );
}

class $$LocalRecordingsTableOrderingComposer
    extends Composer<_$PsDatabase, $LocalRecordingsTable> {
  $$LocalRecordingsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get uid => $composableBuilder(
    column: $table.uid,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get mode => $composableBuilder(
    column: $table.mode,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get startedAt => $composableBuilder(
    column: $table.startedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get durationS => $composableBuilder(
    column: $table.durationS,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get filePath => $composableBuilder(
    column: $table.filePath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get bytesTotal => $composableBuilder(
    column: $table.bytesTotal,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get chunksTotal => $composableBuilder(
    column: $table.chunksTotal,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get chunksAcked => $composableBuilder(
    column: $table.chunksAcked,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get state => $composableBuilder(
    column: $table.state,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get consentAt => $composableBuilder(
    column: $table.consentAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get lastError => $composableBuilder(
    column: $table.lastError,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get attemptCount => $composableBuilder(
    column: $table.attemptCount,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get captureSource => $composableBuilder(
    column: $table.captureSource,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get peakLevel => $composableBuilder(
    column: $table.peakLevel,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get deletionAccount => $composableBuilder(
    column: $table.deletionAccount,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get noteId => $composableBuilder(
    column: $table.noteId,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$LocalRecordingsTableAnnotationComposer
    extends Composer<_$PsDatabase, $LocalRecordingsTable> {
  $$LocalRecordingsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get uid =>
      $composableBuilder(column: $table.uid, builder: (column) => column);

  GeneratedColumnWithTypeConverter<RecordingMode, String> get mode =>
      $composableBuilder(column: $table.mode, builder: (column) => column);

  GeneratedColumn<DateTime> get startedAt =>
      $composableBuilder(column: $table.startedAt, builder: (column) => column);

  GeneratedColumn<int> get durationS =>
      $composableBuilder(column: $table.durationS, builder: (column) => column);

  GeneratedColumn<String> get filePath =>
      $composableBuilder(column: $table.filePath, builder: (column) => column);

  GeneratedColumn<int> get bytesTotal => $composableBuilder(
    column: $table.bytesTotal,
    builder: (column) => column,
  );

  GeneratedColumn<int> get chunksTotal => $composableBuilder(
    column: $table.chunksTotal,
    builder: (column) => column,
  );

  GeneratedColumn<int> get chunksAcked => $composableBuilder(
    column: $table.chunksAcked,
    builder: (column) => column,
  );

  GeneratedColumnWithTypeConverter<RecordingState, String> get state =>
      $composableBuilder(column: $table.state, builder: (column) => column);

  GeneratedColumn<DateTime> get consentAt =>
      $composableBuilder(column: $table.consentAt, builder: (column) => column);

  GeneratedColumn<String> get lastError =>
      $composableBuilder(column: $table.lastError, builder: (column) => column);

  GeneratedColumn<int> get attemptCount => $composableBuilder(
    column: $table.attemptCount,
    builder: (column) => column,
  );

  GeneratedColumn<String> get captureSource => $composableBuilder(
    column: $table.captureSource,
    builder: (column) => column,
  );

  GeneratedColumn<double> get peakLevel =>
      $composableBuilder(column: $table.peakLevel, builder: (column) => column);

  GeneratedColumn<String> get deletionAccount => $composableBuilder(
    column: $table.deletionAccount,
    builder: (column) => column,
  );

  GeneratedColumn<int> get noteId =>
      $composableBuilder(column: $table.noteId, builder: (column) => column);
}

class $$LocalRecordingsTableTableManager
    extends
        RootTableManager<
          _$PsDatabase,
          $LocalRecordingsTable,
          LocalRecording,
          $$LocalRecordingsTableFilterComposer,
          $$LocalRecordingsTableOrderingComposer,
          $$LocalRecordingsTableAnnotationComposer,
          $$LocalRecordingsTableCreateCompanionBuilder,
          $$LocalRecordingsTableUpdateCompanionBuilder,
          (
            LocalRecording,
            BaseReferences<_$PsDatabase, $LocalRecordingsTable, LocalRecording>,
          ),
          LocalRecording,
          PrefetchHooks Function()
        > {
  $$LocalRecordingsTableTableManager(
    _$PsDatabase db,
    $LocalRecordingsTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$LocalRecordingsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$LocalRecordingsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$LocalRecordingsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> uid = const Value.absent(),
                Value<RecordingMode> mode = const Value.absent(),
                Value<DateTime> startedAt = const Value.absent(),
                Value<int> durationS = const Value.absent(),
                Value<String> filePath = const Value.absent(),
                Value<int> bytesTotal = const Value.absent(),
                Value<int> chunksTotal = const Value.absent(),
                Value<int> chunksAcked = const Value.absent(),
                Value<RecordingState> state = const Value.absent(),
                Value<DateTime?> consentAt = const Value.absent(),
                Value<String?> lastError = const Value.absent(),
                Value<int> attemptCount = const Value.absent(),
                Value<String> captureSource = const Value.absent(),
                Value<double> peakLevel = const Value.absent(),
                Value<String?> deletionAccount = const Value.absent(),
                Value<int?> noteId = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => LocalRecordingsCompanion(
                uid: uid,
                mode: mode,
                startedAt: startedAt,
                durationS: durationS,
                filePath: filePath,
                bytesTotal: bytesTotal,
                chunksTotal: chunksTotal,
                chunksAcked: chunksAcked,
                state: state,
                consentAt: consentAt,
                lastError: lastError,
                attemptCount: attemptCount,
                captureSource: captureSource,
                peakLevel: peakLevel,
                deletionAccount: deletionAccount,
                noteId: noteId,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String uid,
                required RecordingMode mode,
                required DateTime startedAt,
                Value<int> durationS = const Value.absent(),
                required String filePath,
                Value<int> bytesTotal = const Value.absent(),
                Value<int> chunksTotal = const Value.absent(),
                Value<int> chunksAcked = const Value.absent(),
                Value<RecordingState> state = const Value.absent(),
                Value<DateTime?> consentAt = const Value.absent(),
                Value<String?> lastError = const Value.absent(),
                Value<int> attemptCount = const Value.absent(),
                Value<String> captureSource = const Value.absent(),
                Value<double> peakLevel = const Value.absent(),
                Value<String?> deletionAccount = const Value.absent(),
                Value<int?> noteId = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => LocalRecordingsCompanion.insert(
                uid: uid,
                mode: mode,
                startedAt: startedAt,
                durationS: durationS,
                filePath: filePath,
                bytesTotal: bytesTotal,
                chunksTotal: chunksTotal,
                chunksAcked: chunksAcked,
                state: state,
                consentAt: consentAt,
                lastError: lastError,
                attemptCount: attemptCount,
                captureSource: captureSource,
                peakLevel: peakLevel,
                deletionAccount: deletionAccount,
                noteId: noteId,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$LocalRecordingsTable, LocalRecording>(table),
                  BaseReferences<
                    _$PsDatabase,
                    $LocalRecordingsTable,
                    LocalRecording
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$LocalRecordingsTableProcessedTableManager =
    ProcessedTableManager<
      _$PsDatabase,
      $LocalRecordingsTable,
      LocalRecording,
      $$LocalRecordingsTableFilterComposer,
      $$LocalRecordingsTableOrderingComposer,
      $$LocalRecordingsTableAnnotationComposer,
      $$LocalRecordingsTableCreateCompanionBuilder,
      $$LocalRecordingsTableUpdateCompanionBuilder,
      (
        LocalRecording,
        BaseReferences<_$PsDatabase, $LocalRecordingsTable, LocalRecording>,
      ),
      LocalRecording,
      PrefetchHooks Function()
    >;
typedef $$LocalNotesTableCreateCompanionBuilder = LocalNotesCompanion Function({
  Value<int> id,
  required String uid,
  Value<String> title,
  Value<String> category,
  required RecordingMode mode,
  Value<String> tags,
  Value<String> body,
  required DateTime createdAt,
  Value<int> durationS,
  Value<bool> unread,
  Value<String> enrichStatus,
  Value<int> openTodoCount,
  required DateTime syncedAt,
  Value<String> rawTranscript,
  Value<String> cleanedText,
  Value<String> summary,
  Value<String> topicsJson,
  Value<String> openJson,
  Value<int> noteRev,
  Value<DateTime?> editedAt,
  Value<bool> canRestoreOriginalTranscript,
  Value<bool> canRestoreOriginalSummary,
});
typedef $$LocalNotesTableUpdateCompanionBuilder = LocalNotesCompanion Function({
  Value<int> id,
  Value<String> uid,
  Value<String> title,
  Value<String> category,
  Value<RecordingMode> mode,
  Value<String> tags,
  Value<String> body,
  Value<DateTime> createdAt,
  Value<int> durationS,
  Value<bool> unread,
  Value<String> enrichStatus,
  Value<int> openTodoCount,
  Value<DateTime> syncedAt,
  Value<String> rawTranscript,
  Value<String> cleanedText,
  Value<String> summary,
  Value<String> topicsJson,
  Value<String> openJson,
  Value<int> noteRev,
  Value<DateTime?> editedAt,
  Value<bool> canRestoreOriginalTranscript,
  Value<bool> canRestoreOriginalSummary,
});

class $$LocalNotesTableFilterComposer
    extends Composer<_$PsDatabase, $LocalNotesTable> {
  $$LocalNotesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get uid => $composableBuilder(
    column: $table.uid,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get category => $composableBuilder(
    column: $table.category,
    builder: (column) => ColumnFilters(column),
  );

  ColumnWithTypeConverterFilters<RecordingMode, RecordingMode, String>
  get mode => $composableBuilder(
    column: $table.mode,
    builder: (column) => ColumnWithTypeConverterFilters(column),
  );

  ColumnFilters<String> get tags => $composableBuilder(
    column: $table.tags,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get body => $composableBuilder(
    column: $table.body,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get durationS => $composableBuilder(
    column: $table.durationS,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get unread => $composableBuilder(
    column: $table.unread,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get enrichStatus => $composableBuilder(
    column: $table.enrichStatus,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get openTodoCount => $composableBuilder(
    column: $table.openTodoCount,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get syncedAt => $composableBuilder(
    column: $table.syncedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get rawTranscript => $composableBuilder(
    column: $table.rawTranscript,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get cleanedText => $composableBuilder(
    column: $table.cleanedText,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get summary => $composableBuilder(
    column: $table.summary,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get topicsJson => $composableBuilder(
    column: $table.topicsJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get openJson => $composableBuilder(
    column: $table.openJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get noteRev => $composableBuilder(
    column: $table.noteRev,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get editedAt => $composableBuilder(
    column: $table.editedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get canRestoreOriginalTranscript => $composableBuilder(
    column: $table.canRestoreOriginalTranscript,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get canRestoreOriginalSummary => $composableBuilder(
    column: $table.canRestoreOriginalSummary,
    builder: (column) => ColumnFilters(column),
  );
}

class $$LocalNotesTableOrderingComposer
    extends Composer<_$PsDatabase, $LocalNotesTable> {
  $$LocalNotesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get uid => $composableBuilder(
    column: $table.uid,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get category => $composableBuilder(
    column: $table.category,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get mode => $composableBuilder(
    column: $table.mode,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get tags => $composableBuilder(
    column: $table.tags,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get body => $composableBuilder(
    column: $table.body,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get durationS => $composableBuilder(
    column: $table.durationS,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get unread => $composableBuilder(
    column: $table.unread,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get enrichStatus => $composableBuilder(
    column: $table.enrichStatus,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get openTodoCount => $composableBuilder(
    column: $table.openTodoCount,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get syncedAt => $composableBuilder(
    column: $table.syncedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get rawTranscript => $composableBuilder(
    column: $table.rawTranscript,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get cleanedText => $composableBuilder(
    column: $table.cleanedText,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get summary => $composableBuilder(
    column: $table.summary,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get topicsJson => $composableBuilder(
    column: $table.topicsJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get openJson => $composableBuilder(
    column: $table.openJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get noteRev => $composableBuilder(
    column: $table.noteRev,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get editedAt => $composableBuilder(
    column: $table.editedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get canRestoreOriginalTranscript => $composableBuilder(
    column: $table.canRestoreOriginalTranscript,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get canRestoreOriginalSummary => $composableBuilder(
    column: $table.canRestoreOriginalSummary,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$LocalNotesTableAnnotationComposer
    extends Composer<_$PsDatabase, $LocalNotesTable> {
  $$LocalNotesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get uid =>
      $composableBuilder(column: $table.uid, builder: (column) => column);

  GeneratedColumn<String> get title =>
      $composableBuilder(column: $table.title, builder: (column) => column);

  GeneratedColumn<String> get category =>
      $composableBuilder(column: $table.category, builder: (column) => column);

  GeneratedColumnWithTypeConverter<RecordingMode, String> get mode =>
      $composableBuilder(column: $table.mode, builder: (column) => column);

  GeneratedColumn<String> get tags =>
      $composableBuilder(column: $table.tags, builder: (column) => column);

  GeneratedColumn<String> get body =>
      $composableBuilder(column: $table.body, builder: (column) => column);

  GeneratedColumn<DateTime> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<int> get durationS =>
      $composableBuilder(column: $table.durationS, builder: (column) => column);

  GeneratedColumn<bool> get unread =>
      $composableBuilder(column: $table.unread, builder: (column) => column);

  GeneratedColumn<String> get enrichStatus => $composableBuilder(
    column: $table.enrichStatus,
    builder: (column) => column,
  );

  GeneratedColumn<int> get openTodoCount => $composableBuilder(
    column: $table.openTodoCount,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get syncedAt =>
      $composableBuilder(column: $table.syncedAt, builder: (column) => column);

  GeneratedColumn<String> get rawTranscript => $composableBuilder(
    column: $table.rawTranscript,
    builder: (column) => column,
  );

  GeneratedColumn<String> get cleanedText => $composableBuilder(
    column: $table.cleanedText,
    builder: (column) => column,
  );

  GeneratedColumn<String> get summary =>
      $composableBuilder(column: $table.summary, builder: (column) => column);

  GeneratedColumn<String> get topicsJson => $composableBuilder(
    column: $table.topicsJson,
    builder: (column) => column,
  );

  GeneratedColumn<String> get openJson =>
      $composableBuilder(column: $table.openJson, builder: (column) => column);

  GeneratedColumn<int> get noteRev =>
      $composableBuilder(column: $table.noteRev, builder: (column) => column);

  GeneratedColumn<DateTime> get editedAt =>
      $composableBuilder(column: $table.editedAt, builder: (column) => column);

  GeneratedColumn<bool> get canRestoreOriginalTranscript => $composableBuilder(
    column: $table.canRestoreOriginalTranscript,
    builder: (column) => column,
  );

  GeneratedColumn<bool> get canRestoreOriginalSummary => $composableBuilder(
    column: $table.canRestoreOriginalSummary,
    builder: (column) => column,
  );
}

class $$LocalNotesTableTableManager
    extends
        RootTableManager<
          _$PsDatabase,
          $LocalNotesTable,
          LocalNote,
          $$LocalNotesTableFilterComposer,
          $$LocalNotesTableOrderingComposer,
          $$LocalNotesTableAnnotationComposer,
          $$LocalNotesTableCreateCompanionBuilder,
          $$LocalNotesTableUpdateCompanionBuilder,
          (
            LocalNote,
            BaseReferences<_$PsDatabase, $LocalNotesTable, LocalNote>,
          ),
          LocalNote,
          PrefetchHooks Function()
        > {
  $$LocalNotesTableTableManager(_$PsDatabase db, $LocalNotesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$LocalNotesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$LocalNotesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$LocalNotesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> uid = const Value.absent(),
                Value<String> title = const Value.absent(),
                Value<String> category = const Value.absent(),
                Value<RecordingMode> mode = const Value.absent(),
                Value<String> tags = const Value.absent(),
                Value<String> body = const Value.absent(),
                Value<DateTime> createdAt = const Value.absent(),
                Value<int> durationS = const Value.absent(),
                Value<bool> unread = const Value.absent(),
                Value<String> enrichStatus = const Value.absent(),
                Value<int> openTodoCount = const Value.absent(),
                Value<DateTime> syncedAt = const Value.absent(),
                Value<String> rawTranscript = const Value.absent(),
                Value<String> cleanedText = const Value.absent(),
                Value<String> summary = const Value.absent(),
                Value<String> topicsJson = const Value.absent(),
                Value<String> openJson = const Value.absent(),
                Value<int> noteRev = const Value.absent(),
                Value<DateTime?> editedAt = const Value.absent(),
                Value<bool> canRestoreOriginalTranscript = const Value.absent(),
                Value<bool> canRestoreOriginalSummary = const Value.absent(),
              }) => LocalNotesCompanion(
                id: id,
                uid: uid,
                title: title,
                category: category,
                mode: mode,
                tags: tags,
                body: body,
                createdAt: createdAt,
                durationS: durationS,
                unread: unread,
                enrichStatus: enrichStatus,
                openTodoCount: openTodoCount,
                syncedAt: syncedAt,
                rawTranscript: rawTranscript,
                cleanedText: cleanedText,
                summary: summary,
                topicsJson: topicsJson,
                openJson: openJson,
                noteRev: noteRev,
                editedAt: editedAt,
                canRestoreOriginalTranscript: canRestoreOriginalTranscript,
                canRestoreOriginalSummary: canRestoreOriginalSummary,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String uid,
                Value<String> title = const Value.absent(),
                Value<String> category = const Value.absent(),
                required RecordingMode mode,
                Value<String> tags = const Value.absent(),
                Value<String> body = const Value.absent(),
                required DateTime createdAt,
                Value<int> durationS = const Value.absent(),
                Value<bool> unread = const Value.absent(),
                Value<String> enrichStatus = const Value.absent(),
                Value<int> openTodoCount = const Value.absent(),
                required DateTime syncedAt,
                Value<String> rawTranscript = const Value.absent(),
                Value<String> cleanedText = const Value.absent(),
                Value<String> summary = const Value.absent(),
                Value<String> topicsJson = const Value.absent(),
                Value<String> openJson = const Value.absent(),
                Value<int> noteRev = const Value.absent(),
                Value<DateTime?> editedAt = const Value.absent(),
                Value<bool> canRestoreOriginalTranscript = const Value.absent(),
                Value<bool> canRestoreOriginalSummary = const Value.absent(),
              }) => LocalNotesCompanion.insert(
                id: id,
                uid: uid,
                title: title,
                category: category,
                mode: mode,
                tags: tags,
                body: body,
                createdAt: createdAt,
                durationS: durationS,
                unread: unread,
                enrichStatus: enrichStatus,
                openTodoCount: openTodoCount,
                syncedAt: syncedAt,
                rawTranscript: rawTranscript,
                cleanedText: cleanedText,
                summary: summary,
                topicsJson: topicsJson,
                openJson: openJson,
                noteRev: noteRev,
                editedAt: editedAt,
                canRestoreOriginalTranscript: canRestoreOriginalTranscript,
                canRestoreOriginalSummary: canRestoreOriginalSummary,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$LocalNotesTable, LocalNote>(table),
                  BaseReferences<_$PsDatabase, $LocalNotesTable, LocalNote>(
                    db,
                    table,
                    e,
                  ),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$LocalNotesTableProcessedTableManager =
    ProcessedTableManager<
      _$PsDatabase,
      $LocalNotesTable,
      LocalNote,
      $$LocalNotesTableFilterComposer,
      $$LocalNotesTableOrderingComposer,
      $$LocalNotesTableAnnotationComposer,
      $$LocalNotesTableCreateCompanionBuilder,
      $$LocalNotesTableUpdateCompanionBuilder,
      (LocalNote, BaseReferences<_$PsDatabase, $LocalNotesTable, LocalNote>),
      LocalNote,
      PrefetchHooks Function()
    >;
typedef $$LocalTodosTableCreateCompanionBuilder = LocalTodosCompanion Function({
  Value<int> id,
  Value<int?> noteId,
  required String label,
  Value<String> status,
  Value<String> owner,
  Value<String?> dueDate,
  Value<bool> dueFromTranscript,
  Value<String> noteTitle,
  Value<RecordingMode> noteMode,
  Value<String> categoryIdsJson,
  required DateTime syncedAt,
});
typedef $$LocalTodosTableUpdateCompanionBuilder = LocalTodosCompanion Function({
  Value<int> id,
  Value<int?> noteId,
  Value<String> label,
  Value<String> status,
  Value<String> owner,
  Value<String?> dueDate,
  Value<bool> dueFromTranscript,
  Value<String> noteTitle,
  Value<RecordingMode> noteMode,
  Value<String> categoryIdsJson,
  Value<DateTime> syncedAt,
});

class $$LocalTodosTableFilterComposer
    extends Composer<_$PsDatabase, $LocalTodosTable> {
  $$LocalTodosTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get noteId => $composableBuilder(
    column: $table.noteId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get label => $composableBuilder(
    column: $table.label,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get owner => $composableBuilder(
    column: $table.owner,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get dueDate => $composableBuilder(
    column: $table.dueDate,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get dueFromTranscript => $composableBuilder(
    column: $table.dueFromTranscript,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get noteTitle => $composableBuilder(
    column: $table.noteTitle,
    builder: (column) => ColumnFilters(column),
  );

  ColumnWithTypeConverterFilters<RecordingMode, RecordingMode, String>
  get noteMode => $composableBuilder(
    column: $table.noteMode,
    builder: (column) => ColumnWithTypeConverterFilters(column),
  );

  ColumnFilters<String> get categoryIdsJson => $composableBuilder(
    column: $table.categoryIdsJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get syncedAt => $composableBuilder(
    column: $table.syncedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$LocalTodosTableOrderingComposer
    extends Composer<_$PsDatabase, $LocalTodosTable> {
  $$LocalTodosTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get noteId => $composableBuilder(
    column: $table.noteId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get label => $composableBuilder(
    column: $table.label,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get owner => $composableBuilder(
    column: $table.owner,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get dueDate => $composableBuilder(
    column: $table.dueDate,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get dueFromTranscript => $composableBuilder(
    column: $table.dueFromTranscript,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get noteTitle => $composableBuilder(
    column: $table.noteTitle,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get noteMode => $composableBuilder(
    column: $table.noteMode,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get categoryIdsJson => $composableBuilder(
    column: $table.categoryIdsJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get syncedAt => $composableBuilder(
    column: $table.syncedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$LocalTodosTableAnnotationComposer
    extends Composer<_$PsDatabase, $LocalTodosTable> {
  $$LocalTodosTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<int> get noteId =>
      $composableBuilder(column: $table.noteId, builder: (column) => column);

  GeneratedColumn<String> get label =>
      $composableBuilder(column: $table.label, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);

  GeneratedColumn<String> get owner =>
      $composableBuilder(column: $table.owner, builder: (column) => column);

  GeneratedColumn<String> get dueDate =>
      $composableBuilder(column: $table.dueDate, builder: (column) => column);

  GeneratedColumn<bool> get dueFromTranscript => $composableBuilder(
    column: $table.dueFromTranscript,
    builder: (column) => column,
  );

  GeneratedColumn<String> get noteTitle =>
      $composableBuilder(column: $table.noteTitle, builder: (column) => column);

  GeneratedColumnWithTypeConverter<RecordingMode, String> get noteMode =>
      $composableBuilder(column: $table.noteMode, builder: (column) => column);

  GeneratedColumn<String> get categoryIdsJson => $composableBuilder(
    column: $table.categoryIdsJson,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get syncedAt =>
      $composableBuilder(column: $table.syncedAt, builder: (column) => column);
}

class $$LocalTodosTableTableManager
    extends
        RootTableManager<
          _$PsDatabase,
          $LocalTodosTable,
          LocalTodo,
          $$LocalTodosTableFilterComposer,
          $$LocalTodosTableOrderingComposer,
          $$LocalTodosTableAnnotationComposer,
          $$LocalTodosTableCreateCompanionBuilder,
          $$LocalTodosTableUpdateCompanionBuilder,
          (
            LocalTodo,
            BaseReferences<_$PsDatabase, $LocalTodosTable, LocalTodo>,
          ),
          LocalTodo,
          PrefetchHooks Function()
        > {
  $$LocalTodosTableTableManager(_$PsDatabase db, $LocalTodosTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$LocalTodosTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$LocalTodosTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$LocalTodosTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int?> noteId = const Value.absent(),
                Value<String> label = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<String> owner = const Value.absent(),
                Value<String?> dueDate = const Value.absent(),
                Value<bool> dueFromTranscript = const Value.absent(),
                Value<String> noteTitle = const Value.absent(),
                Value<RecordingMode> noteMode = const Value.absent(),
                Value<String> categoryIdsJson = const Value.absent(),
                Value<DateTime> syncedAt = const Value.absent(),
              }) => LocalTodosCompanion(
                id: id,
                noteId: noteId,
                label: label,
                status: status,
                owner: owner,
                dueDate: dueDate,
                dueFromTranscript: dueFromTranscript,
                noteTitle: noteTitle,
                noteMode: noteMode,
                categoryIdsJson: categoryIdsJson,
                syncedAt: syncedAt,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int?> noteId = const Value.absent(),
                required String label,
                Value<String> status = const Value.absent(),
                Value<String> owner = const Value.absent(),
                Value<String?> dueDate = const Value.absent(),
                Value<bool> dueFromTranscript = const Value.absent(),
                Value<String> noteTitle = const Value.absent(),
                Value<RecordingMode> noteMode = const Value.absent(),
                Value<String> categoryIdsJson = const Value.absent(),
                required DateTime syncedAt,
              }) => LocalTodosCompanion.insert(
                id: id,
                noteId: noteId,
                label: label,
                status: status,
                owner: owner,
                dueDate: dueDate,
                dueFromTranscript: dueFromTranscript,
                noteTitle: noteTitle,
                noteMode: noteMode,
                categoryIdsJson: categoryIdsJson,
                syncedAt: syncedAt,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$LocalTodosTable, LocalTodo>(table),
                  BaseReferences<_$PsDatabase, $LocalTodosTable, LocalTodo>(
                    db,
                    table,
                    e,
                  ),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$LocalTodosTableProcessedTableManager =
    ProcessedTableManager<
      _$PsDatabase,
      $LocalTodosTable,
      LocalTodo,
      $$LocalTodosTableFilterComposer,
      $$LocalTodosTableOrderingComposer,
      $$LocalTodosTableAnnotationComposer,
      $$LocalTodosTableCreateCompanionBuilder,
      $$LocalTodosTableUpdateCompanionBuilder,
      (LocalTodo, BaseReferences<_$PsDatabase, $LocalTodosTable, LocalTodo>),
      LocalTodo,
      PrefetchHooks Function()
    >;
typedef $$LocalTodoCategoriesTableCreateCompanionBuilder =
    LocalTodoCategoriesCompanion Function({
      Value<int> id,
      required String name,
      required String colorKey,
      Value<int> position,
      required DateTime syncedAt,
    });
typedef $$LocalTodoCategoriesTableUpdateCompanionBuilder =
    LocalTodoCategoriesCompanion Function({
      Value<int> id,
      Value<String> name,
      Value<String> colorKey,
      Value<int> position,
      Value<DateTime> syncedAt,
    });

class $$LocalTodoCategoriesTableFilterComposer
    extends Composer<_$PsDatabase, $LocalTodoCategoriesTable> {
  $$LocalTodoCategoriesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get colorKey => $composableBuilder(
    column: $table.colorKey,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get position => $composableBuilder(
    column: $table.position,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get syncedAt => $composableBuilder(
    column: $table.syncedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$LocalTodoCategoriesTableOrderingComposer
    extends Composer<_$PsDatabase, $LocalTodoCategoriesTable> {
  $$LocalTodoCategoriesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get colorKey => $composableBuilder(
    column: $table.colorKey,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get position => $composableBuilder(
    column: $table.position,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get syncedAt => $composableBuilder(
    column: $table.syncedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$LocalTodoCategoriesTableAnnotationComposer
    extends Composer<_$PsDatabase, $LocalTodoCategoriesTable> {
  $$LocalTodoCategoriesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<String> get colorKey =>
      $composableBuilder(column: $table.colorKey, builder: (column) => column);

  GeneratedColumn<int> get position =>
      $composableBuilder(column: $table.position, builder: (column) => column);

  GeneratedColumn<DateTime> get syncedAt =>
      $composableBuilder(column: $table.syncedAt, builder: (column) => column);
}

class $$LocalTodoCategoriesTableTableManager
    extends
        RootTableManager<
          _$PsDatabase,
          $LocalTodoCategoriesTable,
          LocalTodoCategory,
          $$LocalTodoCategoriesTableFilterComposer,
          $$LocalTodoCategoriesTableOrderingComposer,
          $$LocalTodoCategoriesTableAnnotationComposer,
          $$LocalTodoCategoriesTableCreateCompanionBuilder,
          $$LocalTodoCategoriesTableUpdateCompanionBuilder,
          (
            LocalTodoCategory,
            BaseReferences<
              _$PsDatabase,
              $LocalTodoCategoriesTable,
              LocalTodoCategory
            >,
          ),
          LocalTodoCategory,
          PrefetchHooks Function()
        > {
  $$LocalTodoCategoriesTableTableManager(
    _$PsDatabase db,
    $LocalTodoCategoriesTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$LocalTodoCategoriesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$LocalTodoCategoriesTableOrderingComposer(
                $db: db,
                $table: table,
              ),
          createComputedFieldComposer: () =>
              $$LocalTodoCategoriesTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> name = const Value.absent(),
                Value<String> colorKey = const Value.absent(),
                Value<int> position = const Value.absent(),
                Value<DateTime> syncedAt = const Value.absent(),
              }) => LocalTodoCategoriesCompanion(
                id: id,
                name: name,
                colorKey: colorKey,
                position: position,
                syncedAt: syncedAt,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String name,
                required String colorKey,
                Value<int> position = const Value.absent(),
                required DateTime syncedAt,
              }) => LocalTodoCategoriesCompanion.insert(
                id: id,
                name: name,
                colorKey: colorKey,
                position: position,
                syncedAt: syncedAt,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$LocalTodoCategoriesTable, LocalTodoCategory>(
                    table,
                  ),
                  BaseReferences<
                    _$PsDatabase,
                    $LocalTodoCategoriesTable,
                    LocalTodoCategory
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$LocalTodoCategoriesTableProcessedTableManager =
    ProcessedTableManager<
      _$PsDatabase,
      $LocalTodoCategoriesTable,
      LocalTodoCategory,
      $$LocalTodoCategoriesTableFilterComposer,
      $$LocalTodoCategoriesTableOrderingComposer,
      $$LocalTodoCategoriesTableAnnotationComposer,
      $$LocalTodoCategoriesTableCreateCompanionBuilder,
      $$LocalTodoCategoriesTableUpdateCompanionBuilder,
      (
        LocalTodoCategory,
        BaseReferences<
          _$PsDatabase,
          $LocalTodoCategoriesTable,
          LocalTodoCategory
        >,
      ),
      LocalTodoCategory,
      PrefetchHooks Function()
    >;
typedef $$LocalNoteDraftsTableCreateCompanionBuilder =
    LocalNoteDraftsCompanion Function({
      Value<int> noteId,
      Value<int> baseRev,
      Value<String> title,
      Value<String> category,
      Value<String> tagsJson,
      Value<String> summary,
      Value<String> cleanedText,
      Value<String> rawTranscript,
      required DateTime updatedAt,
    });
typedef $$LocalNoteDraftsTableUpdateCompanionBuilder =
    LocalNoteDraftsCompanion Function({
      Value<int> noteId,
      Value<int> baseRev,
      Value<String> title,
      Value<String> category,
      Value<String> tagsJson,
      Value<String> summary,
      Value<String> cleanedText,
      Value<String> rawTranscript,
      Value<DateTime> updatedAt,
    });

class $$LocalNoteDraftsTableFilterComposer
    extends Composer<_$PsDatabase, $LocalNoteDraftsTable> {
  $$LocalNoteDraftsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get noteId => $composableBuilder(
    column: $table.noteId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get baseRev => $composableBuilder(
    column: $table.baseRev,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get category => $composableBuilder(
    column: $table.category,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get tagsJson => $composableBuilder(
    column: $table.tagsJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get summary => $composableBuilder(
    column: $table.summary,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get cleanedText => $composableBuilder(
    column: $table.cleanedText,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get rawTranscript => $composableBuilder(
    column: $table.rawTranscript,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$LocalNoteDraftsTableOrderingComposer
    extends Composer<_$PsDatabase, $LocalNoteDraftsTable> {
  $$LocalNoteDraftsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get noteId => $composableBuilder(
    column: $table.noteId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get baseRev => $composableBuilder(
    column: $table.baseRev,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get category => $composableBuilder(
    column: $table.category,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get tagsJson => $composableBuilder(
    column: $table.tagsJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get summary => $composableBuilder(
    column: $table.summary,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get cleanedText => $composableBuilder(
    column: $table.cleanedText,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get rawTranscript => $composableBuilder(
    column: $table.rawTranscript,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$LocalNoteDraftsTableAnnotationComposer
    extends Composer<_$PsDatabase, $LocalNoteDraftsTable> {
  $$LocalNoteDraftsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get noteId =>
      $composableBuilder(column: $table.noteId, builder: (column) => column);

  GeneratedColumn<int> get baseRev =>
      $composableBuilder(column: $table.baseRev, builder: (column) => column);

  GeneratedColumn<String> get title =>
      $composableBuilder(column: $table.title, builder: (column) => column);

  GeneratedColumn<String> get category =>
      $composableBuilder(column: $table.category, builder: (column) => column);

  GeneratedColumn<String> get tagsJson =>
      $composableBuilder(column: $table.tagsJson, builder: (column) => column);

  GeneratedColumn<String> get summary =>
      $composableBuilder(column: $table.summary, builder: (column) => column);

  GeneratedColumn<String> get cleanedText => $composableBuilder(
    column: $table.cleanedText,
    builder: (column) => column,
  );

  GeneratedColumn<String> get rawTranscript => $composableBuilder(
    column: $table.rawTranscript,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);
}

class $$LocalNoteDraftsTableTableManager
    extends
        RootTableManager<
          _$PsDatabase,
          $LocalNoteDraftsTable,
          LocalNoteDraft,
          $$LocalNoteDraftsTableFilterComposer,
          $$LocalNoteDraftsTableOrderingComposer,
          $$LocalNoteDraftsTableAnnotationComposer,
          $$LocalNoteDraftsTableCreateCompanionBuilder,
          $$LocalNoteDraftsTableUpdateCompanionBuilder,
          (
            LocalNoteDraft,
            BaseReferences<_$PsDatabase, $LocalNoteDraftsTable, LocalNoteDraft>,
          ),
          LocalNoteDraft,
          PrefetchHooks Function()
        > {
  $$LocalNoteDraftsTableTableManager(
    _$PsDatabase db,
    $LocalNoteDraftsTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$LocalNoteDraftsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$LocalNoteDraftsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$LocalNoteDraftsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> noteId = const Value.absent(),
                Value<int> baseRev = const Value.absent(),
                Value<String> title = const Value.absent(),
                Value<String> category = const Value.absent(),
                Value<String> tagsJson = const Value.absent(),
                Value<String> summary = const Value.absent(),
                Value<String> cleanedText = const Value.absent(),
                Value<String> rawTranscript = const Value.absent(),
                Value<DateTime> updatedAt = const Value.absent(),
              }) => LocalNoteDraftsCompanion(
                noteId: noteId,
                baseRev: baseRev,
                title: title,
                category: category,
                tagsJson: tagsJson,
                summary: summary,
                cleanedText: cleanedText,
                rawTranscript: rawTranscript,
                updatedAt: updatedAt,
              ),
          createCompanionCallback:
              ({
                Value<int> noteId = const Value.absent(),
                Value<int> baseRev = const Value.absent(),
                Value<String> title = const Value.absent(),
                Value<String> category = const Value.absent(),
                Value<String> tagsJson = const Value.absent(),
                Value<String> summary = const Value.absent(),
                Value<String> cleanedText = const Value.absent(),
                Value<String> rawTranscript = const Value.absent(),
                required DateTime updatedAt,
              }) => LocalNoteDraftsCompanion.insert(
                noteId: noteId,
                baseRev: baseRev,
                title: title,
                category: category,
                tagsJson: tagsJson,
                summary: summary,
                cleanedText: cleanedText,
                rawTranscript: rawTranscript,
                updatedAt: updatedAt,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$LocalNoteDraftsTable, LocalNoteDraft>(table),
                  BaseReferences<
                    _$PsDatabase,
                    $LocalNoteDraftsTable,
                    LocalNoteDraft
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$LocalNoteDraftsTableProcessedTableManager =
    ProcessedTableManager<
      _$PsDatabase,
      $LocalNoteDraftsTable,
      LocalNoteDraft,
      $$LocalNoteDraftsTableFilterComposer,
      $$LocalNoteDraftsTableOrderingComposer,
      $$LocalNoteDraftsTableAnnotationComposer,
      $$LocalNoteDraftsTableCreateCompanionBuilder,
      $$LocalNoteDraftsTableUpdateCompanionBuilder,
      (
        LocalNoteDraft,
        BaseReferences<_$PsDatabase, $LocalNoteDraftsTable, LocalNoteDraft>,
      ),
      LocalNoteDraft,
      PrefetchHooks Function()
    >;

class $PsDatabaseManager {
  final _$PsDatabase _db;
  $PsDatabaseManager(this._db);
  $$LocalRecordingsTableTableManager get localRecordings =>
      $$LocalRecordingsTableTableManager(_db, _db.localRecordings);
  $$LocalNotesTableTableManager get localNotes =>
      $$LocalNotesTableTableManager(_db, _db.localNotes);
  $$LocalTodosTableTableManager get localTodos =>
      $$LocalTodosTableTableManager(_db, _db.localTodos);
  $$LocalTodoCategoriesTableTableManager get localTodoCategories =>
      $$LocalTodoCategoriesTableTableManager(_db, _db.localTodoCategories);
  $$LocalNoteDraftsTableTableManager get localNoteDrafts =>
      $$LocalNoteDraftsTableTableManager(_db, _db.localNoteDrafts);
}
