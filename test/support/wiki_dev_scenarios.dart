import 'package:calymob/models/activity_item.dart';
import 'package:calymob/models/boutique/boutique_product.dart';
import 'package:calymob/models/dive_location.dart';
import 'package:calymob/models/event_message.dart';
import 'package:calymob/models/exercice_lifras.dart';
import 'package:calymob/models/material_loan.dart';
import 'package:calymob/models/member_observation.dart';
import 'package:calymob/models/member_profile.dart';
import 'package:calymob/models/operation.dart';
import 'package:calymob/models/participant_operation.dart';
import 'package:calymob/models/tariff.dart';
import 'package:calymob/providers/activity_provider.dart';
import 'package:calymob/providers/auth_provider.dart';
import 'package:calymob/providers/boutique_cart_provider.dart';
import 'package:calymob/providers/event_message_provider.dart';
import 'package:calymob/providers/member_provider.dart';
import 'package:calymob/providers/operation_provider.dart';
import 'package:calymob/providers/unread_count_provider.dart';
import 'package:calymob/screens/boutique/boutique_cart_screen.dart';
import 'package:calymob/screens/boutique/mes_commandes_screen.dart';
import 'package:calymob/screens/boutique/boutique_checkout_screen.dart';
import 'package:calymob/screens/boutique/boutique_order_confirmation_screen.dart';
import 'package:calymob/screens/boutique/boutique_product_detail_screen.dart';
import 'package:calymob/screens/boutique/boutique_screen.dart';
import 'package:calymob/screens/operations/operation_detail_screen.dart';
import 'package:calymob/screens/operations/operations_list_screen.dart';
import 'package:calymob/screens/stock/material_returns_screen.dart';
import 'package:calymob/services/boutique/boutique_access_service.dart';
import 'package:calymob/services/boutique/boutique_service.dart';
import 'package:calymob/services/dive_location_service.dart';
import 'package:calymob/services/lifras_service.dart';
import 'package:calymob/services/material_loan_service.dart';
import 'package:calymob/services/material_return_service.dart';
import 'package:calymob/services/member_service.dart';
import 'package:calymob/services/member_observation_service.dart';
import 'package:calymob/services/operation_service.dart';
import 'package:calymob/services/profile_service.dart';
import 'package:calymob/theme/app_appearance.dart';
import 'package:calymob/widgets/boutique/boutique_access_guard.dart';
import 'package:calymob/widgets/boutique/boutique_current_payment_panel.dart';
import 'package:calymob/widgets/event_payment_options_dialog.dart';
import 'package:calymob/widgets/ocean/ocean_gradient_background.dart';
import 'package:calymob/widgets/participant_payment_card.dart';
import 'package:cloud_functions/cloud_functions.dart'
    show
        FirebaseFunctions,
        HttpsCallable,
        HttpsCallableOptions,
        HttpsCallableResult;
import 'package:firebase_auth/firebase_auth.dart' show User;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'loan_liability_dev_scenario.dart' show FictionalLoanRequestStore;

enum WikiScenario {
  eventDetail('wiki-evenement-detail'),
  registrationConfirmation('wiki-inscription-confirmation'),
  paymentOptions('wiki-paiement-choix'),
  bankTransfer('wiki-paiement-virement'),
  registrationStatus('wiki-inscription-statut'),
  eventList('wiki-evenements-liste'),
  // Member journey: Boutique and material loans.
  boutiqueMenu('wiki-membre-boutique-menu'),
  productDetail('wiki-membre-produit-detail'),
  productSoldOut('wiki-membre-produit-rupture'),
  cart('wiki-membre-panier'),
  checkout('wiki-membre-validation'),
  orderCreated('wiki-membre-commande-creee'),
  paymentQr('wiki-membre-paiement-qr'),
  loanRequestForm('wiki-membre-demande-formulaire'),
  catalogue('wiki-membre-boutique-catalogue'),
  myOrders('wiki-membre-mes-commandes'),
  orderDetail('wiki-membre-commande-detail'),
  loansEmpty('wiki-membre-prets-vide'),
  loansList('wiki-membre-prets-liste'),
  gonflageRequests('wiki-gonflage-demandes'),
  gonflageDirect('wiki-gonflage-pret-direct'),
  gonflageSignature('wiki-gonflage-signature'),
  gonflageReturn('wiki-gonflage-validation-retour');

  const WikiScenario(this.id);

  final String id;

  static WikiScenario? fromId(String id) {
    for (final scenario in values) {
      if (scenario.id == id) return scenario;
    }
    return null;
  }

  bool get isBoutiqueJourney => index >= boutiqueMenu.index;

  bool get isGonflage => const {
        gonflageRequests,
        gonflageDirect,
        gonflageSignature,
        gonflageReturn,
      }.contains(this);

  bool get isMaterialScreen =>
      isGonflage || this == loansEmpty || this == loansList;
}

const _clubId = 'wiki-club';
const _eventId = 'wiki-la-gombe';
const _memberId = 'wiki-membre-15';
const _organizerId = 'wiki-membre-03';
const _firstName = 'Anaïs';
const _lastName = 'Mertenvaux';
const _email = 'membre.15@example.org';
final _member = MemberProfile(
  id: _memberId,
  prenom: _firstName,
  nom: _lastName,
  email: _email,
  appRole: 'user',
  fonctionDefaut: 'membre',
  plongeurCode: '2',
);
const _price = 18.0;
const _methods = ['qr_immediate', 'qr_email', 'on_site'];
// The checksum is invalid and the account number is all zeros.
const _nonPayableIban = 'BE00000000000000';

