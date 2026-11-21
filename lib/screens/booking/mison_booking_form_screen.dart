import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;
import 'package:booking_system_flutter/screens/map/mison_location_picker_screen.dart';
import 'package:booking_system_flutter/utils/address_resolver.dart';
import 'package:booking_system_flutter/component/mison_service_image_header.dart';
import 'package:booking_system_flutter/component/mison_app_bar.dart';
import 'package:booking_system_flutter/component/dot_grid_background.dart';
import 'package:booking_system_flutter/component/nominatim_address_field.dart';
import 'package:booking_system_flutter/component/mison_favorite_places.dart';
import 'package:booking_system_flutter/services/favorite_places_store.dart';
import 'package:booking_system_flutter/model/mison_service_model.dart';
import 'package:booking_system_flutter/screens/booking/mison_confirm_booking_screen.dart';
import 'package:booking_system_flutter/services/location_service.dart';
import 'package:booking_system_flutter/utils/colors.dart';
import 'package:booking_system_flutter/utils/common.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:nb_utils/nb_utils.dart';
import 'package:intl/intl.dart';
import 'package:booking_system_flutter/utils/top_toast.dart';
import 'package:booking_system_flutter/utils/require_login.dart';
import 'package:booking_system_flutter/main.dart';

/// Écran formulaire de commande Mison
/// Correspond au design Figma "Onboarding_001"
class MisonBookingFormScreen extends StatefulWidget {
  final MisonService service;
  /// Prestataire choisi sur la carte « Notre réseau » : la commande lui est
  /// proposée en premier.
  final String? artisanId;
  final String? artisanName;

  const MisonBookingFormScreen({Key? key, required this.service, this.artisanId, this.artisanName}) : super(key: key);

  @override
  State<MisonBookingFormScreen> createState() => _MisonBookingFormScreenState();
}

class _MisonBookingFormScreenState extends State<MisonBookingFormScreen> {
  final _formKey = GlobalKey<FormState>();
  
  // Controllers
  final TextEditingController descriptionCont = TextEditingController();
  final TextEditingController zoneCont = TextEditingController();
  
  // Zone coordinates
  double? zoneLat;
  double? zoneLon;
  
  // Date/Time selection
  bool isImmediateService = true; // "Tout de suite" vs "Plus tard"
  DateTime? selectedDate;
  /// Semaine affichée dans le calendrier (0 = cette semaine), jusqu'à
  /// [_kMaxWeeks] semaines plus loin.
  int _weekOffset = 0;
  static const int _kMaxWeeks = 12;
  TimeOfDay? selectedTime;

  bool _isLocatingZone = false;
  /// Étape affichée sous le champ pendant « Ma position ».
  String? _locateStep;
  /// Précision (m) de la position trouvée, affichée une fois l'adresse remplie.
  double? _locatedAccuracy;
  /// Texte de la zone correspondant à zoneLat/zoneLon. Si le client modifie ou
  /// colle autre chose, la position n'est plus valable : elle est revérifiée.
  String? _resolvedText;

  /// Lieux favoris du client, proposés sous le champ d'adresse.
  List<FavoritePlace> _favorites = FavoritePlacesStore.load();

  /// « Ma position » : remplit la zone d'intervention avec l'adresse actuelle.
  ///
  /// 1. Seule l'autorisation de localisation est demandée.
  /// 2. Une position récente déjà connue du téléphone s'affiche tout de suite ;
  ///    sinon le GPS est interrogé, 12 s au plus (repli : dernière position).
  /// 3. L'adresse est retrouvée à partir de la position ; si elle ne l'est pas,
  ///    la position est quand même gardée (« Ma position actuelle »).
  @override
  void initState() {
    super.initState();
    zoneCont.addListener(_onZoneTextChanged);
    // Visiteur sans compte : se connecter avant de commander.
    if (!appStore.isLoggedIn) {
      afterBuildCreated(() async {
        if (!await requireClientLogin(context) && mounted) finish(context);
      });
    }
  }

  void _onZoneTextChanged() {
    if (zoneLat == null || zoneCont.text == _resolvedText) return;
    setState(() {
      zoneLat = null;
      zoneLon = null;
      _locatedAccuracy = null;
    });
  }

