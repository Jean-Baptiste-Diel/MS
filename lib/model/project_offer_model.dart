/// Offre de chantier reçue par l'ouvrier (projet déposé sur le site, un
/// métier) : GET /api/project-offers.
class ProjectOffer {
  final String id;

  /// open (à accepter), accepted, full (complet), declined, removed,
  /// cancelled, done.
  final String state;
  final String trade;
  final int? places;
  final int placesLeft;
  final bool addedByTeam;

  /// A eu la place (missions et historique de « Mes commandes »).
  final bool hadPlace;

  /// Place obtenue, chantier pas commencé : « Se désister » possible.
  final bool canWithdraw;
  final double? distanceKm;

  /// Prix par jour du métier, fixé par l'équipe MISON (F CFA).
  final int? dailyRate;

  /// Adresse et position visibles : place obtenue, et 24 h avant le début
  /// (ou plus tôt si l'équipe les a données).
  final bool locationAvailable;
  final DateTime? locationAvailableAt;
  final ProjectOfferProject project;

  ProjectOffer({
    required this.id,
    required this.state,
    required this.trade,
    this.places,
    this.placesLeft = 0,
    this.addedByTeam = false,
    this.hadPlace = false,
    this.canWithdraw = false,
    this.distanceKm,
    this.dailyRate,
    this.locationAvailable = false,
    this.locationAvailableAt,
    required this.project,
  });

  bool get isOpen => state == 'open';
  bool get isMine => state == 'accepted' || state == 'in_progress' || state == 'done';

  /// Place obtenue, chantier à venir ou en cours (missions de l'ouvrier).
  bool get isActive => state == 'accepted' || state == 'in_progress';

  String get stateLabel {
    switch (state) {
      case 'open':
        return 'Nouvelle offre';
      case 'accepted':
        return addedByTeam ? "Ajouté par l'équipe" : 'Place obtenue';
      case 'in_progress':
        return 'Chantier en cours';
      case 'done':
        return 'Chantier terminé';
      case 'declined':
        return 'Refusée';
      case 'withdrawn':
        return 'Désisté';
      case 'removed':
        return 'Retiré par l\'équipe';
      case 'cancelled':
        return 'Chantier annulé';
      default:
        return 'Complet';
    }
  }

  factory ProjectOffer.fromJson(Map<String, dynamic> json) {
    num? n(dynamic v) => v is num ? v : num.tryParse(v?.toString() ?? '');
    return ProjectOffer(
      id: json['id']?.toString() ?? '',
      state: json['state']?.toString() ?? 'full',
      trade: json['trade']?.toString() ?? '',
      places: n(json['places'])?.toInt(),
      placesLeft: n(json['places_left'])?.toInt() ?? 0,
      addedByTeam: json['added_by_team'] == true,
      hadPlace: json['had_place'] == true,
      canWithdraw: json['can_withdraw'] == true,
      distanceKm: n(json['distance_km'])?.toDouble(),
      dailyRate: n(json['daily_rate'])?.toInt(),
      locationAvailable: json['location_available'] == true,
      locationAvailableAt: DateTime.tryParse(json['location_available_at']?.toString() ?? '')?.toLocal(),
      project: ProjectOfferProject.fromJson(Map<String, dynamic>.from(json['project'] ?? {})),
    );
  }
}

class ProjectOfferProject {
  final String id;
  final String title;
  final String projectType;
  final String description;
  final DateTime? start;
  final String duration;
  final List<String> workDays;
  final String zone;

  /// Notes : une fois la place obtenue. Adresse exacte et position : en
  /// plus, 24 h avant le début.
  final String address;
  final double? latitude;
  final double? longitude;
  final String notes;

  ProjectOfferProject({
    required this.id,
    required this.title,
    this.projectType = '',
    this.description = '',
    this.start,
    this.duration = '',
    this.workDays = const [],
    this.zone = '',
    this.address = '',
    this.latitude,
    this.longitude,
    this.notes = '',
  });

  factory ProjectOfferProject.fromJson(Map<String, dynamic> json) {
    double? d(dynamic v) => v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '');
    return ProjectOfferProject(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? 'Chantier',
      projectType: json['project_type']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      start: DateTime.tryParse(json['start']?.toString() ?? '')?.toLocal(),
      duration: json['duration']?.toString() ?? '',
      workDays: (json['work_days'] as List? ?? []).map((e) => e.toString()).toList(),
      zone: json['zone']?.toString() ?? '',
      address: json['address']?.toString() ?? '',
      latitude: d(json['latitude']),
      longitude: d(json['longitude']),
      notes: json['notes']?.toString() ?? '',
    );
  }
}