class _WikiFixture {
  _WikiFixture(this.reference);

  DateTime _at(int days, int hour) =>
      DateTime(reference.year, reference.month, reference.day + days, hour);

  final DateTime reference;
  late final location = DiveLocation(
    id: 'la-gombe',
    name: 'La Gombe',
    country: 'BE',
    environment: DiveEnvironment.career,
    createdAt: reference,
    updatedAt: reference,
  );
  late final event = Operation(
    id: _eventId,
    type: 'evenement',
    categorie: 'plongee',
    titre: 'Plongée à La Gombe',
    description:
        'Rendez-vous au parking à 9 h. Prévoir le matériel eau froide.',
    montantPrevu: 0,
    statut: 'ouvert',
    eventNumber: '200001',
    dateDebut: _at(6, 9),
    dateFin: _at(6, 11),
    lieu: location.name,
    lieuId: location.id,
    lieuType: location.environment.operationLieuType,
    organisateurId: _organizerId,
    organisateurNom: 'Maëlle Dervaux-Lisart',
    capaciteMax: 20,
    prixMembre: _price,
    eventTariffs: [
      Tariff(
          id: 'membre',
          label: 'Membre',
          category: 'membre',
          price: _price,
          isDefault: true),
      Tariff(
          id: 'encadrant',
          label: 'Encadrants',
          category: 'encadrant',
          price: 12,
          displayOrder: 1),
    ],
    paymentRequired: true,
    registrationConfirmationPolicy: 'after_payment',
    allowedPaymentMethods: _methods,
    paymentDeadlineDays: 3,
    createdAt: reference,
    updatedAt: reference,
  );

  late final participants = [
    for (final (index, first, last) in const [
      (4, 'Loïc', 'Verhaumont'),
      (5, 'Noémie', 'Brisefort'),
      (6, 'Gaspard', 'Dumervin'),
      (7, 'Ariane', 'Beaufrel'),
      (8, 'Thibaut', 'Van Liermont'),
      (9, 'Lison', 'Goffinval'),
      (10, 'Simon', 'Bellerive'),
      (11, 'Émilie', 'Dardenval'),
      (12, 'Nicolas', 'Vandenbroelette'),
      (13, 'Salomé', 'Francheray'),
    ])
      ParticipantOperation(
        id: 'wiki-inscription-$index',
        operationId: _eventId,
        membreId: 'wiki-membre-$index',
        membrePrenom: first,
        membreNom: last,
        prix: index <= 5 ? 12 : _price,
        dateInscription: reference,
      ),
  ];

  ParticipantOperation ownInscription({required bool emailSent}) =>
      ParticipantOperation(
        id: 'wiki-inscription-15',
        operationId: _eventId,
        membreId: _memberId,
        membrePrenom: _firstName,
        membreNom: _lastName,
        prix: _price,
        dateInscription: reference,
        registrationStatus: 'pending_payment',
        paymentExpiresAt: reference.add(const Duration(days: 3)),
        paymentStatus: emailSent ? 'qr_email_sent' : null,
        paymentStatusAt: emailSent ? reference : null,
      );

  late final activities = [
    ActivityItem.fromOperation(event),
    for (final (id, title, place, category, day, hour, capacity, price)
        in const [
      (
        'blocry',
        'Entraînement piscine',
        'Piscine de Blocry',
        'piscine',
        3,
        20,
        24,
        5.0
      ),
      ('vodelee', 'Plongée à Vodelée', 'Vodelée', 'plongee', 13, 9, 18, 16.0),
      (
        'plate-taille',
        'Exploration de La Plate Taille',
        'La Plate Taille',
        'plongee',
        20,
        9,
        18,
        15.0
      ),
    ])
      ActivityItem.fromOperation(Operation(
        id: 'wiki-$id',
        type: 'evenement',
        categorie: category,
        titre: title,
        lieu: place,
        statut: 'ouvert',
        dateDebut: _at(day, hour),
        capaciteMax: capacity,
        prixMembre: price,
        montantPrevu: 0,
        createdAt: reference,
        updatedAt: reference,
      )),
  ];
}

class WikiDevApp extends StatelessWidget {
  const WikiDevApp({super.key, required this.scenario, this.reference});

  final WikiScenario scenario;

  // Native widget tests use a relative calendar so they keep working after 2027.
  final DateTime? reference;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'CalyMob',
        debugShowCheckedModeBanner: false,
        localizationsDelegates: calyMobLocalizations,
        supportedLocales: const [calyMobLocale],
        locale: calyMobLocale,
        theme: calyMobTheme,
        home: scenario.isBoutiqueJourney
            ? _WikiBoutiqueScene(scenario: scenario)
            : _WikiScene(
                scenario: scenario,
                fixture: _WikiFixture(reference ?? DateTime(2027, 3, 15, 9)),
              ),
      );
}

class _WikiScene extends StatefulWidget {
  const _WikiScene({required this.scenario, required this.fixture});

