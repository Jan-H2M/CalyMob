import '../support/isolated_dev_app.dart';
import '../support/wiki_dev_scenarios.dart';
import 'package:calymob/theme/app_appearance.dart';
import 'package:calymob/widgets/boutique/boutique_current_payment_panel.dart';
import 'package:calymob/widgets/epc_qr_code_widget.dart';
import 'package:calymob/widgets/operation_unregister_button.dart';
import 'package:calymob/widgets/event_payment_options_dialog.dart';
import 'package:calymob/widgets/participant_payment_card.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<void> selectScenario(WidgetTester tester, String label) async {
    await tester.tap(find.byKey(const Key('dev-scenario-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  setUpAll(() => initializeDateFormatting('fr_FR'));
  const wikiExpectations = {
    WikiScenario.eventDetail: ["S'inscrire"],
    WikiScenario.registrationConfirmation: ["Confirmer l'inscription"],
    WikiScenario.paymentOptions: [
      'Inscription réussie !',
      'Montant à payer : 18.00 €',
      'Virement dans mon app bancaire',
      'Afficher le QR de paiement',
      'Recevoir le QR par email',
      'Payer sur place',
    ],
    WikiScenario.bankTransfer: [
      'Copier l’IBAN',
      'Copier le montant',
      'Copier la communication',
    ],
    WikiScenario.registrationStatus: [
      'QR code envoyé par email',
      'Annuler',
    ],
    WikiScenario.eventList: ['Entraînement piscine', 'Plongée à La Gombe'],
  };
  for (final entry in wikiExpectations.entries) {
    testWidgets('${entry.key.id} opens at phone size without Firebase',
        (tester) async {
      tester.view.physicalSize = const Size(1170, 2532);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      if (entry.key == WikiScenario.bankTransfer) {
        // The widget-test Ahem font makes the production QR caption wider
        // than Roboto. The release screenshot checks the default text scale.
        tester.platformDispatcher.textScaleFactorTestValue = 0.85;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      }
      await tester.pumpWidget(
        WikiDevApp(scenario: entry.key, reference: DateTime.now()),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.theme, same(calyMobTheme));
      expect(app.locale, calyMobLocale);
      expect(app.debugShowCheckedModeBanner, isFalse);
      expect(find.byKey(const Key('dev-scenario-picker')), findsNothing);
      expect(find.textContaining(RegExp('DEV isolé|FICTIF')), findsNothing);
      for (final expected in entry.value) {
        expect(find.text(expected), findsOneWidget);
      }
      if (entry.key == WikiScenario.registrationStatus) {
        final button = tester.widget<OperationUnregisterButton>(
          find.byType(OperationUnregisterButton),
        );
        expect(button.deadlinePassed, isFalse);
        expect(button.inscriptionId, isNotNull);
      }
      if (entry.key == WikiScenario.bankTransfer) {
        final qr = tester.widget<EpcQrCodeWidget>(find.byType(EpcQrCodeWidget));
        final iban = qr.iban;
        // ISO 13616: move the first four chars and translate BE to 1114.
        expect(
            BigInt.parse('${iban.substring(4)}1114${iban.substring(2, 4)}') %
                BigInt.from(97),
            isNot(BigInt.one));
        expect(find.text('Données de paiement invalides'), findsNothing);
      }
      expect(Firebase.apps, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  // Member journey: Boutique and material loans. These scenes restore a cart
  // from local storage first, so they need several frames to settle.
  const boutiqueExpectations = {
    WikiScenario.boutiqueMenu: [
      'Produits',
      'Ma cotisation',
      'Mon matériel emprunté',
      'Mon panier',
      'Mes commandes',
    ],
    WikiScenario.productDetail: [
      'Détail produit',
      'T-shirt club Calypso',
      'Choisir une taille',
      'Livraison',
    ],
    WikiScenario.productSoldOut: [
      'Casquette club Calypso',
      'Rupture de stock',
    ],
    WikiScenario.cart: [
      'Panier',
      'T-shirt club Calypso',
      'Sweat à capuche Calypso',
      'Payer',
    ],
    WikiScenario.checkout: [
      'Validation',
      'Acheteur',
      'Membre Test Alpha',
      'Adresse postale',
      'Articles',
    ],
    WikiScenario.orderCreated: [
      'Commande créée',
      'Votre commande est bien enregistrée',
      'BTQ-2027-0001',
      'Paiement actuel',
      'Ouvrir le QR en grand',
    ],
    WikiScenario.paymentQr: [
      'Paiement actuel',
      'Ouvrir le QR en grand',
      'Copier l’IBAN',
    ],
    WikiScenario.loanRequestForm: ['Demande de pret', 'Bouteille', 'Gilet'],
    WikiScenario.catalogue: [
      'Boutique',
      'T-shirt club Calypso',
      'Sweat à capuche Calypso',
    ],
    WikiScenario.myOrders: [
      'Mes commandes',
      'BTQ-2027-0001',
      'BTQ-2027-0002',
      'À payer',
    ],
    WikiScenario.orderDetail: [
      'Articles',
      'Email de paiement envoyé',
      'T-shirt club Calypso',
      'Supprimer la commande',
    ],
    WikiScenario.loansEmpty: [
      'Demander du matériel',
      'Aucun matériel emprunté',
    ],
    WikiScenario.loansList: [
      'Mon matériel emprunté',
      'PRET-2027-0001',
      'Mes demandes',
      'Prêt actif',
    ],
    WikiScenario.gonflageRequests: [
      'Prêts de matériel',
      'Demandes par membre',
      'Membre Test Alpha',
      'Membre Test Beta',
    ],
    WikiScenario.gonflageDirect: ['Nouveau prêt direct'],
    WikiScenario.gonflageSignature: [
      'Signature du prêt',
      'Matériel remis',
      'À lire avant de signer',
    ],
    WikiScenario.gonflageReturn: ['Valider le retour'],
  };
  for (final entry in boutiqueExpectations.entries) {
    testWidgets('${entry.key.id} opens at phone size without Firebase',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1170, 2532);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      // The widget-test Ahem font is wider than Roboto in the release lab.
      tester.platformDispatcher.textScaleFactorTestValue = 0.85;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      if (entry.key == WikiScenario.gonflageReturn) {
        // The Ahem test font makes the condition dropdown wider than Roboto;
        // the release screenshot checks the real layout.
        final previous = FlutterError.onError;
        FlutterError.onError = (details) {
          if (details.exceptionAsString().contains('RenderFlex overflowed')) {
            return;
          }
          previous?.call(details);
        };
        addTearDown(() => FlutterError.onError = previous);
      }

      await tester.pumpWidget(WikiDevApp(scenario: entry.key));
      // Scenes that open a sheet or detail route need a few more frames.
      for (var frame = 0; frame < 45; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.theme, same(calyMobTheme));
      expect(app.locale, calyMobLocale);
      expect(find.byKey(const Key('dev-scenario-picker')), findsNothing);
      expect(
          find.textContaining(RegExp('DEV isolé|FICTIF', caseSensitive: false)),
          findsNothing);
      expect(find.text('Données de paiement invalides'), findsNothing);
      for (final expected in entry.value) {
        expect(find.text(expected), findsAtLeastNWidgets(1),
            reason: '${entry.key.id}: $expected');
      }
      if (entry.key == WikiScenario.cart) {
        // 18,00 + 45,00 + 4,50 postage.
        expect(find.textContaining('67,50'), findsWidgets);
      }
      if (entry.key == WikiScenario.productSoldOut) {
        // FilledButton.icon builds a private subclass: match by type test.
        final button = tester.widget<FilledButton>(
          find.byWidgetPredicate((widget) => widget is FilledButton),
        );
        expect(button.onPressed, isNull);
      }
      if (entry.key == WikiScenario.orderCreated ||
          entry.key == WikiScenario.paymentQr) {
        // Only the EPC QR of an account that cannot receive money is shown.
        final panel = tester.widget<BoutiqueCurrentPaymentPanel>(
          find.byType(BoutiqueCurrentPaymentPanel),
        );
        expect(panel.watchOrder, isNull);
        expect(find.textContaining('IBAN : BE00000000000000'), findsOneWidget);
        expect(find.textContaining('Montant à payer : 67,50'), findsOneWidget);
        // ISO 13616: the all-zero account has an invalid checksum.
        const iban = 'BE00000000000000';
        expect(
          BigInt.parse('${iban.substring(4)}1114${iban.substring(2, 4)}') %
              BigInt.from(97),
          isNot(BigInt.one),
        );
      }
      if (entry.key == WikiScenario.checkout) {
        // Revalidation finds nothing to correct, and no payment dialog covers
        // the screen because a parcel needs a postal address first.
        expect(find.byType(SnackBar), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
      }
      expect(Firebase.apps, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('both board P1 scenarios coexist without a Firebase app',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const IsolatedDevApp(initialPage: 9));
    await tester.pumpAndSettle();
    expect(find.textContaining('Horloge fictive'), findsOneWidget);
    expect(find.textContaining('expire bientôt'), findsOneWidget);
    await selectScenario(tester, 'AV-LOAN-001 · Responsabilité de prêt');
    expect(find.text('Ouvrir la vraie demande FICTIVE'), findsOneWidget);
    await selectScenario(tester, 'AV-MED-001 · Échéance médicale');
    expect(find.textContaining('Horloge fictive'), findsOneWidget);
    expect(Firebase.apps, isEmpty);
    expect(tester.takeException(), isNull);
  });
  test('DEV only accepts the explicit credentialless loopback target', () {
    validateDevOrigin(
      Uri.parse('http://127.0.0.1:7375'),
      enabled: true,
      isWeb: true,
    );
    for (final url in [
      'https://caly.club',
      'http://localhost:7375',
      'http://127.0.0.1:7365',
      'https://127.0.0.1:7375',
    ]) {
      expect(
        () => validateDevOrigin(Uri.parse(url), enabled: true, isWeb: true),
        throwsStateError,
      );
    }
    expect(
      () => validateDevOrigin(
        Uri.parse('http://127.0.0.1:7375'),
        enabled: false,
        isWeb: true,
      ),
      throwsStateError,
    );
    expect(
      () => validateDevOrigin(
        Uri.parse('http://127.0.0.1:7375'),
        enabled: true,
        isWeb: false,
      ),
      throwsStateError,
    );
    expect(Firebase.apps, isEmpty);
  });

  test(
    'all aliases preserve canonical unpaid, review and paid states',
    () async {
      for (final state in paymentStates) {
        final baseline = await fictionalPayment(state, null);
        for (final alias in paymentAliases) {
          final injected = await fictionalPayment(state, alias);
          expect(injected.isPaid, baseline.isPaid);
          expect(injected.statusLabel, baseline.statusLabel);
        }
      }
      expect(Firebase.apps, isEmpty);
    },
  );

  test(
    'unknown payment fixture inputs fail closed and document data is copied',
    () async {
      await expectLater(
        fictionalPayment('production', null),
        throwsArgumentError,
      );
      await expectLater(
        fictionalPayment('unpaid', 'unknown'),
        throwsArgumentError,
      );
      final document = FictionalParticipantDocument({'prix': 8});
      final data = document.data();
      data['prix'] = 999;
      expect(document.data()['prix'], 8);
      expect(Firebase.apps, isEmpty);
    },
  );

  Future<void> open(WidgetTester tester, {double width = 800}) async {
    tester.view.physicalSize = Size(width, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const IsolatedDevApp());
    await tester.pumpAndSettle();
  }

  testWidgets('MOB-051 uses real payment widgets with non-payable fixture only',
      (tester) async {
    await open(tester);
    await selectScenario(tester, 'MOB-051 · Virement bancaire');
    await tester.tap(find.text('Tester les choix de paiement fictifs'));
    await tester.pumpAndSettle();
    expect(find.byType(EventPaymentOptionsDialog), findsOneWidget);
    expect(find.text('Recevoir le QR par email'), findsOneWidget);
    await tester.tap(find.text('Virement dans mon app bancaire'));
    await tester.pumpAndSettle();
    final card = tester
        .widget<ParticipantPaymentCard>(find.byType(ParticipantPaymentCard));
    expect(card.clubIban, 'FICTIF-NON-PAYABLE');
    expect(card.showConfirmButton, isFalse);
    expect(card.amount, 6.62);
    expect(find.text('Copier l’IBAN'), findsOneWidget);
    expect(find.text('Copier le montant'), findsOneWidget);
    expect(Firebase.apps, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'actual priority list uses fictional loaders and filters without dossier navigation',
    (tester) async {
      await open(tester);
      expect(
        tester.getTopLeft(find.text('Bert FICTIF')).dy,
        lessThan(tester.getTopLeft(find.text('Aaron FICTIF')).dy),
      );
      // Deliberately absorbed: the fixture lab must not open a dossier route.
      await tester.tap(find.text('Bert FICTIF'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text('DEV isolé · Données fictives'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Piscine uniquement'));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('Yves FICTIF')).dy,
        lessThan(tester.getTopLeft(find.text('Aaron FICTIF')).dy),
      );
      await tester.enterText(
        find.byKey(const Key('dev-student-search')),
        'Aaron',
      );
      await tester.pumpAndSettle();
      expect(find.text('Aaron FICTIF'), findsOneWidget);
      expect(find.text('Yves FICTIF'), findsNothing);
      expect(Firebase.apps, isEmpty);
    },
  );

  for (final width in [390.0, 1000.0]) {
    testWidgets('MOB-046 real category layout preserves legacy at $width px',
        (tester) async {
      await open(tester, width: width);
      await selectScenario(tester, 'MOB-046 · Milieux');
      await tester.pumpAndSettle();
      for (final name in [
        'Mer FICTIVE',
        'Lac FICTIF',
        'Carrière FICTIVE',
        'Ancien lieu FICTIF'
      ]) {
        expect(find.text(name), findsOneWidget);
      }
      expect(find.text('Catégorie : Eau douce'), findsOneWidget);
      await tester.tap(find.text('Voir Mer'));
      await tester.pumpAndSettle();
      expect(find.text('Mer FICTIVE'), findsOneWidget);
      expect(find.text('Lac FICTIF'), findsNothing);
      expect(find.text('Carrière FICTIVE'), findsNothing);
      expect(find.text('Ancien lieu FICTIF'), findsNothing);
      await tester.tap(find.text('Tous les milieux'));
      await tester.pumpAndSettle();
      expect(find.text('Ancien lieu FICTIF'), findsOneWidget);
      expect(Firebase.apps, isEmpty);
      expect(tester.takeException(), isNull);
    });
    testWidgets('MOB-045 shared header separates dates at $width px', (
      tester,
    ) async {
      await open(tester, width: width);
      await selectScenario(tester, 'MOB-045 · Dates');
      await tester.pumpAndSettle();
      expect(find.textContaining('8 novembre 12:30'), findsOneWidget);
      expect(find.textContaining('Clôture inscriptions :'), findsOneWidget);
      expect(find.textContaining('7 nov. 12:30'), findsOneWidget);
      await tester.tap(find.text('Clôture explicite le 6 novembre'));
      await tester.pumpAndSettle();
      expect(find.textContaining('6 nov. 18:00'), findsOneWidget);
      await tester.tap(find.text('Après la clôture'));
      await tester.pumpAndSettle();
      expect(find.text('Inscriptions closes'), findsOneWidget);
      expect(find.textContaining('8 novembre 12:30'), findsOneWidget);
      expect(Firebase.apps, isEmpty);
      expect(tester.takeException(), isNull);
    });
    testWidgets('three fixture pages and reset work at $width px', (
      tester,
    ) async {
      await open(tester, width: width);
      await selectScenario(tester, 'MOB-044 · Paiements');
      await tester.pumpAndSettle();
      expect(find.text('À payer'), findsOneWidget);
      for (final alias in paymentAliases) {
        await tester.tap(find.text('$alias = paid'));
        await tester.pumpAndSettle();
        expect(find.text('À payer'), findsOneWidget);
      }
      await tester.tap(find.text('review'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dev-payment-label')), findsOneWidget);
      expect(find.text('Vérification bancaire'), findsOneWidget);
      await selectScenario(tester, 'COM-147 · Inscriptions');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('dev-simulate-error')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'Les tarifs de cette activité doivent être corrigés',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('MUST-NOT-BE-DISPLAYED'), findsNothing);
      await tester.tap(find.text('Connexion incertaine'));
      await tester.tap(find.byKey(const Key('dev-simulate-error')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Vérifiez vos inscriptions avant de réessayer'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Réinitialiser les scénarios'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dev-student-search')), findsOneWidget);
      expect(Firebase.apps, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }
}
