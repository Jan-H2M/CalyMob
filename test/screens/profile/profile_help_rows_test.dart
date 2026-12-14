import 'package:calymob/screens/profile/profile_screen.dart';
import 'package:calymob/screens/profile/user_guide_link.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:url_launcher/url_launcher.dart';

const _guideTitle = "Guide d'utilisation";
const _failureMessage = "Impossible d'ouvrir le guide d'utilisation.";

class _Launch {
  final Uri uri;
  final LaunchMode mode;
  const _Launch(this.uri, this.mode);
}

/// Pumps the help card the way the profile screen wires it, with [launcher]
/// standing in for the platform.
Future<void> _pumpHelpRows(
  WidgetTester tester, {
  required UserGuideLauncher launcher,
  VoidCallback? onFeedback,
}) {
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ProfileHelpRows(
            onOpenGuide: () => openUserGuide(context, launcher: launcher),
            onFeedback: onFeedback ?? () {},
          ),
        ),
      ),
    ),
  );
}

void main() {
  test('the user guide address is the public wiki over https', () {
    expect(userGuideUri.toString(), 'https://wiki.caly.club/');
    expect(userGuideUri.scheme, 'https');
    expect(userGuideUri.host, 'wiki.caly.club');
  });

  testWidgets('shows the user guide above the feedback entry', (tester) async {
    await _pumpHelpRows(tester,
        launcher: (uri, {mode = LaunchMode.platformDefault}) async => true);

    expect(find.text(_guideTitle), findsOneWidget);
    expect(
      find.text("Mode d'emploi illustré de l'application"),
      findsOneWidget,
    );
    expect(find.text('Remarque ou amélioration'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text(_guideTitle)).dy,
      lessThan(tester.getTopLeft(find.text('Remarque ou amélioration')).dy),
    );
  });

  testWidgets('opens the wiki once, in the external browser', (tester) async {
    final launches = <_Launch>[];
    var feedbackOpened = false;

    await _pumpHelpRows(
      tester,
      launcher: (uri, {mode = LaunchMode.platformDefault}) async {
        launches.add(_Launch(uri, mode));
        return true;
      },
      onFeedback: () => feedbackOpened = true,
    );

    await tester.tap(find.text(_guideTitle));
    await tester.pump();

    expect(launches, hasLength(1));
    expect(launches.single.uri, userGuideUri);
    expect(launches.single.mode, LaunchMode.externalApplication);
    expect(feedbackOpened, isFalse);
    expect(find.text(_failureMessage), findsNothing);
  });

  testWidgets('keeps the feedback entry working', (tester) async {
    var launched = false;
    var feedbackOpened = false;

    await _pumpHelpRows(
      tester,
      launcher: (uri, {mode = LaunchMode.platformDefault}) async =>
          launched = true,
      onFeedback: () => feedbackOpened = true,
    );

    await tester.tap(find.text('Remarque ou amélioration'));
    await tester.pump();

    expect(feedbackOpened, isTrue);
    expect(launched, isFalse);
  });

  testWidgets('says so when no browser accepts the link', (tester) async {
    await _pumpHelpRows(tester,
        launcher: (uri, {mode = LaunchMode.platformDefault}) async => false);

    await tester.tap(find.text(_guideTitle));
    await tester.pump();

    expect(find.text(_failureMessage), findsOneWidget);
  });

  testWidgets('says so when opening the link throws', (tester) async {
    await _pumpHelpRows(
      tester,
      launcher: (uri, {mode = LaunchMode.platformDefault}) async =>
          throw Exception('no handler'),
    );

    await tester.tap(find.text(_guideTitle));
    await tester.pump();

    expect(find.text(_failureMessage), findsOneWidget);
  });
}