  final WikiScenario scenario;

  final _WikiFixture fixture;

  @override
  State<_WikiScene> createState() => _WikiSceneState();
}

class _WikiSceneState extends State<_WikiScene> {
  final _detailKey = GlobalKey();
  _WikiFixture get _fixture => widget.fixture;
  late final _inscription = switch (widget.scenario) {
    WikiScenario.paymentOptions ||
    WikiScenario.bankTransfer =>
      _fixture.ownInscription(emailSent: false),
    WikiScenario.registrationStatus => _fixture.ownInscription(emailSent: true),
    _ => null,
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      switch (widget.scenario) {
        case WikiScenario.registrationConfirmation:
          _openRegistrationConfirmation();
        case WikiScenario.paymentOptions:
          showDialog<String>(
            context: context,
            barrierDismissible: false,
            builder: (_) => EventPaymentOptionsDialog(
              amount: _price,
              allowedPaymentMethods: _fixture.event.allowedPaymentMethods,
            ),
          );
        case WikiScenario.bankTransfer:
          showParticipantPaymentCard(
            context: context,
            participantFirstName: _firstName,
            participantLastName: _lastName,
            participantEmail: _email,
            amount: _price,
            eventTitle: _fixture.event.titre,
            eventNumber: _fixture.event.eventNumber,
            eventId: _eventId,
            eventDate: _fixture.event.dateDebut,
            clubIban: _nonPayableIban,
            beneficiaryName: 'Club de plongée Calypso',
            showConfirmButton: false,
            instructionText:
                'Scannez ce QR avec un autre appareil ou copiez les coordonnées, '
                'puis ouvrez votre application bancaire pour effectuer le virement. '
                'Copier ne confirme aucun paiement.',
            onMarkAsPaid: () async {},
          );
        default:
          break;
      }
    });
  }

  void _openRegistrationConfirmation() {
    // Reuse the production button callback, which constructs the actual
    // confirmation dialog. The underlying scene is read-only.
    VoidCallback? open;
    void visit(Element element) {
      final child = element.widget;
      if (child is Text && child.data == "S'inscrire") {
        element.visitAncestorElements((ancestor) {
          final button = ancestor.widget;
          if (button is! ElevatedButton) return true;
          open = button.onPressed;
          return false;
        });
      }
      if (open == null) element.visitChildren(visit);
    }

    _detailKey.currentContext!.visitChildElements(visit);
    if (open == null) throw StateError('Registration button unavailable.');
    open!();
  }

  @override
  Widget build(BuildContext context) {
    final list = widget.scenario == WikiScenario.eventList;
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>(create: (_) => _WikiAuth()),
        ChangeNotifierProvider<MemberProvider>(create: (_) => _WikiMember()),
        if (list) ...[
          ChangeNotifierProvider<ActivityProvider>(
            create: (_) => _WikiActivities(_fixture.activities),
          ),
          ChangeNotifierProvider<UnreadCountProvider>(
            create: (_) => _WikiUnread(),
          ),
        ] else ...[
          ChangeNotifierProvider<OperationProvider>(
            create: (_) => _WikiOperations(_fixture, _inscription),
          ),
          ChangeNotifierProvider<EventMessageProvider>(
            create: (_) => _WikiMessages(),
          ),
        ],
      ],
      // Capture-only: do not open routes or actions that depend on Firebase.
      // Dialog routes are above this subtree and keep their regular controls.
      child: ExcludeFocus(
        child: IgnorePointer(
          child: list
              ? const OperationsListScreen()
              : OperationDetailScreen(
                  key: _detailKey,
                  clubId: _clubId,
                  operationId: _eventId,
                  operationService: _WikiOperationService(_inscription),
                  profileService: _WikiProfileService(),
                  observationService: _WikiObservationService(),
                  lifrasService: _WikiLifrasService(),
                  diveLocationService: _WikiLocationService(_fixture.location),
                  loadParticipantDirectory: false,
                ),
        ),
      ),
    );
  }
}

// Explicit in-memory implementations. Unexpected calls fail rather than
// delegating to an actual SDK or transport.
class _Fixture {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FixtureNotifier extends _Fixture with ChangeNotifier {}

class _WikiUser extends _Fixture implements User {
  @override
  String get uid => _memberId;

  @override
  String get email => _email;
}

class _WikiAuth extends _FixtureNotifier implements AuthProvider {
  @override
  User get currentUser => _WikiUser();
}

class _WikiMember extends _FixtureNotifier implements MemberProvider {
  @override
  String? get appRole => _member.appRole;

  @override
  bool isLoadedFor(String clubId, String userId) =>
      clubId == _clubId && userId == _memberId;

  @override
  List<String> get clubStatuten => _member.clubStatuten;

  @override
  bool get canCreateEvents => false;

  @override
  String? get plongeurCode => _member.plongeurCode;

  @override
  String get prenom => _firstName;

  @override
  String get nom => _lastName;
}

class _WikiOperations extends _FixtureNotifier implements OperationProvider {
  _WikiOperations(this.fixture, this.inscription);

  final _WikiFixture fixture;

  final ParticipantOperation? inscription;

  @override
  Operation get selectedOperation => fixture.event;

