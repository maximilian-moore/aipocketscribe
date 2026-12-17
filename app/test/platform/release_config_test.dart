import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('BL-003-T07 release manifests and Gradle signing stay secret-free', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    expect(manifest, contains('android.permission.INTERNET'));
    expect(manifest, contains('android.permission.RECORD_AUDIO'));
    expect(manifest, contains('android:allowBackup="false"'));
    expect(manifest, contains('android:networkSecurityConfig'));

    final plist = File('ios/Runner/Info.plist').readAsStringSync();
    expect(plist, contains('NSMicrophoneUsageDescription'));
    expect(plist, contains('NSLocalNetworkUsageDescription'));
    expect(plist, contains('NSBonjourServices'));
    expect(plist, contains('NSAllowsLocalNetworking'));

    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    for (final needle in [
      'key.properties',
      'ignoreKeyProperties',
      'ANDROID_KEYSTORE_PATH',
      'ANDROID_KEYSTORE_PASSWORD',
      'ANDROID_KEY_ALIAS',
      'ANDROID_KEY_PASSWORD',
      'REQUIRE_RELEASE_SIGNING',
      'requireReleaseSigning',
      'signingConfigs.getByName("debug")',
      'Release signing required',
    ]) {
      expect(gradle, contains(needle), reason: needle);
    }
    expect(gradle.contains('storePassword = "'), isFalse);
    expect(gradle.contains('keyPassword = "'), isFalse);
  });

  test('BL-015-T06 iOS and Android release names are AI PocketScribe', () {
    final plist = File('ios/Runner/Info.plist').readAsStringSync();
    expect(_plistString(plist, 'CFBundleDisplayName'), 'AI PocketScribe');
    expect(_plistString(plist, 'CFBundleName'), 'AI PocketScribe');

    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    expect(manifest, contains('android:label="\${appLabel}"'));

    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(gradle, contains('psTestBuild'));
    expect(gradle, contains('isTestBuild'));
    expect(gradle, contains('"org.pocketscribe.app"'));
    expect(gradle, contains('"org.pocketscribe.app.test"'));
    expect(gradle, contains('"AI PocketScribe"'));
    expect(gradle, contains('"AI PocketScribe (Test)"'));
    expect(gradle, contains('src/testBuild/res'));
    expect(gradle, contains('sourceSets.getByName'));
  });

  test('BL-003-T08 gitignore and scan-secrets reject signing artifacts', () {
    for (final path in ['.gitignore', '../.gitignore']) {
      final text = File(path).readAsStringSync();
      for (final rule in [
        '*.jks',
        '*.keystore',
        '*.p12',
        '*.mobileprovision',
        '*.cer',
        'key.properties',
      ]) {
        expect(text, contains(rule), reason: '$path $rule');
      }
    }

    const names = [
      'release.jks',
      'release.keystore',
      'cert.p12',
      'profile.mobileprovision',
      'cert.cer',
      'key.properties',
    ];
    for (final name in names) {
      for (final mode in ['history', 'tracked', 'staged']) {
        final code = _scan(name, mode);
        expect(code, 1, reason: '$mode $name');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}

String _plistString(String xml, String key) {
  final match = RegExp('<key>$key</key>\\s*<string>([^<]*)</string>')
      .firstMatch(xml);
  expect(match, isNotNull, reason: key);
  return match!.group(1)!;
}

int _scan(String name, String mode) {
  final repo = Directory.systemTemp.createTempSync('ps-signing-scan-');
  addTearDown(() {
    if (repo.existsSync()) repo.deleteSync(recursive: true);
  });
  final env = {
    ...Platform.environment,
    'GIT_AUTHOR_NAME': 'BL-003',
    'GIT_AUTHOR_EMAIL': 'bl003@example.test',
    'GIT_COMMITTER_NAME': 'BL-003',
    'GIT_COMMITTER_EMAIL': 'bl003@example.test',
  };
  void git(List<String> args) {
    final result = Process.runSync(
      'git',
      args,
      workingDirectory: repo.path,
      environment: env,
    );
    expect(
      result.exitCode,
      0,
      reason: 'git ${args.join(' ')}\n${result.stderr}',
    );
  }

  git(['init']);
  File('${repo.path}/README').writeAsStringSync('example fixture\n');
  git(['add', 'README']);
  git(['commit', '-m', 'base']);

  final artifact = File('${repo.path}/$name');
  if (mode == 'history') {
    artifact.writeAsStringSync('example\n');
    git(['add', name]);
    git(['commit', '-m', 'add artifact']);
    git(['rm', name]);
    git(['commit', '-m', 'remove artifact']);
  } else if (mode == 'tracked') {
    artifact.writeAsStringSync('example\n');
    git(['add', name]);
    git(['commit', '-m', 'track artifact']);
  } else {
    artifact.writeAsStringSync('example\n');
    git(['add', name]);
  }

  final script = File('../scripts/scan-secrets.sh').absolute.path;
  final scan = Process.runSync(
    'bash',
    [script],
    workingDirectory: repo.path,
    environment: env,
  );
  return scan.exitCode;
}
