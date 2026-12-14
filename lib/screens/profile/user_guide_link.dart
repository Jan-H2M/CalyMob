import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

/// Public address of the Calypso user guide (wiki).
///
/// This is the only place that holds it: once a build is in the stores, a
/// wrong address can only be corrected with a new release.
final Uri userGuideUri = Uri.parse('https://wiki.caly.club/');

/// Opens a link and reports whether the platform accepted it.
typedef UserGuideLauncher = Future<bool> Function(Uri uri, {LaunchMode mode});

/// Opens the user guide in the external browser.
///
/// Shows a short message when no browser could be opened.
Future<void> openUserGuide(
  BuildContext context, {
  UserGuideLauncher launcher = launchUrl,
}) async {
  var opened = false;
  try {
    opened = await launcher(
      userGuideUri,
      mode: LaunchMode.externalApplication,
    );
  } on Exception {
    opened = false;
  }

  if (opened || !context.mounted) return;

  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(
      content: Text("Impossible d'ouvrir le guide d'utilisation."),
    ),
  );
}