  @override
  List<ParticipantOperation> get selectedOperationParticipants => [
        ...fixture.participants.take(inscription == null ? 10 : 9),
        if (inscription != null) inscription!,
      ];

  @override
  int getParticipantCount(String operationId) =>
      selectedOperationParticipants.length;

  @override
  bool get isLoading => false;

  @override
  bool isUserRegistered(String operationId) => inscription != null;

  @override
  bool isUserWaitlisted(String operationId) => false;

  @override
  Future<bool> selectOperation(
          String clubId, String operationId, String userId) async =>
      true;
}

class _WikiMessages extends _FixtureNotifier implements EventMessageProvider {
  @override
  Stream<List<EventMessage>> watchMessages(String clubId, String operationId) =>
      const Stream.empty();
}

class _WikiOperationService extends _Fixture implements OperationService {
  _WikiOperationService(this.inscription);

  final ParticipantOperation? inscription;

  @override
  String newRegistrationRequestId() => 'wiki-registration-request';

  @override
  Future<ParticipantOperation?> getUserInscription({
    required String clubId,
    required String operationId,
    required String userId,
  }) async =>
      inscription;
}

class _WikiProfileService extends _Fixture implements ProfileService {
  @override
  Future<MemberProfile?> getProfile(String clubId, String userId) async =>
      _member;

  @override
  Future<MemberProfile?> getDirectoryProfile(
          String clubId, String userId) async =>
      MemberProfile(
        id: _organizerId,
        prenom: 'Maëlle',
        nom: 'Dervaux-Lisart',
        email: 'membre.03@example.org',
      );
}

class _WikiLocationService extends _Fixture implements DiveLocationService {
  _WikiLocationService(this.location);

  final DiveLocation location;
  @override
  Future<DiveLocation?> getLocationById(
          String clubId, String locationId) async =>
      location;
}

class _WikiObservationService extends _Fixture
    implements MemberObservationService {
  @override
  Stream<List<MemberObservation>> watchOwnSessionObservations(
    String clubId,
    String memberId,
    String sessionId,
  ) =>
      const Stream.empty();
}

class _WikiLifrasService extends _Fixture implements LifrasService {
  @override
  Future<List<ExerciceLIFRAS>> getAllExercices(String clubId,
          {bool strict = false}) async =>
      const [];

  @override
  Future<List<ExerciceLIFRAS>> getExercicesByNiveau(
    String clubId,
    NiveauLIFRAS niveau, {
    bool strict = false,
  }) async =>
      const [];
}

class _WikiActivities extends _FixtureNotifier implements ActivityProvider {
  _WikiActivities(this.activities);

  @override
  final List<ActivityItem> activities;

  @override
  bool get isLoading => false;

  @override
  bool get isLoadStalled => false;

  @override
  bool get includePast => false;

  @override
  String? get errorMessage => null;

  @override
  void listenToActivities(String clubId, {String? currentUserId}) {}
}

class _WikiUnread extends _FixtureNotifier implements UnreadCountProvider {
  @override
  bool get usesCursorReadState => false;

  @override
  int eventUnreadFor(String operationId) => 0;
}

// ---------------------------------------------------------------------------
// Member journey: Boutique and material loans. Fictional, in-memory data only.
// Payment is the EPC QR of an account that cannot receive money.
// ---------------------------------------------------------------------------

const _boutiqueMemberId = 'wiki-membre-test-alpha';
const _boutiqueMemberName = 'Membre Test Alpha';
const _boutiqueMemberEmail = 'membre.test.alpha@example.org';
const _gonflageMemberId = 'wiki-membre-test-gonflage';
const _orderId = 'wiki-commande-0001';
const _orderNumber = 'BTQ-2027-0001';

class _WikiBoutiqueCatalogue {
  static const _supplier = 'wiki-fournisseur';

  static BoutiqueProduct _product({
    required String id,
    required String name,
    required String description,
    required BoutiqueProductCategory category,
    required double price,
    required List<(String, int)> sizes,
    List<BoutiqueDeliveryMode> modes = const [BoutiqueDeliveryMode.poolPickup],
    Map<BoutiqueDeliveryMode, double> surcharges = const {},
  }) =>
      BoutiqueProduct(
        id: id,
        name: name,
        description: description,
        category: category,
        supplierId: _supplier,
        // No image URL: the lab refuses every request outside its own origin.
        images: const [],
        pricing: BoutiquePrice(salePrice: price, currency: 'EUR'),
        inventoryMode: BoutiqueInventoryMode.tracked,
        variants: [
          for (final (label, stock) in sizes)
            BoutiqueVariant(
              id: '$id-${label.toLowerCase()}',
              label: label,
              attributes: {'taille': label},
              stockCount: stock,
              allowBackorder: false,
            ),
        ],
        deliveryModes: modes,
        deliverySurcharges: surcharges,
        visibility: 'published',
      );

  static final shirt = _product(
    id: 'wiki-tshirt',
    name: 'T-shirt club Calypso',
    description: 'T-shirt en coton avec le logo du club. Coupe unisexe.',
    category: BoutiqueProductCategory.vetements,
    price: 18,
    sizes: const [('S', 8), ('M', 12), ('L', 5), ('XL', 2)],
    modes: const [BoutiqueDeliveryMode.poolPickup, BoutiqueDeliveryMode.post],
    surcharges: const {BoutiqueDeliveryMode.post: 4.5},
  );

