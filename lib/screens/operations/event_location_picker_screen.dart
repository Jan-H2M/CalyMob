import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../models/dive_location.dart';
import '../../services/dive_location_service.dart';
import '../../services/dive_location_sync_contract.dart';

/// Choix d'un lieu de plongée pour un événement existant.
///
/// Affiche les mêmes lieux que l'étape 1 de la création (« Pour les
/// activités » dans CalyCompta), avec le descriptif complet et les tarifs de
/// chaque lieu. Renvoie le [DiveLocation] choisi via `Navigator.pop`.
class EventLocationPickerScreen extends StatefulWidget {
  final String clubId;
  final String? currentLocationId;
  final DiveLocationService? locationService;

  const EventLocationPickerScreen({
    super.key,
    required this.clubId,
    this.currentLocationId,
    this.locationService,
  });

  @override
  State<EventLocationPickerScreen> createState() =>
      _EventLocationPickerScreenState();
}

class _EventLocationPickerScreenState extends State<EventLocationPickerScreen> {
  late final DiveLocationService _locationService =
      widget.locationService ?? DiveLocationService();
  bool _loading = true;
  DiveLocationLoadState _loadState = DiveLocationLoadState.empty;
  List<DiveLocation> _locations = [];
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final result =
        await _locationService.getEventLocationsWithState(widget.clubId);
    if (!mounted) return;
    setState(() {
      _locations = result.items;
      _loadState = result.state;
      _loading = false;
    });
  }

  List<DiveLocation> get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _locations;
    return _locations
        .where((location) =>
            location.name.toLowerCase().contains(q) ||
            location.country.toLowerCase().contains(q) ||
            (location.description ?? '').toLowerCase().contains(q))
        .toList();
  }

  String get _emptyMessage {
    if (_loadState == DiveLocationLoadState.offline) {
      return 'Hors connexion : impossible de charger les lieux.';
    }
    if (_loadState == DiveLocationLoadState.error) {
      return 'Les lieux n’ont pas pu être chargés.';
    }
    return _query.trim().isNotEmpty
        ? 'Aucun lieu trouvé'
        : 'Aucun lieu configuré';
  }

  @override
  Widget build(BuildContext context) {
    final locations = _filtered;
    return Scaffold(
      backgroundColor: AppColors.backgroundGrey,
      appBar: AppBar(
        title: const Text('Choisir un lieu',
            style: TextStyle(color: Colors.white)),
        backgroundColor: AppColors.donkerblauw,
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: TextField(
              onChanged: (value) => setState(() => _query = value),
              decoration: InputDecoration(
                hintText: 'Rechercher un lieu…',
                prefixIcon: const Icon(Icons.search),
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: Colors.grey[300]!),
                ),
              ),
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : locations.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.location_off,
                                  size: 48, color: Colors.grey[400]),
                              const SizedBox(height: 12),
                              Text(_emptyMessage,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: Colors.grey[600])),
                              const SizedBox(height: 12),
                              TextButton.icon(
                                onPressed: _load,
                                icon: const Icon(Icons.refresh),
                                label: const Text('Réessayer'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                        itemCount: locations.length,
                        itemBuilder: (context, index) =>
                            _buildCard(locations[index]),
                      ),
          ),
        ],
      ),
    );
  }

  static String _formatPrice(double price) => price == price.roundToDouble()
      ? price.toStringAsFixed(0)
      : price.toStringAsFixed(2).replaceAll('.', ',');

  Widget _buildCard(DiveLocation location) {
    final isCurrent = location.id == widget.currentLocationId;
    final description = location.description?.trim() ?? '';
    return GestureDetector(
      onTap: () => Navigator.pop(context, location),
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isCurrent ? AppColors.middenblauw : Colors.grey[200]!,
            width: isCurrent ? 2 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.location_on, size: 18, color: AppColors.middenblauw),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    location.name,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: AppColors.donkerblauw,
                    ),
                  ),
                ),
                Text(
                  isCurrent ? 'Lieu actuel' : location.country,
                  style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                ),
              ],
            ),
            if (description.isNotEmpty) ...[
              const SizedBox(height: 6),
              // Descriptif complet : c'est ce qui permet de choisir.
              Text(
                description,
                style: TextStyle(fontSize: 13, color: Colors.grey[700]),
              ),
            ],
            if (location.tariffs.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final tariff in location.tariffs)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppColors.lichtblauw.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        tariff.hasNumericPrice
                            ? '${tariff.label} ${_formatPrice(tariff.price)}€'
                            : tariff.label,
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.donkerblauw,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
