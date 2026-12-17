import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'BL-006-T10 Android Auto Backup is off, so a reinstall starts clean',
    () {
      // A restored backup brought back a stale outbox and preferences after an
      // uninstall, so recordings the user had deleted came back.
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      final application = RegExp(
        r'<application\b[^>]*>',
        multiLine: true,
      ).firstMatch(manifest);
      expect(application, isNotNull, reason: 'no <application> element');
      expect(application!.group(0), contains('android:allowBackup="false"'));
    },
  );

  test('BUG-003 excludes app data from Android backup and transfer', () {
    const source = 'android/app/src/main';
    final manifest = File('$source/AndroidManifest.xml').readAsStringSync();
    for (final (attribute, root, sections) in [
      (
        'dataExtractionRules',
        'data-extraction-rules',
        ['cloud-backup', 'device-transfer'],
      ),
      ('fullBackupContent', 'full-backup-content', ['full-backup-content']),
    ]) {
      final resource = RegExp('android:$attribute="@xml/([a-z_]+)"')
          .firstMatch(manifest);
      expect(resource, isNotNull, reason: 'Missing android:$attribute');
      final rules = File('$source/res/xml/${resource!.group(1)}.xml')
          .readAsStringSync();
      expect(rules, contains('<$root>'));
      for (final section in sections) {
        final body = RegExp('<$section>([\\s\\S]*?)</$section>')
            .firstMatch(rules)
            ?.group(1);
        expect(body, isNotNull, reason: 'Missing $section');
        expect(body, isNot(contains('<include')));
        for (final domain in [
          'root',
          'file',
          'database',
          'sharedpref',
          'external',
          'device_root',
          'device_file',
          'device_database',
          'device_sharedpref',
        ]) {
          expect(
            body,
            contains('<exclude domain="$domain" path="." />'),
            reason: '$section must exclude $domain',
          );
        }
      }
    }
  });

  test('BL-015-T06 the Android label comes from the Gradle appLabel', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    expect(manifest, contains('android:label="\${appLabel}"'));

    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(gradle, contains('psTestBuild'));
    expect(gradle, contains('"org.pocketscribe.app"'));
    expect(gradle, contains('"org.pocketscribe.app.test"'));
    expect(gradle, contains('"AI PocketScribe"'));
    expect(gradle, contains('"AI PocketScribe (Test)"'));
    expect(gradle, contains('src/testBuild/res'));
  });
}