  static final sweat = _product(
    id: 'wiki-sweat',
    name: 'Sweat à capuche Calypso',
    description: 'Sweat chaud pour les sorties en bord de carrière.',
    category: BoutiqueProductCategory.vetements,
    price: 45,
    sizes: const [('M', 6), ('L', 4)],
    modes: const [BoutiqueDeliveryMode.poolPickup, BoutiqueDeliveryMode.post],
    surcharges: const {BoutiqueDeliveryMode.post: 4.5},
  );

  // A single variant is selected automatically and shows the sold-out line.
  static final cap = _product(
    id: 'wiki-casquette',
    name: 'Casquette club Calypso',
    description: 'Casquette réglable brodée aux couleurs du club.',
    category: BoutiqueProductCategory.accessoiresClub,
    price: 12,
    sizes: const [('Taille unique', 0)],
  );

  static final all = [shirt, sweat, cap];

  /// Same key and prices as the product screen, so that checkout revalidation
  /// finds nothing to correct.
  static BoutiqueCartItem line(
    BoutiqueProduct product,
    String variantLabel,
    BoutiqueDeliveryMode mode,
    int qty,
  ) {
    final variant = product.variants.firstWhere((v) => v.label == variantLabel);
    final wire = boutiqueDeliveryModeWireValue(mode);
    return BoutiqueCartItem(
      key: boutiqueCartKey(
        productId: product.id,
        variantId: variant.id,
        deliveryMode: wire,
        personalization: const {},
      ),
      productId: product.id,
      productName: product.name,
      supplierId: product.supplierId,
      variantId: variant.id,
      variantLabel: variant.label,
      deliveryMode: wire,
      deliveryLabel: boutiqueDeliveryModeLabel(mode),
      qty: qty,
      unitPrice: product.priceForVariant(variant),
      deliverySurcharge: product.deliverySurcharges[mode] ?? 0,
      personalization: const {},
    );
  }

  static List<BoutiqueCartItem> get cartLines => [
        line(shirt, 'M', BoutiqueDeliveryMode.poolPickup, 1),
        line(sweat, 'L', BoutiqueDeliveryMode.post, 1),
      ];

  static double get cartTotal =>
      cartLines.fold(0, (sum, item) => sum + item.lineTotal);

  /// The server snapshot that the payment panel renders. Its EPC payload has
  /// the eleven lines the panel checks: the account is an invalid, all-zero IBAN.
  static Map<String, dynamic> get payment {
    final amount = cartTotal;
    const beneficiary = 'Club de plongée Calypso';
    return {
      'requestId': 'wiki-demande-1',
      'revision': 'wiki-revision-1',
      'kind': 'initial',
      'presentation': 'bank',
      'amount': amount,
      'orderTotal': amount,
      'receivedAmount': 0,
      'reportedAmount': 0,
      'communication': _orderNumber,
      'iban': _nonPayableIban,
      'beneficiary': beneficiary,
      'epcPayload': [
        'BCD',
        '002',
        '1',
        'SCT',
        '',
        beneficiary,
        _nonPayableIban,
        'EUR${amount.toStringAsFixed(2)}',
        '',
        '',
        _orderNumber,
      ].join('\n'),
    };
  }
}

class _WikiBoutiqueScene extends StatefulWidget {
  const _WikiBoutiqueScene({required this.scenario});

  final WikiScenario scenario;

  @override
  State<_WikiBoutiqueScene> createState() => _WikiBoutiqueSceneState();
}

class _WikiBoutiqueSceneState extends State<_WikiBoutiqueScene> {
  final _panelKey = GlobalKey();
  final _cart =
      BoutiqueCartProvider(authStateChanges: const Stream<User?>.empty());
  bool _ready = false;