  /// Point de référence pour départager les lieux : la dernière position
  /// connue du téléphone (sans rien demander), sinon le centre de Dakar.
  Future<Position?> _referencePosition() async {
    try {
      final permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) return null;
      return await Geolocator.getLastKnownPosition();
    } catch (_) {
      return null;
    }
  }

  /// Adresse tapée ou collée (autre app, lien Google Maps…) sans choisir de
  /// suggestion : on la retrouve sur la carte avant de continuer. Introuvable
  /// → on bloque ; plusieurs lieux → le client choisit, du plus proche au plus loin.
  Future<bool> _ensureZoneLocated() async {
    if (zoneLat != null && zoneLon != null) return true;
    FocusScope.of(context).unfocus();
    setState(() {
      _isLocatingZone = true;
      _locateStep = 'Vérification de l\'adresse…';
    });
    List<ResolvedAddress> found = [];
    try {
      final ref = await _referencePosition();
      found = await resolveAddress(zoneCont.text, refLat: ref?.latitude, refLon: ref?.longitude);
    } finally {
      if (mounted) {
        setState(() {
          _isLocatingZone = false;
          _locateStep = null;
        });
      }
    }
    if (!mounted) return false;

    if (found.isEmpty) {
      TopToast.show(message: 'Adresse introuvable : placez votre lieu sur la carte.', type: TopToastType.error);
      await _pickOnMap();
      return zoneLat != null && zoneLon != null;
    }
    final chosen = found.length == 1 ? found.first : await _chooseAmong(found);
    if (chosen == null || !mounted) return false;
    var text = chosen.detail.isEmpty ? chosen.label : '${chosen.label}, ${chosen.detail}';
    if (chosen.label == 'Position partagée') {
      // Lien ou coordonnées collés : on affiche l'adresse plutôt que le lien.
      try {
        text = await buildFullAddressFromLatLong(chosen.lat, chosen.lon).timeout(const Duration(seconds: 8));
      } catch (_) {
        text = 'Position partagée';
      }
      if (!mounted) return false;
    }
    setState(() {
      _resolvedText = text;
      zoneCont.text = text;
      zoneLat = chosen.lat;
      zoneLon = chosen.lon;
      _locatedAccuracy = null;
    });
    return true;
  }

  /// Plusieurs lieux correspondent : le client choisit (les plus proches d'abord).
  Future<ResolvedAddress?> _chooseAmong(List<ResolvedAddress> options) {
    return showModalBottomSheet<ResolvedAddress>(
      context: context,
      backgroundColor: context.scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
              child: Text('Quelle adresse ?', style: boldTextStyle(size: 17)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('Plusieurs lieux correspondent, du plus proche au plus éloigné.',
                  style: secondaryTextStyle(size: 13)),
            ),
            for (final o in options)
              ListTile(
                leading: const Icon(Icons.location_on_rounded, color: kMisonGold),
                title: Text(o.label, style: primaryTextStyle(size: 15, weight: FontWeight.w600)),
                subtitle: Text(
                  [if (o.detail.isNotEmpty) o.detail, _formatKm(o.distanceKm)].join(' · '),
                  style: secondaryTextStyle(size: 12),
                ),
                onTap: () => Navigator.pop(sheet, o),
              ),
            8.height,
          ],
        ),
      ),
    );
  }

  /// « Choisir sur la carte » : lieu absent des recherches.
  Future<void> _pickOnMap() async {
    final initial = (zoneLat != null && zoneLon != null) ? LatLng(zoneLat!, zoneLon!) : null;
    final picked = await MisonLocationPickerScreen.open(context, initial: initial);
    if (picked == null || !mounted) return;
    setState(() {
      _resolvedText = picked.address;
      zoneCont.text = picked.address;
      zoneLat = picked.lat;
      zoneLon = picked.lon;
      _locatedAccuracy = null;
    });
  }

  void _useFavorite(FavoritePlace place) {
    FocusScope.of(context).unfocus();
    setState(() {
      _resolvedText = place.address;
      zoneCont.text = place.address;
      zoneLat = place.lat;
      zoneLon = place.lon;
      _locatedAccuracy = null;
    });
  }

  Future<void> _addZoneToFavorites() async {
    if (zoneLat == null || zoneLon == null) return;
    final saved = await saveFavoritePlace(context, address: zoneCont.text.trim(), lat: zoneLat!, lon: zoneLon!);
    if (saved && mounted) setState(() => _favorites = FavoritePlacesStore.load());
  }

  /// Lieux favoris en un appui, sous le champ d'adresse.
  Widget _buildFavoriteChips() {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            ActionChip(
              avatar: const Icon(Icons.map_outlined, size: 18, color: kMisonGold),
              label: const Text('Choisir sur la carte'),
              onPressed: _pickOnMap,
            ),
            8.width,
            for (final place in _favorites) ...[
              ChoiceChip(
                avatar: Icon(favoritePlaceIcon(place.label), size: 18, color: kMisonGold),
                label: Text(place.label),
                selected: zoneLat != null && place.isSamePlace(zoneLat!, zoneLon!),
                selectedColor: kMisonGold.withValues(alpha: 0.18),
                showCheckmark: false,
                onSelected: (_) => _useFavorite(place),
              ),
              8.width,
            ],
          ],
        ),
      ),
    );
  }

  String _formatKm(double km) => km < 1 ? 'à ${(km * 1000).round()} m' : 'à ${km.toStringAsFixed(1)} km';

  Future<void> _fillZoneWithCurrentLocation() async {
    if (_isLocatingZone) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _isLocatingZone = true;
      _locateStep = 'Localisation en cours…';
      _locatedAccuracy = null;
    });
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        TopToast.show(message: 'Activez la localisation de votre téléphone, puis réessayez.');
        await Geolocator.openLocationSettings();
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.deniedForever) {
        TopToast.show(message: 'Autorisez la localisation de MISON dans les réglages du téléphone.');
        await Geolocator.openAppSettings();
        return;
      }
      if (permission == LocationPermission.denied) {
        TopToast.show(message: 'Localisation refusée : saisissez votre adresse.');
        return;
      }

      // Position récente (moins de 2 min) : immédiate, inutile d'attendre le GPS.
      Position? position = await Geolocator.getLastKnownPosition();
      final recent = position != null &&
          DateTime.now().difference(position.timestamp) < const Duration(minutes: 2) &&
          position.accuracy <= 100;
      if (!recent) {
        try {
          position = await Geolocator.getCurrentPosition(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
              timeLimit: Duration(seconds: 12),
            ),
          );
        } catch (_) {
          // GPS trop long (intérieur) : dernière position connue, si elle existe.
          if (position == null) rethrow;
          TopToast.show(message: 'Position approximative : vérifiez l\'adresse.');
        }
      }
      if (!mounted) return;

      setState(() => _locateStep = 'Recherche de l\'adresse…');
      String address;
      try {
        address = await buildFullAddressFromLatLong(position.latitude, position.longitude)
            .timeout(const Duration(seconds: 8));
      } catch (_) {
        address = 'Ma position actuelle';
      }
      if (!mounted) return;

      setState(() {
        _resolvedText = address;
        zoneCont.text = address;
        zoneLat = position!.latitude;
        zoneLon = position.longitude;
        _locatedAccuracy = position.accuracy;
      });
    } catch (e) {
      log(e);
      TopToast.show(message: 'Impossible de récupérer votre position. Saisissez votre adresse.');
    } finally {
      if (mounted) {
        setState(() {
          _isLocatingZone = false;
          _locateStep = null;
        });
      }
    }
  }

  @override
  void dispose() {
    descriptionCont.dispose();
    zoneCont.removeListener(_onZoneTextChanged);
    zoneCont.dispose();
    super.dispose();
  }

  void _selectDate() async {
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: selectedDate ?? DateTime.now().add(const Duration(days: 1)),
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 90)),
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: ColorScheme.light(
              primary: kMisonGold,
              onPrimary: Colors.white,
              surface: context.cardColor,
            ),
          ),
          child: child!,
        );
      },
    );
    
    if (picked != null) {
      setState(() {
        selectedDate = picked;
        // Le calendrier de la semaine se place sur la date choisie.
        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        final thisWeek = today.subtract(Duration(days: today.weekday % 7));
        final day = DateTime(picked.year, picked.month, picked.day);
        _weekOffset = (day.difference(thisWeek).inDays ~/ 7).clamp(0, _kMaxWeeks);
      });
    }
  }

  void _selectTime(String timeSlot) {
    // Parse time slot like "09:00"
    final parts = timeSlot.split(':');
    if (parts.length == 2) {
      setState(() {
        selectedTime = TimeOfDay(
          hour: int.parse(parts[0]),
          minute: int.parse(parts[1]),
        );
      });
    }
  }

  // ignore: unused_element
  String _formatSelectedDate() {
    if (selectedDate == null) return '';
    return DateFormat('dd MMM yyyy', 'fr_FR').format(selectedDate!);
  }

  String _getServiceDateISO() {
    if (isImmediateService) {
      // Non envoyée : pour "Tout de suite", le serveur fixe lui-même l'heure (is_immediate).
      return DateTime.now().toIso8601String();
    }
    
    if (selectedDate != null && selectedTime != null) {
      final dateTime = DateTime(
        selectedDate!.year,
        selectedDate!.month,
        selectedDate!.day,
        selectedTime!.hour,
        selectedTime!.minute,
      );
      return dateTime.toIso8601String();
    }
    
    return DateTime.now().toIso8601String();
  }

  Future<void> _continueToConfirmation() async {
    if (_isLocatingZone) return;
    // Hors ligne : la commande ne peut pas partir, on ne va pas plus loin.
    if (!await isNetworkAvailable()) {
      TopToast.show(
        message: 'Vous êtes hors ligne. Connectez-vous à Internet pour passer une commande.',
        type: TopToastType.error,
      );
      return;
    }
    if (_formKey.currentState!.validate()) {
      if (!isImmediateService && (selectedDate == null || selectedTime == null)) {
        TopToast.show(message: 'Veuillez sélectionner une date et une heure');
        return;
      }
      
      if (zoneCont.text.trim().isEmpty) {
        TopToast.show(message: 'Veuillez sélectionner une zone d\'intervention');
        return;
      }
      // Adresse introuvable sur la carte : pas d'étape suivante.
      if (!await _ensureZoneLocated() || !mounted) return;

      // Navigate to confirmation screen
      MisonConfirmBookingScreen(
        service: widget.service,
        description: descriptionCont.text,
        zone: zoneCont.text,
        serviceDate: _getServiceDateISO(),
        isImmediate: isImmediateService,
        latitude: zoneLat,
        longitude: zoneLon,
        artisanId: widget.artisanId,
      ).launch(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      // Logo centré + fond de la page, comme les autres pages
      appBar: MisonAppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: kMisonDark),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: DotGridBackground(
        child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Image du service (coins arrondis), nom écrit dessus
              _buildServiceHeader(),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
              
                  if (widget.artisanId != null) ...[
                    _buildChosenArtisan(),
                    20.height,
                  ],

                  // Date selection
                  _buildDateSection(),
                  24.height,
              
                  // Calendar & Time (if "Plus tard")
                  if (!isImmediateService) ...[
                    _buildCalendarSection(),
                    16.height,
                    _buildTimeSlots(),
                    24.height,
                  ],
              
                  // Zone selection
                  _buildZoneDropdown(),
                  16.height,
              
                  // Description
                  _buildDescriptionField(),
                  24.height,
              
                  // Promise section
                  _buildPromiseSection(),
                  24.height,
              
                  // Continue button
                  AppButton(
                    width: context.width(),
                    color: kMisonGold,
                    text: 'Continuer',
                    textColor: Colors.white,
                    shapeBorder: RoundedRectangleBorder(borderRadius: radius(12)),
                    onTap: _continueToConfirmation,
                  ),
                  16.height,
                  ],
                ),
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }

  /// Prestataire choisi sur la carte : il reçoit la demande en premier.
  Widget _buildChosenArtisan() {
    final name = (widget.artisanName ?? '').isNotEmpty ? widget.artisanName! : 'ce prestataire';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: kMisonGold.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: kMisonGold.withValues(alpha: 0.3)),
      ),
      child: Row(children: [
        const Icon(Icons.person_pin_circle_rounded, color: kMisonGold, size: 22),
        10.width,
        Expanded(
          child: Text(
            'Votre demande sera envoyée à $name. S\'il refuse, nous chercherons '
            'un autre prestataire près de chez vous.',
            style: secondaryTextStyle(size: 13, color: kMisonDark),
          ),
        ),
      ]),
    );
  }

  /// Image du service avec son nom écrit dessus (composant commun).
  Widget _buildServiceHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: MisonServiceImageHeader(
        service: widget.service,
        fallbackIcon: _getIconForService(widget.service.name ?? ''),
      ),
    );
  }

  IconData _getIconForService(String serviceName) {
    final name = serviceName.toLowerCase();
    if (name.contains('électr') || name.contains('electr')) return Icons.electrical_services;
    if (name.contains('plomb')) return Icons.plumbing;
    if (name.contains('maçon') || name.contains('macon')) return Icons.construction;
    if (name.contains('menuis')) return Icons.carpenter;
    if (name.contains('peintr')) return Icons.format_paint;
    if (name.contains('carrel')) return Icons.grid_on;
    if (name.contains('climati') || name.contains('froid')) return Icons.ac_unit;
    if (name.contains('mecan')) return Icons.build;
    return Icons.handyman;
  }

  Widget _buildDateSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Choisir la date prévue pour les travaux',
          style: boldTextStyle(size: 16),
        ),
        12.height,
        Row(
          children: [
            Expanded(
              child: _DateToggleButton(
                label: 'Tout de suite',
                icon: Icons.flash_on,
                isSelected: isImmediateService,
                onTap: () => setState(() => isImmediateService = true),
              ),
            ),
            12.width,
            Expanded(
              child: _DateToggleButton(
                label: 'Plus tard',
                icon: Icons.calendar_today,
                isSelected: !isImmediateService,
                onTap: () => setState(() => isImmediateService = false),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildCalendarSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Choisir une date et heure',
          style: boldTextStyle(size: 16),
        ),
        12.height,
        // Navigation de semaine en semaine (jusqu'à 12 semaines), et
        // « Autre date » pour choisir dans un calendrier complet.
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            IconButton(
              icon: const Icon(Icons.chevron_left),
              tooltip: 'Semaine précédente',
              onPressed: _weekOffset > 0 ? () => setState(() => _weekOffset--) : null,
            ),
            Expanded(
              child: Text(
                _weekLabel(),
                textAlign: TextAlign.center,
                style: boldTextStyle(),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.chevron_right),
              tooltip: 'Semaine suivante',
              onPressed: _weekOffset < _kMaxWeeks ? () => setState(() => _weekOffset++) : null,
            ),
          ],
        ),
        8.height,
        // Week days header
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: ['Dim', 'Lun', 'Mar', 'Mer', 'Jeu', 'Ven', 'Sam']
              .map((day) => Text(day, style: secondaryTextStyle(size: 13)))
              .toList(),
        ),
        8.height,
        _buildWeekCalendar(),
        4.height,
        Center(
          child: TextButton.icon(
            onPressed: _selectDate,
            icon: const Icon(Icons.calendar_month_rounded, size: 18, color: kMisonGold),
            label: Text('Autre date', style: boldTextStyle(size: 14, color: kMisonGold)),
          ),
        ),
      ],
    );
  }

  /// Premier jour (dimanche) de la semaine affichée.
  DateTime _shownWeekStart() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return today.subtract(Duration(days: today.weekday % 7)).add(Duration(days: 7 * _weekOffset));
  }

  /// « Novembre » ou « Novembre – Décembre » si la semaine change de mois.
  String _weekLabel() {
    final start = _shownWeekStart();
    final end = start.add(const Duration(days: 6));
    String month(DateTime d) => DateFormat('MMMM', 'fr_FR').format(d).capitalizeFirstLetter();
    final year = end.year != DateTime.now().year ? ' ${end.year}' : '';
    return start.month == end.month ? '${month(start)}$year' : '${month(start)} – ${month(end)}$year';
  }

  Widget _buildWeekCalendar() {
    final startOfWeek = _shownWeekStart();
    
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceAround,
      children: List.generate(7, (index) {
        final date = startOfWeek.add(Duration(days: index));
        final isSelected = selectedDate?.day == date.day && 
                          selectedDate?.month == date.month &&
                          selectedDate?.year == date.year;
        final isPast = date.isBefore(DateTime.now().subtract(const Duration(days: 1)));
        
        return GestureDetector(
          onTap: isPast ? null : () {
            setState(() {
              selectedDate = date;
            });
          },
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: isSelected ? kMisonGold : Colors.transparent,
              borderRadius: radius(8),
              boxShadow: isSelected
                  ? [
                      BoxShadow(
                        color: kMisonGold.withValues(alpha: 0.35),
                        blurRadius: 10,
                        spreadRadius: 1,
                        offset: const Offset(0, 4),
                      ),
                    ]
                  : null,
            ),
            child: Center(
              child: Text(
                '${date.day}',
                style: primaryTextStyle(
                  color: isSelected 
                      ? Colors.white 
                      : isPast 
                          ? Colors.grey 
                          : null,
                ),
              ),
            ),
          ),
        );
      }),
    );
  }

  Widget _buildTimeSlots() {
    final timeSlots = ['09:00', '10:00', '11:00', '12:00', '14:00', '15:00', '16:00', '17:00'];
    
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Choisir l\'heure', style: boldTextStyle(size: 16)),
        12.height,
        // Grille de 4 colonnes égales : les créneaux occupent toute la largeur
        LayoutBuilder(builder: (context, constraints) {
          const columns = 4;
          const spacing = 8.0;
          final slotWidth = (constraints.maxWidth - spacing * (columns - 1)) / columns;
          return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: timeSlots.map((slot) {
            final isSelected = selectedTime != null && 
                             '${selectedTime!.hour.toString().padLeft(2, '0')}:${selectedTime!.minute.toString().padLeft(2, '0')}' == slot;
            
            return GestureDetector(
              onTap: () => _selectTime(slot),
              child: Container(
                width: slotWidth,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: boxDecorationDefault(
                  color: isSelected ? kMisonGold : context.cardColor,
                  borderRadius: radius(8),
                  border: Border.all(
                    color: isSelected ? kMisonGold : borderColor,
                  ),
                ),
                child: Text(
                  slot,
                  style: primaryTextStyle(
                    color: isSelected ? Colors.white : null,
                    size: 16,
                  ),
                ),
              ),
            );
          }).toList(),
          );
        }),
      ],
    );
  }

  Widget _buildZoneDropdown() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Zone d\'intervention', style: boldTextStyle(size: 16)),
        8.height,
        Container(
          decoration: BoxDecoration(
            color: context.cardColor,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: borderColor),
          ),
          child: NominatimAddressField(
            controller: zoneCont,
            hintText: 'Rechercher une adresse...',
            // Commandes : suggestions limitées à la région de Dakar (Sénégal).
            countryCodes: const ['sn'],
            bbox: kDakarRegionBbox,
            onPickOnMap: _pickOnMap,
            onSelected: (s) => setState(() {
              _resolvedText = zoneCont.text;
              zoneLat = s.lat;
              zoneLon = s.lon;
              _locatedAccuracy = null; // adresse choisie dans les suggestions
            }),
            // « Ma position » en toutes lettres (plutôt qu'une icône de cible).
            suffixButton: Padding(
              padding: const EdgeInsets.only(right: 4),
              // Le bouton garde son texte (grisé) pendant la recherche : la
              // progression s'affiche sous le champ, pas en cercle ici.
              child: TextButton(
                onPressed: _isLocatingZone ? null : _fillZoneWithCurrentLocation,
                style: TextButton.styleFrom(
                  foregroundColor: kMisonGold,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 36),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  'Ma position',
                  style: boldTextStyle(size: 13, color: _isLocatingZone ? Colors.grey : kMisonGold),
                ),
              ),
            ),
          ),
        ),
        // « Choisir sur la carte » toujours visible, puis les lieux favoris.
        _buildFavoriteChips(),
        if (_locateStep != null)
          Padding(
            padding: const EdgeInsets.only(top: 8, left: 2, right: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    minHeight: 3,
                    color: kMisonGold,
                    backgroundColor: kMisonGold.withValues(alpha: 0.15),
                  ),
                ),
                6.height,
                Row(
                  children: [
                    const Icon(Icons.location_searching_rounded, size: 14, color: kMisonGold),
                    6.width,
                    Text(_locateStep!, style: secondaryTextStyle(size: 13, color: kMisonGold)),
                  ],
                ),
              ],
            ),
          )
        else if (zoneLat != null && zoneLon != null)
          Padding(
            padding: const EdgeInsets.only(top: 6, left: 2),
            child: Row(
              children: [
                Icon(Icons.check_circle_rounded, size: 14, color: Colors.green.shade600),
                6.width,
                Text(
                  _locatedAccuracy != null
                      ? 'Position détectée (à ~${_locatedAccuracy!.round()} m près)'
                      : 'Adresse localisée sur la carte',
                  style: secondaryTextStyle(size: 13, color: Colors.green.shade600),
                ).expand(),
                // Proposé pour chaque nouvelle adresse : la retrouver en un appui.
                if (!_favorites.any((p) => p.isSamePlace(zoneLat!, zoneLon!)))
                  TextButton.icon(
                    onPressed: _addZoneToFavorites,
                    style: TextButton.styleFrom(
                      foregroundColor: kMisonGold,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 30),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: const Icon(Icons.star_outline_rounded, size: 18),
                    label: Text('Favori', style: boldTextStyle(size: 13, color: kMisonGold)),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildDescriptionField() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Description (facultative)', style: boldTextStyle(size: 16)),
        8.height,
        AppTextField(
          controller: descriptionCont,
          textFieldType: TextFieldType.MULTILINE,
          isValidationRequired: false,
          minLines: 3,
          maxLines: 5,
          textInputAction: TextInputAction.done,
          onFieldSubmitted: (_) => FocusScope.of(context).unfocus(),
          decoration: inputDecoration(context).copyWith(
            hintText: 'Description du service',
            fillColor: context.cardColor,
            filled: true,
          ),
        ),
      ],
    );
  }

  Widget _buildPromiseSection() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: boxDecorationDefault(
        color: context.cardColor,
        borderRadius: radius(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Notre promesse client', style: boldTextStyle(size: 16)),
          12.height,
          _PromiseItem(icon: Icons.person_search_rounded, text: 'Trouvez un ouvrier pour seulement 100 FCFA'),
          _PromiseItem(icon: Icons.check_circle, text: 'Annulation possible à tout moment avant le rendez-vous'),
          _PromiseItem(icon: Icons.access_time, text: 'Disponible 24h/24'),
          _PromiseItem(icon: Icons.security, text: 'Garanti par MISON Service et payer en toute sécurité'),
          _PromiseItem(icon: Icons.lock, text: 'Un paiement sûr et sécurisé'),
        ],
      ),
    );
  }

}

/// Toggle button for date selection (Tout de suite / Plus tard)
class _DateToggleButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool isSelected;
  final VoidCallback onTap;

  const _DateToggleButton({
    required this.label,
    required this.icon,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
        decoration: boxDecorationDefault(
          color: isSelected ? kMisonGold : context.cardColor,
          borderRadius: radius(8),
          border: Border.all(
            color: isSelected ? kMisonGold : borderColor,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 18,
              color: isSelected ? Colors.white : kMisonGold,
            ),
            8.width,
            Text(
              label,
              style: primaryTextStyle(
                color: isSelected ? Colors.white : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Promise item
class _PromiseItem extends StatelessWidget {
  final IconData icon;
  final String text;

  const _PromiseItem({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: kMisonGold, size: 16),
          8.width,
          Expanded(
            child: Text(text, style: secondaryTextStyle(size: 14)),
          ),
        ],
      ),
    );
  }
}

