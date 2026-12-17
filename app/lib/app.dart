import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api/auth_api.dart';
import 'features/auth/signin_controller.dart';
import 'features/auth/signin_screen.dart';
import 'features/library/home_shell.dart';
import 'features/library/library_providers.dart';
import 'platform/external_url.dart';
import 'theme/theme.dart';

/// The application root: one [MaterialApp], one theme.
///
/// Sign-in is the home screen because it is genuinely the first-run step —
/// there is no default server, so the app cannot show anything until the user
/// has said which one is theirs (MA-ADR-09). Once signed in, the library
/// replaces it (MA-13).
class PocketScribeApp extends StatelessWidget {
  const PocketScribeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AI PocketScribe',
      debugShowCheckedModeBanner: false,
      theme: buildPsTheme(),
      home: const _Root(),
    );
  }
}

class _Root extends ConsumerStatefulWidget {
  const _Root();

  @override
  ConsumerState<_Root> createState() => _RootState();
}

class _RootState extends ConsumerState<_Root> {
  @override
  void initState() {
    super.initState();
    // Reads back the saved server and asks whether the persisted session cookie
    // is still good, so a force-quit does not cost the user their password.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(signinControllerProvider.notifier).restore();
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(signinControllerProvider);
    final origin = state.origin;
    if (state.user != null && origin != null) {
      // Keyed by origin so that signing into a different server rebuilds the
      // whole shell rather than reusing controllers bound to the old one.
      return HomeShell(
        key: ValueKey(origin),
        origin: origin,
        onChangePassword:
            ({
              required String currentPassword,
              required String newPassword,
            }) async {
              final client = await ref.read(apiClientProvider(origin).future);
              await AuthApi(client).changePassword(
                currentPassword: currentPassword,
                newPassword: newPassword,
              );
            },
        onOpenExternalUrl: openExternalUrl,
      );
    }
    // Deliberately not a spinner-then-sign-in flicker: the sign-in screen is
    // what an unsigned-in launch shows, and a resumed session replaces it
    // within a frame or two.
    return const SigninScreen();
  }
}