  bool get _withCart => const {
        WikiScenario.cart,
        WikiScenario.checkout,
      }.contains(widget.scenario);

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  Future<void> _prepare() async {
    // The provider restores its lines from local storage asynchronously.
    // Changing it earlier would let the restore add the same lines twice.
    while (!_cart.loaded) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      if (!mounted) return;
    }
    await _cart.clear();
    if (_withCart) {
      for (final line in _WikiBoutiqueCatalogue.cartLines) {
        await _cart.addItem(line);
      }
    }
    if (!mounted) return;
    setState(() => _ready = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.scenario == WikiScenario.loanRequestForm) {
        showMaterialLoanRequestForm(
          context: context,
          // Reads and writes nothing: the capture only opens the form.
          service:
              MaterialReturnService(firestore: FictionalLoanRequestStore()),
          clubId: _clubId,
          memberId: _boutiqueMemberId,
          memberName: _boutiqueMemberName,
          memberEmail: _boutiqueMemberEmail,
        );
      }
      if (widget.scenario == WikiScenario.paymentQr) _scrollToPayment();
      _drive();
    });
  }

  /// Reaches the sheets and detail routes through the production callbacks of
  /// the real controls, because the scene itself ignores every pointer.
  Future<void> _drive() async {
    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 500));
    switch (widget.scenario) {
      case WikiScenario.orderDetail:
        await settle();
        await _press('BTQ-2027-0001');
      case WikiScenario.gonflageDirect:
        await settle();
        await _press('Prêt direct');
      case WikiScenario.gonflageSignature:
        await settle();
        await _press('Membre Test Alpha');
        await settle();
        await _press('Préparer le prêt');
        await settle();
        // Assign the physical items (N° CDC) the way staff do with the menu.
        final assigned = [
          _WikiLoanData.bottle.id,
          _WikiLoanData.vest.id,
        ];
        final dropdowns = <DropdownButtonFormField<String>>[];
        void collect(Element element) {
          final widget = element.widget;
          if (widget is DropdownButtonFormField<String>) dropdowns.add(widget);
          element.visitChildren(collect);
        }

        WidgetsBinding.instance.rootElement!.visitChildren(collect);
        for (var i = 0; i < dropdowns.length && i < assigned.length; i++) {
          dropdowns[i].onChanged?.call(assigned[i]);
        }
        await settle();
        await _press('Remettre le matériel (2)');
      case WikiScenario.gonflageReturn:
        await settle();
        await _press('Retours');
        await settle();
        await _press('Membre Test Gamma');
        await settle();
        await _press(_WikiLoanData.activeLoan('wiki-pret-2', 'PRET-2027-0002',
                'wiki-membre-test-gamma', 'Membre Test Gamma')
            .loanNumber);
        await settle();
      default:
        break;
    }
  }

  /// Calls the callback of the nearest control around the text [label].
  Future<void> _press(String label) async {
    VoidCallback? action;
    void visit(Element element) {
      if (action != null) return;
      final child = element.widget;
      if (child is Text && child.data == label) {
        element.visitAncestorElements((ancestor) {
          final control = ancestor.widget;
          final callback = switch (control) {
            InkWell() => control.onTap,
            ButtonStyleButton() => control.onPressed,
            _ => null,
          };
          if (callback == null) return true;
          action = callback;
          return false;
        });
      }
      if (action == null) element.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement!.visitChildren(visit);
    if (action == null) throw StateError('Control unavailable: $label');
    action!();
  }

  // The panel loads its snapshot a moment after the first frame.
  Future<void> _scrollToPayment() async {
    await Future<void>.delayed(const Duration(milliseconds: 150));
    final panel = _panelKey.currentContext;
    if (!mounted || panel == null) return;
    await Scrollable.ensureVisible(panel);
  }

  @override
  void dispose() {
    _cart.dispose();
    super.dispose();
  }

  Widget _screen() => switch (widget.scenario) {
        WikiScenario.boutiqueMenu => BoutiqueScreen(
            accessService: _WikiBoutiqueAccess(),
            clubId: _clubId,
          ),
        WikiScenario.productDetail =>
          BoutiqueProductDetailScreen(product: _WikiBoutiqueCatalogue.shirt),
        WikiScenario.productSoldOut =>
          BoutiqueProductDetailScreen(product: _WikiBoutiqueCatalogue.cap),
        WikiScenario.cart => const BoutiqueCartScreen(),
        WikiScenario.checkout => BoutiqueCheckoutScreen(
            boutiqueService: _WikiBoutiqueService(_WikiBoutiqueCatalogue.all),
          ),
        WikiScenario.orderCreated ||
        WikiScenario.paymentQr =>
          BoutiqueOrderConfirmationScreen(
            orderId: _orderId,
            orderNumber: _orderNumber,
            ogmDisplay: _orderNumber,
            iban: _nonPayableIban,
            beneficiary: 'Club de plongée Calypso',
            amount: _WikiBoutiqueCatalogue.cartTotal,
            paymentPanelBuilder: (orderId, showQr) => KeyedSubtree(
              key: _panelKey,
              child: BoutiqueCurrentPaymentPanel(
                orderId: orderId,
                showQr: showQr,
                // No stream: the panel shows exactly this snapshot.
                loadPayment: () async => _WikiBoutiqueCatalogue.payment,
              ),
            ),
          ),
        WikiScenario.catalogue => BoutiqueProductsScreen(
            boutiqueService: _WikiBoutiqueService(_WikiBoutiqueCatalogue.all),
          ),
        WikiScenario.myOrders ||
        WikiScenario.orderDetail =>
          BoutiqueAccessScope(
            accessService: _WikiBoutiqueAccess(),
            clubId: _clubId,
            userId: _boutiqueMemberId,
            // The detail route is pushed above the providers of this scene.
            testUserIdOverride: _boutiqueMemberId,
            child: MesCommandesScreen(functions: _WikiFunctions()),
          ),
        WikiScenario.loansEmpty ||
        WikiScenario.loansList ||
        WikiScenario.gonflageRequests ||
        WikiScenario.gonflageDirect ||
        WikiScenario.gonflageSignature ||
        WikiScenario.gonflageReturn =>
          MaterialReturnsScreen(
            returnService: _WikiReturnService(widget.scenario),
            loanService: _WikiLoanService(widget.scenario),
            memberService: _WikiMemberService(),
          ),
        WikiScenario.loanRequestForm => const Scaffold(
            body: OceanGradientBackground(
              creatures: CreatureSet.bubbles,
              child: SizedBox.expand(),
            ),
          ),
        _ => throw StateError('Not a Boutique scenario: ${widget.scenario.id}'),
      };

  @override
  Widget build(BuildContext context) {
    if (!_ready) return const Scaffold();
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>(
            create: (_) => _WikiBoutiqueAuth(widget.scenario.isGonflage)),
        ChangeNotifierProvider<MemberProvider>(
            create: (_) => _WikiBoutiqueMember(widget.scenario.isGonflage)),
        ChangeNotifierProvider<BoutiqueCartProvider>.value(value: _cart),
      ],
      // Capture-only: no route or action may leave this screen. Modal routes
      // sit above this subtree and keep their regular controls.
      child: ExcludeFocus(child: IgnorePointer(child: _screen())),
    );
  }
}

