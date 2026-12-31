import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../config/app_colors.dart';
import '../../config/firebase_config.dart';
import '../../models/cotisation/cotisation_models.dart';
import '../../models/member_profile.dart';
import '../../providers/auth_provider.dart';
import '../../services/cotisation/cotisation_service.dart';
import '../../services/profile_service.dart';
import '../../widgets/ocean/ocean_gradient_background.dart';
import '../../widgets/payment_communication_copy_button.dart';

class MaCotisationScreen extends StatefulWidget {
  final MemberProfile? profile;

  const MaCotisationScreen({
    super.key,
    this.profile,
  });

  @override
  State<MaCotisationScreen> createState() => _MaCotisationScreenState();
}

class _MaCotisationScreenState extends State<MaCotisationScreen>
    with WidgetsBindingObserver {
  final CotisationService _service = CotisationService();
  final ProfileService _profileService = ProfileService();
  bool _creating = false;
  String? _selectedTariffCode;
  (String, String)? _selectionContext;
  (String, String)? _paymentOptionsKey;
  Future<CotisationPaymentOptions>? _paymentOptions;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      setState(() => _paymentOptionsKey = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title:
            const Text('Ma cotisation', style: TextStyle(color: Colors.white)),
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: OceanGradientBackground(
        creatures: CreatureSet.bubbles,
        child: SafeArea(
          child: _buildProfileLoader(),
        ),
      ),
    );
  }

  Widget _buildProfileLoader() {
    final userId = context.watch<AuthProvider>().currentUser?.uid ?? '';

    if (userId.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white),
      );
    }

    return StreamBuilder<MemberProfile?>(
      stream:
          _profileService.watchProfile(FirebaseConfig.defaultClubId, userId),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            widget.profile == null) {
          return const Center(
            child: CircularProgressIndicator(color: Colors.white),
          );
        }

        final profile = snapshot.data ??
            (widget.profile?.id == userId ? widget.profile : null);
        if (profile == null) {
          return const _CenteredNotice(
            title: 'Profil indisponible',
            message: 'Impossible de charger votre fiche membre.',
          );
        }

        return _buildWithProfile(profile);
      },
    );
  }

  Widget _buildWithProfile(MemberProfile profile) {
    return StreamBuilder<MembershipSeason?>(
      stream: _service.watchActiveSeason(FirebaseConfig.defaultClubId),
      builder: (context, seasonSnapshot) {
        if (seasonSnapshot.connectionState == ConnectionState.waiting) {
          return const Center(
            child: CircularProgressIndicator(color: Colors.white),
          );
        }

        final season = seasonSnapshot.data;
        if (season == null) {
          return const _CenteredNotice(
            title: 'Aucun tarif actif',
            message: 'Les cotisations ne sont pas encore configurées.',
          );
        }

        return StreamBuilder<List<CotisationPayment>>(
          stream: _service.watchMyPayments(
            clubId: FirebaseConfig.defaultClubId,
            memberId: profile.id,
          ),
          builder: (context, paymentSnapshot) {
            final payments = paymentSnapshot.data ?? const [];
            final activePayments = payments
                .where(
                  (payment) =>
                      payment.seasonId == season.id &&
                      (payment.status == 'awaiting_payment' ||
                          payment.status == 'paid'),
                )
                .toList();
            if (paymentSnapshot.hasError) {
              return const _CenteredNotice(
                title: 'Paiements indisponibles',
                message:
                    'Impossible de vérifier vos paiements. Réessayez plus tard.',
              );
            }
            if (paymentSnapshot.connectionState == ConnectionState.waiting) {
              return const Center(
                child: CircularProgressIndicator(color: Colors.white),
              );
            }
            final optionsKey = (profile.id, season.id);
            if (_paymentOptionsKey != optionsKey) {
              _paymentOptionsKey = optionsKey;
              _paymentOptions = _service.getPaymentOptions(
                FirebaseConfig.defaultClubId,
                season.id,
              );
            }
            return FutureBuilder<CotisationPaymentOptions>(
              future: _paymentOptions,
              builder: (context, periodSnapshot) {
                if (periodSnapshot.connectionState == ConnectionState.waiting) {
                  return const Center(
                    child: CircularProgressIndicator(color: Colors.white),
                  );
                }
                final options = periodSnapshot.data;
                if (options == null) {
                  return const _CenteredNotice(
                    title: 'Période indisponible',
                    message:
                        'Impossible de vérifier votre période. Ouvrez à nouveau cet écran.',
                  );
                }
                final mergedPayments = {
                  for (final payment in options.legacyPayments)
                    payment.id: payment,
                  for (final payment in activePayments) payment.id: payment,
                }.values.toList();
                return _buildContent(profile, season, mergedPayments, options);
              },
            );
          },
        );
      },
    );
  }

  Widget _buildContent(
    MemberProfile profile,
    MembershipSeason season,
    List<CotisationPayment> payments,
    CotisationPaymentOptions options,
  ) {
    final selectionContext = (profile.id, season.id);
    if (_selectionContext != selectionContext) {
      _selectionContext = selectionContext;
      _selectedTariffCode = null;
    }
    final period = options.period;
    final formatter = NumberFormat.currency(
      locale: 'fr_BE',
      symbol: '€',
      decimalDigits: 2,
    );
    final currentCode = profile.membershipCategoryCode ?? '';
    final allowedCodes = selectableMembershipCategories(currentCode);
    final selectedPayments =
        payments.where((payment) => payment.period == period).toList();
    final pending = selectedPayments
        .where((payment) => payment.status == 'awaiting_payment')
        .toList();
    final pendingCode =
        pending.length == 1 && allowedCodes.contains(pending.first.tariffCode)
            ? pending.first.tariffCode
            : null;
    final selectedCode = allowedCodes.contains(_selectedTariffCode)
        ? _selectedTariffCode!
        : pendingCode ?? currentCode;
    final tariff = season.tariffs.firstWhere(
      (entry) => entry.code == selectedCode,
      orElse: () => const MembershipTariff(id: '', code: '', label: ''),
    );
    final choices = season.tariffs
        .where((entry) =>
            allowedCodes.contains(entry.code) &&
            entry.label.isNotEmpty &&
            (entry.code == currentCode ||
                (entry.priceForPeriod(period) ?? 0) > 0))
        .toList();
    final changingTariff = selectedCode != currentCode;
    final paid =
        selectedPayments.where((payment) => payment.status == 'paid').toList();
    final paidForPeriod = paid.isNotEmpty;
    final seasonPaid = payments.any((payment) => payment.status == 'paid');
    final targetValidity = _targetValidityUntil(season, period);
    final covered = options.alreadyCovered ||
        seasonPaid ||
        (profile.cotisationValidite != null &&
            !_dateOnly(profile.cotisationValidite!)
                .isBefore(_dateOnly(targetValidity)));
    final fullPrice = tariff.priceForPeriod(period);
    final paidCents = paid.fold<int>(
        0, (sum, payment) => sum + (payment.amount * 100).round());
    final outstanding = fullPrice == null
        ? null
        : ((fullPrice * 100).round() - paidCents) / 100;
    final needsSupplement = paid.isNotEmpty &&
        paid.any((p) => p.tariffCode != selectedCode) &&
        outstanding != null &&
        outstanding > 0;
    final paidForSelected = paid.any((p) => p.tariffCode == selectedCode);
    final priceChanged =
        paidForSelected && outstanding != null && outstanding != 0;
    final alreadyCovered =
        covered && !changingTariff && !needsSupplement && !priceChanged;
    final unknownPaidAmount = priceChanged ||
        (!alreadyCovered &&
            covered &&
            (paid.isEmpty ||
                paid.any((p) =>
                    p.amount <= 0 ||
                    p.bankTransactionId == null ||
                    p.bankTransactionId!.isEmpty)));
    final hasPendingConflict = options.hasPendingConflict ||
        pending.length > 1 ||
        payments.any((payment) =>
            payment.status == 'awaiting_payment' && payment.period != period);
    final replacing =
        pending.length == 1 && pending.first.tariffCode != selectedCode;
    final visiblePayment =
        alreadyCovered || hasPendingConflict || pending.isEmpty || replacing
            ? null
            : pending.first;
    final calculatedPrice = visiblePayment?.amount ?? outstanding;
    final price = unknownPaidAmount
        ? null
        : calculatedPrice == null
            ? null
            : (calculatedPrice < 0 ? 0.0 : calculatedPrice);
    final isOpen = season.paymentStatus == 'open';
    final tariffReady =
        isOpen && tariff.code.isNotEmpty && price != null && price > 0;
    final canSendPaymentEmail =
        tariffReady && visiblePayment?.status == 'awaiting_payment';
    final canCreatePayment = tariffReady &&
        !alreadyCovered &&
        !unknownPaidAmount &&
        !hasPendingConflict &&
        !canSendPaymentEmail;
    final canCancelPending =
        alreadyCovered && pending.isNotEmpty && !hasPendingConflict;
    final showPaymentButton = canCancelPending ||
        (tariffReady &&
            !alreadyCovered &&
            !unknownPaidAmount &&
            !hasPendingConflict);
    // Honorary members owe nothing; the amount is a voluntary contribution.
    final isVoluntary = selectedCode == 'membre_honneur';
    final paymentButtonLabel = _creating
        ? 'Envoi...'
        : canCancelPending
            ? 'Confirmer ce type'
            : canSendPaymentEmail
                ? visiblePayment?.emailSentAt == null
                    ? 'Envoyer l’email de paiement'
                    : 'Renvoyer l’email de paiement'
                : isVoluntary
                    ? 'Verser ma contribution (facultatif)'
                    : 'Payer ma cotisation';

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
      children: [
        Material(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  profile.fullName,
                  style: const TextStyle(
                    color: AppColors.donkerblauw,
                    fontSize: 22,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Saison ${season.label}',
                  style: TextStyle(
                    color: Colors.grey.shade700,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 18),
                _InfoLine(label: 'Type de membre', value: tariff.label),
                if (choices.any((choice) => choice.code != selectedCode))
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _creating
                          ? null
                          : () async {
                              final selected =
                                  await showModalBottomSheet<String>(
                                context: context,
                                builder: (context) => SafeArea(
                                  child: ListView(
                                    shrinkWrap: true,
                                    children: [
                                      const ListTile(
                                          title: Text(
                                              'Choisir un type de membre',
                                              style: TextStyle(
                                                  fontWeight:
                                                      FontWeight.bold))),
                                      ...choices.map((option) => ListTile(
                                            title: Text(option.label),
                                            trailing:
                                                option.code == selectedCode
                                                    ? const Icon(Icons.check)
                                                    : null,
                                            onTap: () => Navigator.pop(
                                                context, option.code),
                                          )),
                                    ],
                                  ),
                                ),
                              );
                              if (selected != null && mounted) {
                                setState(() => _selectedTariffCode = selected);
                              }
                            },
                      icon: const Icon(Icons.edit_outlined),
                      label: const Text('Choisir un autre type'),
                    ),
                  ),
                _InfoLine(label: 'Période', value: _periodLabel(period)),
                if (profile.cotisationValidite != null)
                  _InfoLine(
                    label: 'Cotisation actuelle',
                    value:
                        'valable jusqu’au ${DateFormat('dd/MM/yyyy').format(profile.cotisationValidite!)}',
                  ),
                if (paidCents > 0 &&
                    (changingTariff || needsSupplement) &&
                    !unknownPaidAmount) ...[
                  _InfoLine(
                      label: 'Tarif choisi',
                      value: fullPrice == null
                          ? 'Non disponible'
                          : formatter.format(fullPrice)),
                  _InfoLine(
                      label: 'Déjà payé',
                      value: formatter.format(paidCents / 100)),
                ],
                _InfoLine(
                  label: paidCents > 0 && (changingTariff || needsSupplement)
                      ? 'Différence à payer'
                      : 'Montant',
                  value: price == null
                      ? (unknownPaidAmount ? 'À vérifier' : 'Non disponible')
                      : formatter.format(price),
                  highlight: true,
                ),
                if (profile.lifrasId?.isNotEmpty == true)
                  _InfoLine(label: 'ID LIFRAS', value: profile.lifrasId!),
                if (visiblePayment?.validityUntil != null &&
                    profile.cotisationValidite == null)
                  _InfoLine(
                    label: 'Validité',
                    value: DateFormat('dd/MM/yyyy')
                        .format(visiblePayment!.validityUntil!),
                  ),
                const SizedBox(height: 18),
                if (!unknownPaidAmount && (replacing || canCancelPending)) ...[
                  _StatusBox(
                    color: const Color(0xFFFFF3E0),
                    textColor: const Color(0xFFE65100),
                    icon: Icons.warning_amber_outlined,
                    title: canCancelPending
                        ? 'Demande en attente'
                        : 'Nouvelle demande de paiement',
                    text: alreadyCovered
                        ? 'Confirmez votre choix pour annuler la demande précédente. Ne payez pas son QR code.'
                        : 'Si vous confirmez ce choix, utilisez uniquement le nouveau mail de paiement. Ne payez pas l’ancien QR code.',
                  ),
                  const SizedBox(height: 12),
                ],
                if (unknownPaidAmount) ...[
                  const _StatusBox(
                      color: Color(0xFFFFF3E0),
                      textColor: Color(0xFFE65100),
                      icon: Icons.warning_amber_outlined,
                      title: 'Montant à vérifier',
                      text:
                          'Contactez le club pour vérifier le montant déjà payé.'),
                  const SizedBox(height: 12),
                ],
                if (alreadyCovered) ...[
                  _StatusBox(
                    color: const Color(0xFFE8F5E9),
                    textColor: const Color(0xFF1B5E20),
                    icon: Icons.check_circle_outline,
                    title: paidForPeriod
                        ? 'Cotisation payée'
                        : 'Paiement pas nécessaire',
                    text:
                        'Votre cotisation actuelle couvre déjà cette période. '
                        'Le renouvellement sera utile en janvier du prochain exercice.',
                  ),
                  const SizedBox(height: 12),
                ] else if (canCreatePayment) ...[
                  _StatusBox(
                    color: const Color(0xFFE8F5E9),
                    textColor: const Color(0xFF1B5E20),
                    icon: isVoluntary
                        ? Icons.volunteer_activism_outlined
                        : Icons.payments_outlined,
                    title: isVoluntary
                        ? 'Cotisation gratuite'
                        : 'Cotisation à payer',
                    text: isVoluntary
                        ? 'En tant que membre d’honneur, vous ne devez rien payer. '
                            'Si vous le souhaitez, vous pouvez verser une contribution LIFRAS volontaire.'
                        : 'C’est le moment de payer votre cotisation.',
                  ),
                  const SizedBox(height: 12),
                ],
                if (!isOpen)
                  _StatusBox(
                    color: Colors.amber.shade50,
                    textColor: Colors.amber.shade900,
                    icon: Icons.lock_clock,
                    title: 'Cotisations fermées',
                    text: _closedPaymentMessage(season),
                  )
                else if (hasPendingConflict && !alreadyCovered)
                  const _StatusBox(
                    color: Color(0xFFFFF3E0),
                    textColor: Color(0xFFE65100),
                    icon: Icons.warning_amber_outlined,
                    title: 'Cotisation à vérifier',
                    text:
                        'Contactez le club au sujet de votre demande de paiement.',
                  )
                else if (tariff.code.isEmpty)
                  const _StatusBox(
                    color: Color(0xFFFFEBEE),
                    textColor: Color(0xFFB71C1C),
                    icon: Icons.error_outline,
                    text: 'Votre type de membre n’est pas configuré.',
                  )
                else if (!unknownPaidAmount && (price == null || price <= 0))
                  const _StatusBox(
                    color: Color(0xFFFFEBEE),
                    textColor: Color(0xFFB71C1C),
                    icon: Icons.error_outline,
                    text:
                        'Aucun montant à payer. Contactez le club pour vérifier votre changement de catégorie.',
                  )
                else if (!unknownPaidAmount && visiblePayment != null)
                  _PaymentQr(payment: visiblePayment, formatter: formatter),
                if (showPaymentButton) ...[
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        foregroundColor: Colors.white, backgroundColor: AppColors.middenblauw,
                        disabledBackgroundColor: Colors.grey.shade300,
                        disabledForegroundColor: Colors.grey.shade700,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: !_creating
                          ? () => _createPayment(
                                period,
                                season.id,
                                selectedCode,
                                observedPendingPaymentId:
                                    pending.isEmpty ? null : pending.first.id,
                                observedPaidPaymentIds: payments
                                    .where((p) => p.status == 'paid')
                                    .map((p) => p.id)
                                    .toList(),
                                expectedAmountCents: canCancelPending
                                    ? 0
                                    : (price! * 100).round(),
                                cancelPending: canCancelPending,
                                resendEmail: canSendPaymentEmail,
                              )
                          : null,
                      icon: _creating
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Icon(canSendPaymentEmail
                              ? Icons.mark_email_read_outlined
                              : Icons.qr_code_2),
                      label: Text(
                        paymentButtonLabel,
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _createPayment(
    String period,
    String seasonId,
    String tariffCode, {
    required String? observedPendingPaymentId,
    required List<String> observedPaidPaymentIds,
    required int expectedAmountCents,
    bool cancelPending = false,
    bool resendEmail = false,
  }) async {
    setState(() => _creating = true);
    try {
      final delivery = await _service.createPayment(
        FirebaseConfig.defaultClubId,
        period: period,
        seasonId: seasonId,
        tariffCode: tariffCode,
        observedPendingPaymentId: observedPendingPaymentId,
        observedPaidPaymentIds: observedPaidPaymentIds,
        expectedAmountCents: expectedAmountCents,
        cancelPending: cancelPending,
        resendEmail: resendEmail,
      );
      if (!mounted) return;
      setState(() => _paymentOptionsKey = null);
      final message = switch (delivery) {
        'sent' => 'Email de paiement envoyé',
        'already_covered' => 'Aucun paiement nécessaire pour cette saison.',
        'cancelled_pending' =>
          'Demande précédente annulée. Ne payez pas son QR code.',
        'sending' => 'Envoi de l’email en cours.',
        _ => 'Les informations de paiement sont déjà disponibles.',
      };
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _paymentOptionsKey = null);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_paymentErrorMessage(error))),
      );
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  String _paymentErrorMessage(Object error) {
    if (error is FirebaseFunctionsException) {
      final details = error.details;
      if (details is Map && details['code'] == 'COTISATION_CLOSED') {
        return error.message ?? 'Les cotisations ne sont pas encore ouvertes.';
      }
      if (error.message != null &&
          error.message!.trim().isNotEmpty &&
          error.message!.trim().toLowerCase() != 'internal') {
        return error.message!.trim();
      }
    }
    return 'Impossible de créer le paiement pour le moment. Réessayez plus tard ou contactez le club.';
  }

  String _periodLabel(String period) {
    return period == 'sept_dec'
        ? 'Nouveau membre · Sept → Déc année suivante'
        : 'Jan → Déc';
  }

  DateTime _targetValidityUntil(MembershipSeason season, String period) {
    final validityYear =
        period == 'sept_dec' ? season.startYear + 2 : season.startYear + 1;
    return DateTime(validityYear, 1, 31);
  }

  DateTime _dateOnly(DateTime date) =>
      DateTime(date.year, date.month, date.day);

  String _closedPaymentMessage(MembershipSeason season) {
    if (season.paymentMessage.trim().isNotEmpty) {
      return _withoutSeasonYear(season.paymentMessage, season);
    }
    return 'Les cotisations ne sont pas encore ouvertes aux membres. '
        'Le paiement sera disponible ici dès que le club aura ouvert la période.';
  }

  String _withoutSeasonYear(String message, MembershipSeason season) {
    return message
        .replaceAll(season.label, '')
        .replaceAll(season.startYear.toString(), '')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
        .trim();
  }
}

class _PaymentQr extends StatelessWidget {
  final CotisationPayment payment;
  final NumberFormat formatter;

  const _PaymentQr({
    required this.payment,
    required this.formatter,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _StatusBox(
          color: const Color(0xFFE3F2FD),
          textColor: AppColors.donkerblauw,
          icon: Icons.mark_email_read_outlined,
          title: payment.emailSentAt == null
              ? 'Paiement en attente'
              : 'Email envoyé',
          text: payment.emailSentAt == null
              ? 'Vous pouvez demander l’email de paiement ou utiliser les coordonnées ci-dessous.'
              : 'Ouvrez l’email sur ordinateur et scannez le QR avec votre application bancaire.',
        ),
        const SizedBox(height: 14),
        _InfoLine(
          label: 'À payer',
          value: formatter.format(payment.amount),
          highlight: true,
        ),
        _InfoLine(label: 'Communication', value: payment.communication),
        PaymentCommunicationCopyButton(
          communication: payment.communication,
        ),
        const SizedBox(height: 8),
        if (payment.iban?.isNotEmpty == true)
          _CopyLine(label: 'IBAN', value: payment.iban!),
      ],
    );
  }
}

