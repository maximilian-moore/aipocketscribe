import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/platform/external_url.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(externalUrlChannel, null);
  });

  test(
    'BL-017-T08 openExternalUrl sends openUrl for http and https only',
    () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(externalUrlChannel, (call) async {
            calls.add(call);
            return true;
          });

      expect(await openExternalUrl('https://scribe.example'), isTrue);
      expect(await openExternalUrl('http://192.168.1.2:8000'), isTrue);
      expect(calls.map((call) => call.method), ['openUrl', 'openUrl']);
      expect(calls[0].arguments, {'url': 'https://scribe.example'});
      expect(calls[1].arguments, {'url': 'http://192.168.1.2:8000'});

      calls.clear();
      expect(await openExternalUrl('javascript:alert(1)'), isFalse);
      expect(await openExternalUrl('file:///etc/passwd'), isFalse);
      expect(await openExternalUrl('not a url'), isFalse);
      expect(calls, isEmpty);
    },
  );

  test(
    'BL-017-T08 AppDelegate and MainActivity register the external URL channel',
    () {
      final swift = File('ios/Runner/AppDelegate.swift').readAsStringSync();
      final kotlin = File(
        'android/app/src/main/kotlin/org/pocketscribe/app/MainActivity.kt',
      ).readAsStringSync();

      expect(swift, contains('org.pocketscribe.app/external_url'));
      expect(swift, contains('openUrl'));
      expect(swift, contains('UIApplication.shared.open'));
      expect(kotlin, contains('org.pocketscribe.app/external_url'));
      expect(kotlin, contains('openUrl'));
      expect(kotlin, contains('Intent.ACTION_VIEW'));
      expect(kotlin, contains('ActivityNotFoundException'));
    },
  );
}
