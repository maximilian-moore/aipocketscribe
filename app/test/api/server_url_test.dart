/// Normalisation is the piece everything else keys off: the origin is the
/// identity of the server for the cookie jar, the device token and the accepted
/// certificate. Two spellings of the same server must produce the same string,
/// or a user who types a trailing slash today and not tomorrow silently loses
/// their session and their device pairing.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/server_url.dart';

void main() {
  group('scheme is guessed by shape', () {
    test('bare IPv4 with port gets http', () {
      expect(normaliseOrigin('192.168.1.50:8000'), 'http://192.168.1.50:8000');
    });

    test('bare IPv4 without a port gets http', () {
      expect(normaliseOrigin('192.168.1.50'), 'http://192.168.1.50');
    });

    test('dotted hostname gets https', () {
      // A public host is always on TLS, and guessing http would send a
      // password in the clear.
      expect(
        normaliseOrigin('scribe.example.com'),
        'https://scribe.example.com',
      );
    });

    test('.local name gets http', () {
      expect(
        normaliseOrigin('pocketscribe.local'),
        'http://pocketscribe.local',
      );
    });

    test('localhost gets http', () {
      expect(normaliseOrigin('localhost:8000'), 'http://localhost:8000');
    });

    test('explicit scheme is never overridden', () {
      // Somebody running TLS on their LAN must not have it downgraded, and
      // somebody who deliberately typed http:// for a public host is telling
      // us something.
      expect(
        normaliseOrigin('https://192.168.1.50:8443'),
        'https://192.168.1.50:8443',
      );
      expect(
        normaliseOrigin('http://scribe.example.com'),
        'http://scribe.example.com',
      );
    });
  });

  group('shape', () {
    test('trailing slash is stripped', () {
      expect(
        normaliseOrigin('https://scribe.example.com/'),
        'https://scribe.example.com',
      );
      expect(
        normaliseOrigin('pocketscribe.local/'),
        'http://pocketscribe.local',
      );
    });

    test('explicit port is preserved', () {
      expect(
        normaliseOrigin('https://scribe.example.com:8443'),
        'https://scribe.example.com:8443',
      );
    });

    test('a default port is not invented', () {
      // Uri.port reports 443 for an https URL with no port, so a naive
      // implementation produces `https://host:443` — a different string for
      // the same server, and therefore a different cookie jar and a different
      // device token.
      expect(normaliseOrigin('https://a.example.com'), 'https://a.example.com');
      expect(normaliseOrigin('http://a.example.com'), 'http://a.example.com');
    });

    test('whitespace is trimmed', () {
      expect(
        normaliseOrigin('  192.168.1.50:8000\n'),
        'http://192.168.1.50:8000',
      );
    });

    test('the host is lower-cased, so two spellings are one origin', () {
      expect(
        normaliseOrigin('https://Scribe.Example.COM'),
        'https://scribe.example.com',
      );
    });

    test('two spellings of the same server normalise identically', () {
      final spellings = [
        '192.168.1.50:8000',
        'http://192.168.1.50:8000',
        'http://192.168.1.50:8000/',
        '  192.168.1.50:8000  ',
      ];
      expect(spellings.map(normaliseOrigin).toSet(), hasLength(1));
    });
  });

  group('rejections', () {
    test('a path is rejected with a readable message', () {
      // Almost always a copied dashboard URL. Saying so is more useful than
      // discarding it, because the user needs to know the app talks to the
      // server root and their reverse proxy has to as well.
      expect(
        () => normaliseOrigin('https://scribe.example.com/dashboard'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            'Enter just the address, without a path',
          ),
        ),
      );
    });

    test('a query or fragment is rejected too', () {
      for (final input in [
        'https://a.example.com?x=1',
        'https://a.example.com#top',
      ]) {
        expect(
          () => normaliseOrigin(input),
          throwsA(isA<FormatException>()),
          reason: input,
        );
      }
    });

    test('empty input is rejected', () {
      expect(() => normaliseOrigin('   '), throwsA(isA<FormatException>()));
    });

    test('a scheme we cannot speak is named, not silently prefixed', () {
      expect(
        () => normaliseOrigin('ftp://files.example.com'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('ftp'),
          ),
        ),
      );
    });

    test('every rejection message is written for a person', () {
      // These strings go straight under the field. None of them may leak a
      // type name, a stack frame or the word "URI".
      final inputs = ['', 'https://a.example.com/x', 'ftp://a.example.com'];
      for (final input in inputs) {
        try {
          normaliseOrigin(input);
          fail('expected a rejection for "$input"');
        } on FormatException catch (e) {
          expect(e.message, isNotEmpty);
          expect(e.message.toLowerCase(), isNot(contains('uri')));
          expect(e.message, isNot(contains('Exception')));
        }
      }
    });
  });

  group('isInsecureOrigin', () {
    test('http is insecure, https is not', () {
      expect(isInsecureOrigin('http://192.168.1.50:8000'), isTrue);
      expect(isInsecureOrigin('https://scribe.example.com'), isFalse);
    });
  });

  group('displayHost', () {
    test('drops the scheme but keeps an explicit port', () {
      expect(displayHost('http://192.168.1.50:8000'), '192.168.1.50:8000');
      expect(displayHost('https://scribe.example.com'), 'scribe.example.com');
    });

    test('round-trips back to the same origin', () {
      // The sign-in field is pre-filled with displayHost(), so what it shows
      // has to normalise back to the origin it came from — otherwise a user who
      // reopens the app and presses Sign in lands on a different server.
      for (final origin in [
        'http://192.168.1.50:8000',
        'http://pocketscribe.local',
        'https://scribe.example.com',
        'https://scribe.example.com:8443',
        'http://localhost:8000',
      ]) {
        expect(normaliseOrigin(displayHost(origin)), origin, reason: origin);
      }
    });
  });

  group('IPv6', () {
    test('a bracketed literal keeps its brackets', () {
      // Uri.host strips them, so bare interpolation yields `http://::1:8000`,
      // where the colons collide with the port separator and the result is not
      // an address at all.
      expect(normaliseOrigin('[::1]:8000'), 'http://[::1]:8000');
      expect(normaliseOrigin('http://[fe80::1]'), 'http://[fe80::1]');
      expect(
        normaliseOrigin('https://[2001:db8::1]:8443'),
        'https://[2001:db8::1]:8443',
      );
    });

    test('an IPv6 origin round-trips through displayHost', () {
      for (final origin in ['http://[::1]:8000', 'https://[2001:db8::1]']) {
        expect(normaliseOrigin(displayHost(origin)), origin, reason: origin);
      }
    });

    test('a literal address is treated as a LAN host', () {
      expect(isInsecureOrigin(normaliseOrigin('[::1]:8000')), isTrue);
    });
  });

  test('credentials in the address are rejected, not silently dropped', () {
    // The whole job of this function is to refuse anything that is not a bare
    // host[:port]. Quietly discarding a password somebody typed is a confusing
    // thing to do, and it is the one input class that was being accepted.
    expect(
      () => normaliseOrigin('admin:secret@192.168.1.50:8000'),
      throwsA(isA<FormatException>()),
    );
  });

  test('no input produces two origins for one server, or one for two', () {
    // The origin is the identity of the server for the cookie jar, the device
    // token and the pinned certificate, so collisions and splits both matter.
    final distinct = <String>{
      normaliseOrigin('192.168.1.50:8000'),
      normaliseOrigin('192.168.1.51:8000'),
      normaliseOrigin('192.168.1.50:8001'),
      normaliseOrigin('https://192.168.1.50:8000'),
      normaliseOrigin('[::1]:8000'),
      normaliseOrigin('scribe.example.com'),
    };
    expect(distinct, hasLength(6));
  });

  test('an out-of-range port is refused rather than wrapped', () {
    expect(
      () => normaliseOrigin('192.168.1.50:99999'),
      throwsA(isA<FormatException>()),
    );
  });

  test('an uppercase scheme is accepted and folded', () {
    expect(
      normaliseOrigin('HTTPS://Scribe.Example.com'),
      'https://scribe.example.com',
    );
  });

  test('a scheme with no host is refused', () {
    for (final input in ['http://', 'https:///']) {
      expect(
        () => normaliseOrigin(input),
        throwsA(isA<FormatException>()),
        reason: input,
      );
    }
  });
}