class _InfoLine extends StatelessWidget {
  final String label;
  final String value;
  final bool highlight;

  const _InfoLine({
    required this.label,
    required this.value,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          SizedBox(
            width: 132,
            child: Text(
              label,
              style: TextStyle(
                color: Colors.grey.shade700,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value.isEmpty ? '-' : value,
              style: TextStyle(
                color: highlight ? AppColors.oranje : AppColors.donkerblauw,
                fontWeight: highlight ? FontWeight.w900 : FontWeight.w700,
                fontSize: highlight ? 18 : 15,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CopyLine extends StatelessWidget {
  final String label;
  final String value;

  const _CopyLine({
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Expanded(child: _InfoLine(label: label, value: value)),
          IconButton(
            icon: const Icon(Icons.copy, size: 20),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: value));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Copié')),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _StatusBox extends StatelessWidget {
  final Color color;
  final Color textColor;
  final IconData icon;
  final String? title;
  final String text;

  const _StatusBox({
    required this.color,
    required this.textColor,
    required this.icon,
    required this.text,
    this.title,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(icon, color: textColor),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title != null) ...[
                  Text(
                    title!,
                    style: TextStyle(
                      color: textColor,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 3),
                ],
                Text(
                  text,
                  style: TextStyle(
                    color: textColor,
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CenteredNotice extends StatelessWidget {
  final String title;
  final String message;

  const _CenteredNotice({
    required this.title,
    required this.message,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Material(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.card_membership_outlined,
                    color: AppColors.middenblauw, size: 42),
                const SizedBox(height: 10),
                Text(
                  title,
                  style: const TextStyle(
                    color: AppColors.donkerblauw,
                    fontWeight: FontWeight.w900,
                    fontSize: 18,
                  ),
                ),
                const SizedBox(height: 6),
                Text(message, textAlign: TextAlign.center),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