class _WikiBoutiqueUser extends _Fixture implements User {
  _WikiBoutiqueUser(this.gonflage);

  final bool gonflage;

  @override
  String get uid => gonflage ? _gonflageMemberId : _boutiqueMemberId;

  @override
  String get email => _boutiqueMemberEmail;
}

class _WikiBoutiqueAuth extends _FixtureNotifier implements AuthProvider {
  _WikiBoutiqueAuth(this.gonflage);

  final bool gonflage;

  @override
  User get currentUser => _WikiBoutiqueUser(gonflage);

  @override
  bool get isLoading => false;
}

class _WikiBoutiqueMember extends _FixtureNotifier implements MemberProvider {
  _WikiBoutiqueMember(this.gonflage);

  final bool gonflage;

  @override
  bool get isGonflage => gonflage;

  @override
  String get displayName =>
      gonflage ? 'Membre Test Gonflage' : _boutiqueMemberName;

  @override
  String? get email => _boutiqueMemberEmail;
}

/// An ordinary active member: every member section is open, nothing else.
class _WikiBoutiqueAccess extends _Fixture implements BoutiqueAccessService {
  @override
  Stream<BoutiqueAccessState> watchBoutiqueAccess({
    required String clubId,
    required String userId,
  }) =>
      Stream.value(
        const BoutiqueAccessState(
          canAccess: true,
          visibility: {
            'produits': 'tous',
            'panier': 'tous',
            'commandes': 'tous',
            'cotisation': 'tous',
            'pretsMateriel': 'tous',
          },
          member: {'member_status': 'active', 'clubStatuten': <String>[]},
        ),
      );
}

class _WikiBoutiqueService extends _Fixture implements BoutiqueService {
  _WikiBoutiqueService(this.products);

  final List<BoutiqueProduct> products;

  @override
  Stream<List<BoutiqueProduct>> watchPublishedProducts(String clubId) =>
      Stream.value(products);
}

// ---------------------------------------------------------------------------
// Orders list and detail: an in-memory FirebaseFunctions.
// ---------------------------------------------------------------------------

class _WikiFunctions extends _Fixture implements FirebaseFunctions {
  @override
  HttpsCallable httpsCallable(String name, {HttpsCallableOptions? options}) {
    if (name != 'listBoutiqueOrders') {
      throw UnsupportedError('Only the read-only order list is available.');
    }
    return _WikiOrdersCallable();
  }
}

class _WikiOrdersCallable extends _Fixture implements HttpsCallable {
  static Map<String, dynamic> _item(
    BoutiqueProduct product,
    String size,
    BoutiqueDeliveryMode mode,
  ) {
    final line = _WikiBoutiqueCatalogue.line(product, size, mode, 1);
    return {
      'productId': product.id,
      'variantId': line.variantId,
      'deliveryMode': line.deliveryMode,
      'qty': 1,
      'lineTotal': line.lineTotal,
      'productSnapshot': {'name': product.name, 'variantLabel': size},
    };
  }

  static List<Map<String, dynamic>> get orders => [
        {
          'id': _orderId,
          'orderNumber': _orderNumber,
          'status': 'awaiting_payment',
          'paymentCommunication': _orderNumber,
          'pricing': {'total': _WikiBoutiqueCatalogue.cartTotal},
          'payment': {'status': 'pending', 'email_status': 'sent'},
          'items': [
            _item(_WikiBoutiqueCatalogue.shirt, 'M',
                BoutiqueDeliveryMode.poolPickup),
            _item(_WikiBoutiqueCatalogue.sweat, 'L', BoutiqueDeliveryMode.post),
          ],
        },
        {
          'id': 'wiki-commande-0002',
          'orderNumber': 'BTQ-2027-0002',
          'status': 'delivered',
          'paymentCommunication': 'BTQ-2027-0002',
          'pricing': {'total': 12.0},
          'payment': {'status': 'paid'},
          'items': [
            _item(_WikiBoutiqueCatalogue.cap, 'Taille unique',
                BoutiqueDeliveryMode.poolPickup),
          ],
        },
      ];

  @override
  Future<HttpsCallableResult<T>> call<T>([dynamic parameters]) async =>
      _WikiCallableResult<T>({'orders': orders} as T);
}

class _WikiCallableResult<T> extends _Fixture
    implements HttpsCallableResult<T> {
  _WikiCallableResult(this._data);

  final T _data;

  @override
  T get data => _data;
}

// ---------------------------------------------------------------------------
// Material loans: fictional items, loans and requests, served from memory.
// ---------------------------------------------------------------------------

class _WikiLoanData {
  static const bottle = MaterialLoanItem(
    id: 'wiki-bt-1',
    code: 'BT-012',
    name: 'Bouteille 12 L',
    variant: '12 L',
    status: 'disponible',
    typeId: 'bouteille',
    typeName: 'Bouteille',
  );

  static const vest = MaterialLoanItem(
    id: 'wiki-gilet-1',
    code: 'GILET-004',
    name: 'Gilet stabilisateur',
    brand: 'Marque Test',
    variant: 'M',
    status: 'disponible',
    typeId: 'gilet',
    typeName: 'Gilet',
  );

  static const regulator = MaterialLoanItem(
    id: 'wiki-det-1',
    code: 'DET-007',
    name: 'Détendeur',
    brand: 'Marque Test',
    status: 'disponible',
    typeId: 'detendeur',
    typeName: 'Détendeur',
  );

  static const catalog = [bottle, vest, regulator];

  static MaterialLoanRequest request(String id, String memberId, String name,
          DateTime start, DateTime end) =>
      MaterialLoanRequest(
        id: id,
        memberId: memberId,
        memberName: name,
        memberEmail: 'membre.test@example.org',
        itemIds: const [],
        lines: const [
          MaterialLoanRequestLine(
            category: 'Bouteille',
            attributes: {'option': '12 L'},
          ),
          MaterialLoanRequestLine(
            category: 'Gilet',
            attributes: {'option': 'M'},
          ),
        ],
        requestedStartDate: start,
        expectedReturnDate: end,
        status: 'submitted',
        items: const [],
      );

  static MaterialLoan activeLoan(
          String id, String number, String memberId, String name) =>
      MaterialLoan(
        id: id,
        loanNumber: number,
        memberId: memberId,
        memberName: name,
        itemIds: const ['wiki-bt-1', 'wiki-gilet-1'],
        loanDate: DateTime(2027, 3, 8),
        expectedReturnDate: DateTime(2027, 3, 29),
        cautionAmount: 50,
        cautionStatus: 'paid',
        status: 'actif',
        items: const [bottle, vest],
      );

  static final alphaRequest = request('wiki-demande-1', _boutiqueMemberId,
      _boutiqueMemberName, DateTime(2027, 3, 20), DateTime(2027, 3, 29));
  static final betaRequest = request('wiki-demande-2', 'wiki-membre-test-beta',
      'Membre Test Beta', DateTime(2027, 3, 22), DateTime(2027, 3, 31));
  static final alphaLoan = activeLoan(
      'wiki-pret-1', 'PRET-2027-0001', _boutiqueMemberId, _boutiqueMemberName);
  static final gammaLoan = activeLoan('wiki-pret-2', 'PRET-2027-0002',
      'wiki-membre-test-gamma', 'Membre Test Gamma');
}

class _WikiReturnService extends _Fixture implements MaterialReturnService {
  _WikiReturnService(this.scenario);

  final WikiScenario scenario;

  List<MaterialLoanRequest> get _requests => switch (scenario) {
        WikiScenario.loansList => [_WikiLoanData.alphaRequest],
        WikiScenario.loansEmpty => const [],
        WikiScenario.gonflageReturn => const [],
        _ => [_WikiLoanData.alphaRequest, _WikiLoanData.betaRequest],
      };

  @override
  bool get liabilityDeclarationEnabled => false;

  @override
  Stream<List<MaterialLoanRequest>> watchOpenLoanRequests({
    required String clubId,
  }) =>
      Stream.value(_requests);

  @override
  Stream<List<MaterialLoanRequest>> watchMyLoanRequests({
    required String clubId,
    required String memberId,
  }) =>
      Stream.value(
        _requests.where((request) => request.memberId == memberId).toList(),
      );

  @override
  Stream<List<MaterialLoan>> watchReturnableLoans(String clubId) =>
      Stream.value(scenario == WikiScenario.gonflageReturn
          ? [_WikiLoanData.gammaLoan]
          : const []);

  @override
  Stream<List<MaterialLoanItem>> watchRequestCatalog(String clubId) =>
      Stream.value(_WikiLoanData.catalog);
}

class _WikiLoanService extends _Fixture implements MaterialLoanService {
  _WikiLoanService(this.scenario);

  final WikiScenario scenario;

  @override
  Stream<List<MaterialLoan>> watchPendingPaymentLoans(String clubId) =>
      Stream.value(const []);

  @override
  Stream<List<MaterialLoan>> watchMyActiveLoans({
    required String clubId,
    required String memberId,
  }) =>
      Stream.value(scenario == WikiScenario.loansList
          ? [_WikiLoanData.alphaLoan]
          : const []);

  @override
  Future<List<MaterialLoanMember>> loadActiveMembers(String clubId) async => [
        const MaterialLoanMember(
            id: _boutiqueMemberId, name: _boutiqueMemberName),
        const MaterialLoanMember(
            id: 'wiki-membre-test-beta', name: 'Membre Test Beta'),
      ];
}

class _WikiMemberService extends _Fixture implements MemberService {
  @override
  Future<MemberProfile?> getMemberById(String clubId, String memberId) async =>
      MemberProfile(
        id: memberId,
        prenom: 'Membre',
        nom: 'Test',
        email: 'membre.test@example.org',
      );
}
