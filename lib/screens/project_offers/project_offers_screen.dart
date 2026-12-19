import 'dart:async';

import 'package:booking_system_flutter/component/mison_account_sheets.dart';
import 'package:booking_system_flutter/component/mison_app_bar.dart';
import 'package:booking_system_flutter/model/project_offer_model.dart';
import 'package:booking_system_flutter/network/rest_apis.dart';
import 'package:booking_system_flutter/screens/map/mison_artisan_navigation_screen.dart';
import 'package:booking_system_flutter/utils/colors.dart';
import 'package:booking_system_flutter/utils/constant.dart';
import 'package:booking_system_flutter/utils/order_events.dart';
import 'package:booking_system_flutter/utils/top_toast.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:nb_utils/nb_utils.dart';

const Color _gold = Color(0xFFC49716);
const Color _headerDark = Color(0xFF3A3A3A);

const Map<String, String> _days = {
  'lun': 'Lun', 'mar': 'Mar', 'mer': 'Mer', 'jeu': 'Jeu', 'ven': 'Ven', 'sam': 'Sam', 'dim': 'Dim',
};

/// « Chantiers » : offres des projets déposés sur le site, envoyées par
/// l'équipe MISON aux ouvriers proches (certifiés, puis identifiés). Les
/// places partent aux premiers qui acceptent ; un métier complet affiche
/// « Complet ».
class ProjectOffersScreen extends StatefulWidget {
  /// Offre à mettre en avant (notification touchée).
  final String? offerId;

  const ProjectOffersScreen({super.key, this.offerId});

  /// Déjà affiché : pas de deuxième écran empilé.
  static bool isOpen = false;

  static void open(NavigatorState? navigator, {String? offerId}) {
    if (navigator == null) return;
    if (isOpen) {
      LiveStream().emit(LIVESTREAM_PROJECT_OFFERS_REFRESH, offerId ?? '');
      return;
    }
    navigator.push(MaterialPageRoute(builder: (_) => ProjectOffersScreen(offerId: offerId)));
  }

  @override
  State<ProjectOffersScreen> createState() => _ProjectOffersScreenState();
}

class _ProjectOffersScreenState extends State<ProjectOffersScreen> {
  List<ProjectOffer>? _offers;
  String? _error;
  bool _openedFromPush = false;

  @override
  void initState() {
    super.initState();
    ProjectOffersScreen.isOpen = true;
    _load();
    LiveStream().on(LIVESTREAM_PROJECT_OFFERS_REFRESH, (_) => _load());
  }

  @override
  void dispose() {
    ProjectOffersScreen.isOpen = false;
    LiveStream().dispose(LIVESTREAM_PROJECT_OFFERS_REFRESH);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final offers = await getProjectOffers();
      if (!mounted) return;
      setState(() {
        _offers = offers;
        _error = null;
      });
      // Notification touchée : la page du chantier s'ouvre directement.
      final id = widget.offerId;
      if (!_openedFromPush && id != null && id.isNotEmpty) {
        _openedFromPush = true;
        final offer = offers.where((o) => o.id == id).firstOrNull;
        if (offer != null) WidgetsBinding.instance.addPostFrameCallback((_) => _openDetail(offer));
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  /// Page du chantier (détail, Accepter / Refuser), puis liste rechargée.
  Future<void> _openDetail(ProjectOffer offer) async {
    await ProjectOfferDetailScreen(offer: offer).launch(context);
    await _load();
  }

  Widget _card(ProjectOffer o) {
    Widget? bottom;
    if (o.isOpen) {
      bottom = _goldButton('Voir', () => _openDetail(o));
    } else if (o.isMine && o.project.latitude != null && o.project.longitude != null) {
      bottom = _goldButton('Itinéraire vers le chantier',
          () => openChantierItinerary(context, o),
          icon: Icons.navigation_rounded);
    }
    return GestureDetector(
      onTap: () => _openDetail(o),
      child: _offerCard(context, o, highlighted: widget.offerId == o.id, bottom: bottom),
    );
  }

  @override
  Widget build(BuildContext context) {
    final offers = _offers;
    final open = offers?.where((o) => o.isOpen).toList() ?? [];
    final mine = offers?.where((o) => o.isMine).toList() ?? [];
    final others = offers?.where((o) => !o.isOpen && !o.isMine).toList() ?? [];
    return Scaffold(
      appBar: const MisonAppBar(title: 'Chantiers'),
      body: RefreshIndicator(
        onRefresh: _load,
        child: offers == null
            ? ListView(children: [
                SizedBox(
                  height: 300,
                  child: Center(
                    child: _error != null
                        ? Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(_error!, textAlign: TextAlign.center, style: secondaryTextStyle()),
                          )
                        : const CircularProgressIndicator(color: _gold),
                  ),
                ),
              ])
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                children: [
                  if (offers.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 80),
                      child: Column(children: [
                        const Icon(Icons.construction_rounded, size: 48, color: Colors.grey),
                        12.height,
                        Text('Aucun chantier pour le moment', style: boldTextStyle()),
                        6.height,
                        Text(
                          'Quand un client cherche des ouvriers de votre métier près de chez vous, '
                          "l'offre apparaît ici. Les places partent aux premiers.",
                          textAlign: TextAlign.center,
                          style: secondaryTextStyle(),
                        ),
                      ]),
                    ),
                  if (open.isNotEmpty) ...[
                    _title('À accepter'),
                    ...open.map(_card),
                  ],
                  if (mine.isNotEmpty) ...[
                    _title('Mes chantiers'),
                    ...mine.map(_card),
                  ],
                  if (others.isNotEmpty) ...[
                    _title('Plus disponibles'),
                    ...others.map(_card),
                  ],
                ],
              ),
      ),
    );
  }

  Widget _title(String text) => Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 10),
        child: Text(text.toUpperCase(), style: boldTextStyle(size: 12, color: Colors.grey, letterSpacing: 0.8)),
      );
}

/// Accueil de l'ouvrier : encart « Chantiers » (offres à accepter, chantiers
/// obtenus), seulement s'il en a. Se recharge avec l'accueil.
class ProjectOffersBanner extends StatefulWidget {
  const ProjectOffersBanner({super.key});

  @override
  State<ProjectOffersBanner> createState() => _ProjectOffersBannerState();
}

class _ProjectOffersBannerState extends State<ProjectOffersBanner> {
  List<ProjectOffer> _offers = [];
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = OrderEvents.stream.listen((_) => _load());
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final offers = await getProjectOffers();
      if (mounted) setState(() => _offers = offers);
    } catch (_) {
      // Serveur sans offres de chantier ou hors ligne : pas d'encart.
    }
  }

  Future<void> _view(ProjectOffer offer) async {
    await ProjectOfferDetailScreen(offer: offer).launch(context);
    _load();
  }

  Future<void> _openList() async {
    await const ProjectOffersScreen().launch(context);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final open = _offers.where((o) => o.isOpen).toList();
    // Chantiers obtenus (à venir ou en cours) : sur l'accueil comme des commandes.
    final active = _offers.where((o) => o.isActive).toList()
      ..sort((a, b) => (a.state == 'in_progress' ? 0 : 1).compareTo(b.state == 'in_progress' ? 0 : 1));
    if (open.isEmpty && active.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (active.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 10),
            child: Text(
              active.any((o) => o.state == 'in_progress') ? 'Chantier en cours' : 'Mes chantiers',
              style: boldTextStyle(size: 18),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Container(
              decoration: BoxDecoration(
                color: context.cardColor,
                borderRadius: BorderRadius.circular(16),
                boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10, offset: const Offset(0, 4))],
              ),
              child: Column(children: [
                for (var i = 0; i < active.length; i++) ...[
                  if (i > 0) Divider(height: 1, indent: 14, endIndent: 14, color: context.dividerColor),
                  _ChantierTile(offer: active[i], onTap: () => _view(active[i])),
                ],
              ]),
            ),
          ),
        ],
        // Offre la plus récente : même carte que « Nouvelle commande ».
        if (open.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: _NewProjectCard(offer: open.first, onView: () => _view(open.first)),
          ),
        if (open.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: TextButton.icon(
              onPressed: _openList,
              icon: const Icon(Icons.construction_rounded, size: 16, color: _gold),
              label: Text(
                '${open.length - 1} autre${open.length > 2 ? 's' : ''} offre${open.length > 2 ? 's' : ''} de chantier',
                style: boldTextStyle(size: 14, color: _gold),
              ),
            ),
          ),
      ],
    );
  }
}

/// Offre de chantier sur l'accueil : même carte que « Nouvelle commande »
/// (titre doré, référence, métier, date), avec Refuser et Voir (la page du
/// chantier a le bouton Accepter).
class _NewProjectCard extends StatelessWidget {
  final ProjectOffer offer;
  final VoidCallback onView;

  const _NewProjectCard({required this.offer, required this.onView});

  @override
  Widget build(BuildContext context) {
    final p = offer.project;
    final ref = p.id.length >= 8 ? p.id.substring(0, 8).toUpperCase() : p.id;
    final slot = p.start != null ? DateFormat("EEE d MMM 'à' HH:mm", 'fr_FR').format(p.start!) : '';
    final where = [
      if (p.zone.isNotEmpty) p.zone,
      if (offer.distanceKm != null) 'à ${offer.distanceKm!.toStringAsFixed(1)} km',
    ].join(' · ');
    return GestureDetector(
      onTap: onView,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: _gold, width: 1.5),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10, offset: const Offset(0, 4))],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text('NOUVEAU CHANTIER', style: boldTextStyle(size: 12, color: _gold, letterSpacing: 0.8))),
                Text('#$ref', style: secondaryTextStyle(size: 12)),
              ],
            ),
            10.height,
            Text(offer.trade, style: boldTextStyle(size: 18), maxLines: 1, overflow: TextOverflow.ellipsis),
            6.height,
            if (slot.isNotEmpty)
              Row(children: [
                const Icon(Icons.schedule, size: 15, color: Colors.grey),
                6.width,
                Expanded(child: Text(slot, style: secondaryTextStyle(size: 13))),
              ]),
            if (where.isNotEmpty) ...[
              4.height,
              Row(children: [
                const Icon(Icons.location_on_outlined, size: 15, color: Colors.grey),
                6.width,
                Expanded(child: Text(where, style: secondaryTextStyle(size: 13))),
              ]),
            ],
            16.height,
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: onView,
                style: ElevatedButton.styleFrom(
                  backgroundColor: _gold,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: Text('Voir', style: boldTextStyle(color: Colors.white)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Mêmes couleurs de statut que les commandes (utils/colors.dart).
Color _offerStateColor(ProjectOffer o) {
  switch (o.state) {
    case 'open':
      return _gold;
    case 'accepted':
      return accept;
    case 'in_progress':
      return in_progress;
    case 'done':
      return completed;
    case 'declined':
      return rejected;
    case 'removed':
    case 'cancelled':
      return cancelled;
    default:
      return defaultStatus;
  }
}

/// Carte au même style que les commandes de l'ouvrier : en-tête doré
/// (chantier + statut), métier et date, lieu, distance, puis [bottom]
/// (« Voir » dans la liste, Accepter / Refuser sur la page du chantier).
Widget _offerCard(BuildContext context, ProjectOffer o, {bool highlighted = false, bool full = false, Widget? bottom}) {
  final p = o.project;
  final color = _offerStateColor(o);
  final date = p.start != null ? DateFormat('dd MMM yyyy', 'fr_FR').format(p.start!) : '';
  final time = p.start != null ? DateFormat('HH:mm').format(p.start!) : '';
  final days = p.workDays.map((d) => _days[d] ?? d).join(', ');
  final place = o.isMine && p.address.isNotEmpty ? p.address : p.zone;
  final dim = !o.isOpen && !o.isMine;
  return Opacity(
    opacity: dim ? 0.6 : 1,
    child: Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: context.cardColor,
        borderRadius: BorderRadius.circular(20),
        border: highlighted ? Border.all(color: _gold, width: 1.5) : null,
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.07), blurRadius: 14, offset: const Offset(0, 4)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // En-tête : chantier et statut
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            decoration: BoxDecoration(
              color: _gold.withValues(alpha: 0.06),
              borderRadius: const BorderRadius.only(topLeft: Radius.circular(20), topRight: Radius.circular(20)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (o.isOpen) ...[
                  Text('Chantier proposé :', style: secondaryTextStyle(size: 13)),
                  3.height,
                ],
                // Nom du chantier et, en face, le statut (texte coloré, sans fond).
                Row(
                  children: [
                    const Icon(Icons.home_work_rounded, size: 16, color: _headerDark),
                    6.width,
                    Expanded(
                      child: Text(p.projectType.isNotEmpty ? p.projectType : 'Chantier', style: boldTextStyle(size: 16, color: _headerDark), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                    8.width,
                    Text(o.stateLabel, style: boldTextStyle(size: 14, color: color), maxLines: 1),
                  ],
                ),
              ],
            ),
          ),

          // Métier + date / heure + lieu
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: _gold.withValues(alpha: 0.1)),
                  child: const Icon(Icons.construction_rounded, color: _gold, size: 22),
                ),
                12.width,
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(o.trade, style: boldTextStyle(size: 16), maxLines: 2, overflow: TextOverflow.ellipsis),
                      if (p.projectType.isNotEmpty) ...[
                        2.height,
                        Text(p.projectType, style: secondaryTextStyle(size: 13)),
                      ],
                      if (date.isNotEmpty) ...[
                        6.height,
                        Row(children: [
                          const Icon(Icons.calendar_today_outlined, size: 12, color: Colors.grey),
                          4.width,
                          Text(date, style: secondaryTextStyle(size: 14)),
                          12.width,
                          const Icon(Icons.access_time, size: 12, color: Colors.grey),
                          4.width,
                          Text(time, style: secondaryTextStyle(size: 14)),
                        ]),
                      ],
                      if (place.isNotEmpty) ...[
                        4.height,
                        Row(children: [
                          const Icon(Icons.location_on_outlined, size: 12, color: Colors.grey),
                          4.width,
                          Expanded(
                            child: Text(place, style: secondaryTextStyle(size: 14), maxLines: o.isMine ? 2 : 1, overflow: TextOverflow.ellipsis),
                          ),
                        ]),
                      ],
                      if (p.duration.isNotEmpty || days.isNotEmpty) ...[
                        4.height,
                        Row(children: [
                          const Icon(Icons.schedule_rounded, size: 12, color: Colors.grey),
                          4.width,
                          Expanded(
                            child: Text(
                              [if (p.duration.isNotEmpty) p.duration, if (days.isNotEmpty) days].join(' · '),
                              style: secondaryTextStyle(size: 14),
                            ),
                          ),
                        ]),
                      ],
                      if (o.dailyRate != null && o.dailyRate! > 0) ...[
                        4.height,
                        Row(children: [
                          const Icon(Icons.payments_outlined, size: 12, color: Colors.grey),
                          4.width,
                          Text('${NumberFormat.decimalPattern('fr_FR').format(o.dailyRate)} F CFA / jour',
                              style: boldTextStyle(size: 14)),
                        ]),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Distance (offre à accepter, comme pour une commande à traiter)
          if (o.distanceKm != null && (o.isOpen || o.isActive))
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: _gold.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: _gold.withValues(alpha: 0.25)),
                ),
                child: Row(children: [
                  const Icon(Icons.near_me_rounded, size: 14, color: _gold),
                  6.width,
                  Text(
                    'Chantier à ${o.distanceKm! < 1 ? '${(o.distanceKm! * 1000).round()} m' : '${o.distanceKm!.toStringAsFixed(1)} km'} de vous',
                    style: boldTextStyle(size: 14, color: _gold),
                  ),
                ]),
              ),
            ),

          // Place obtenue : le lieu exact arrive 24 h avant le début.
          if (o.isActive && !o.locationAvailable && o.locationAvailableAt != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.grey.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Icon(Icons.lock_clock_rounded, size: 16, color: Colors.grey),
                  8.width,
                  Expanded(
                    child: Text(
                      "L'adresse exacte et l'itinéraire seront disponibles le "
                      "${DateFormat("EEEE d MMMM 'à' HH:mm", 'fr_FR').format(o.locationAvailableAt!)}, "
                      '24 h avant le début. Vous serez prévenu.',
                      style: secondaryTextStyle(size: 13),
                    ),
                  ),
                ]),
              ),
            ),

          if (p.description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Text(p.description, style: primaryTextStyle(size: 13), maxLines: full ? null : 3, overflow: TextOverflow.ellipsis),
            ),

          if (full && o.isMine && p.notes.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: _gold.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(10)),
                child: Text('Notes du client : ${p.notes}', style: primaryTextStyle(size: 13)),
              ),
            ),

          if (bottom != null)
            Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 16), child: bottom)
          else
            16.height,
        ],
      ),
    ),
  );
}

Widget _goldButton(String label, VoidCallback? onTap, {IconData? icon, bool busy = false}) => AppButton(
      width: double.infinity,
      color: _gold,
      padding: const EdgeInsets.symmetric(vertical: 13),
      shapeBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      onTap: onTap,
      child: busy
          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
          : Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) ...[Icon(icon, size: 18, color: Colors.white), 8.width],
              Text(label, style: boldTextStyle(color: Colors.white, size: 14)),
            ]),
    );

/// Page d'un chantier : tous les détails, puis Accepter / Refuser (offre
/// ouverte) ou l'itinéraire (place obtenue).
class ProjectOfferDetailScreen extends StatefulWidget {
  final ProjectOffer offer;

  const ProjectOfferDetailScreen({super.key, required this.offer});

  @override
  State<ProjectOfferDetailScreen> createState() => _ProjectOfferDetailScreenState();
}

class _ProjectOfferDetailScreenState extends State<ProjectOfferDetailScreen> {
  late ProjectOffer _offer = widget.offer;
  bool _busy = false;

  /// Désistement : la place redevient disponible pour les autres ouvriers.
  Future<void> _withdraw() async {
    final ok = await showMisonConfirmSheet(
      context,
      title: 'Se désister du chantier',
      subtitle: 'Votre place sur ce chantier sera libérée.',
      icon: Icons.event_busy_rounded,
      confirmLabel: 'Oui, me désister',
      danger: true,
    );
    if (!ok) return;
    setState(() => _busy = true);
    try {
      await withdrawProjectOffer(_offer.id);
      TopToast.show(message: 'Désistement enregistré : la place est libérée.', type: TopToastType.success);
      LiveStream().emit(LIVESTREAM_ARTISAN_HOME_REFRESH, true);
      LiveStream().emit(LIVESTREAM_ARTISAN_ORDERS_REFRESH, true);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      TopToast.show(message: e.toString(), type: TopToastType.error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final o = _offer;
    Widget? bottom;
    if (o.isMine) {
      bottom = Column(mainAxisSize: MainAxisSize.min, children: [
        if (o.project.latitude != null && o.project.longitude != null)
          _goldButton('Itinéraire vers le chantier', () => openChantierItinerary(context, o), icon: Icons.navigation_rounded),
        if (o.canWithdraw) ...[
          8.height,
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              foregroundColor: rejected,
              side: BorderSide(color: rejected.withValues(alpha: 0.5)),
              minimumSize: const Size(double.infinity, 44),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: _busy ? null : _withdraw,
            child: Text('Se désister', style: boldTextStyle(color: rejected, size: 14)),
          ),
        ],
      ]);
    }
    return Scaffold(
      appBar: const MisonAppBar(title: 'Chantier'),
      // Même présentation qu'une commande, en lecture seule : le prix par
      // jour est fixé par MISON, l'ouvrier ne le propose pas.
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          _ProjectHeroCard(offer: o),
          16.height,
          _projectInfoCard(o),
          if (o.isActive && !o.locationAvailable && o.locationAvailableAt != null) ...[
            12.height,
            _note(
              Icons.lock_clock_rounded,
              "L'adresse exacte et l'itinéraire seront disponibles le "
              "${DateFormat("EEEE d MMMM 'à' HH:mm", 'fr_FR').format(o.locationAvailableAt!)}, "
              '24 h avant le début. Vous serez prévenu.',
            ),
          ],
          if (o.project.description.isNotEmpty) ...[
            16.height,
            _PInfoCard(children: [
              _PInfoRow(icon: Icons.notes_rounded, label: 'Description', value: o.project.description, maxLines: null),
            ]),
          ],
          if (o.isMine && o.project.notes.isNotEmpty) ...[
            16.height,
            _PInfoCard(children: [
              _PInfoRow(icon: Icons.sticky_note_2_outlined, label: 'Notes du client', value: o.project.notes, maxLines: null),
            ]),
          ],
        ],
      ),
      bottomNavigationBar: bottom == null
          ? null
          : SafeArea(
              child: Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 12), child: bottom),
            ),
    );
  }

  Widget _projectInfoCard(ProjectOffer o) {
    final p = o.project;
    final days = p.workDays.map((d) => _days[d] ?? d).join(', ');
    final rows = <Widget>[
      if (p.start != null) ...[
        _PInfoRow(icon: Icons.calendar_today_rounded, label: 'Début', value: DateFormat('EEEE d MMMM yyyy', 'fr_FR').format(p.start!)),
        _PInfoRow(icon: Icons.access_time_rounded, label: 'Heure', value: DateFormat('HH:mm').format(p.start!)),
      ],
      if (p.duration.isNotEmpty) _PInfoRow(icon: Icons.timelapse_rounded, label: 'Durée', value: p.duration),
      if (days.isNotEmpty) _PInfoRow(icon: Icons.event_repeat_rounded, label: 'Jours de travail', value: days),
      if (o.dailyRate != null && o.dailyRate! > 0)
        _PInfoRow(
          icon: Icons.payments_outlined,
          label: 'Prix par jour (fixé par MISON)',
          value: '${NumberFormat.decimalPattern('fr_FR').format(o.dailyRate)} F CFA',
        ),
      if (o.distanceKm != null && (o.isOpen || o.isActive))
        _PInfoRow(
          icon: Icons.social_distance_rounded,
          label: 'Distance',
          value: o.distanceKm! < 1 ? '${(o.distanceKm! * 1000).round()} m' : '${o.distanceKm!.toStringAsFixed(1)} km',
        ),
    ];
    final children = <Widget>[];
    for (var i = 0; i < rows.length; i++) {
      if (i > 0) children.add(const Divider(height: 1));
      children.add(rows[i]);
    }
    return _PInfoCard(children: children);
  }

  Widget _note(IconData icon, String text) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.grey.withValues(alpha: 0.3)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 16, color: Colors.grey),
          8.width,
          Expanded(child: Text(text, style: secondaryTextStyle(size: 13))),
        ]),
      );
}

/// En-tête du chantier, comme celui d'une commande : statut (texte coloré,
/// sans fond), nom du chantier, métier et lieu.
class _ProjectHeroCard extends StatelessWidget {
  final ProjectOffer offer;

  const _ProjectHeroCard({required this.offer});

  @override
  Widget build(BuildContext context) {
    final o = offer;
    final p = o.project;
    final color = _offerStateColor(o);
    final place = o.isMine && p.address.isNotEmpty ? p.address : p.zone;
    return Container(
      decoration: BoxDecoration(
        color: context.cardColor,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.07), blurRadius: 16, offset: const Offset(0, 4))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Row(children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
              8.width,
              Text(o.stateLabel, style: boldTextStyle(size: 15, color: color)),
            ]),
          ),
          const Divider(height: 20),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.home_work_rounded, size: 40, color: _gold),
                16.width,
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(p.projectType.isNotEmpty ? 'Chantier · ${p.projectType}' : 'Chantier', style: secondaryTextStyle(size: 12)),
                      2.height,
                      Text(o.trade, style: boldTextStyle(size: 20), maxLines: 2, overflow: TextOverflow.ellipsis),
                      if (place.isNotEmpty) ...[
                        6.height,
                        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          const Icon(Icons.location_on_outlined, size: 14, color: Colors.grey),
                          4.width,
                          Expanded(child: Text(place, style: secondaryTextStyle(size: 14), maxLines: 2, overflow: TextOverflow.ellipsis)),
                        ]),
                      ],
                    ],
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

class _PInfoCard extends StatelessWidget {
  final List<Widget> children;

  const _PInfoCard({required this.children});

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10, offset: const Offset(0, 3))],
        ),
        child: Column(children: children),
      );
}

/// Ligne d'information (icône dorée sans fond, libellé, valeur), comme sur
/// la fiche d'une commande.
class _PInfoRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final int? maxLines;

  const _PInfoRow({required this.icon, required this.label, required this.value, this.maxLines = 2});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 13),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 28, child: Icon(icon, color: _gold, size: 20)),
            12.width,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: secondaryTextStyle(size: 14)),
                  4.height,
                  Text(value, style: boldTextStyle(size: 16), maxLines: maxLines, overflow: maxLines == null ? null : TextOverflow.ellipsis),
                ],
              ),
            ),
          ],
        ),
      );
}


/// Itinéraire vers le chantier dans l'app (même navigation que pour une
/// commande, sans suivi de commande).
void openChantierItinerary(BuildContext context, ProjectOffer o) {
  final p = o.project;
  if (p.latitude == null || p.longitude == null) return;
  MisonArtisanNavigationScreen(
    serviceAddress: p.address,
    destLat: p.latitude!,
    destLng: p.longitude!,
    orderId: '',
  ).launch(context);
}


/// « Mes commandes » : chantiers de l'ouvrier, en tête de l'onglet
/// Missions (place obtenue) ou Historique (terminé, annulé, désisté…).
class ChantiersSection extends StatefulWidget {
  final bool history;

  /// Affiché à la place s'il n'y a aucun chantier (ex. « Aucune commande »
  /// quand l'onglet n'a pas non plus de commande).
  final Widget? whenEmpty;

  const ChantiersSection({super.key, this.history = false, this.whenEmpty});

  @override
  State<ChantiersSection> createState() => _ChantiersSectionState();
}

class _ChantiersSectionState extends State<ChantiersSection> {
  List<ProjectOffer> _offers = [];
  bool _loaded = false;
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = OrderEvents.stream.listen((_) => _load());
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final offers = await getProjectOffers();
      if (mounted) setState(() => _offers = offers);
    } catch (_) {
      // Serveur sans chantiers ou hors ligne : rien à afficher.
    } finally {
      if (mounted && !_loaded) setState(() => _loaded = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = _offers
        // Missions : offres à voir (en attente de réponse) et chantiers
        // obtenus ; historique : ceux où il a eu une place, terminés ou non.
        .where((o) => widget.history
            ? o.hadPlace && !o.isActive
            : o.isOpen || (o.hadPlace && o.isActive))
        .toList();
    if (list.isEmpty) return _loaded ? (widget.whenEmpty ?? const SizedBox.shrink()) : const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text('CHANTIERS', style: boldTextStyle(size: 12, color: Colors.grey, letterSpacing: 0.8)),
        ),
        for (final o in list)
          GestureDetector(
            onTap: () async {
              await ProjectOfferDetailScreen(offer: o).launch(context);
              _load();
            },
            child: _offerCard(context, o, bottom: o.isOpen
                ? _goldButton('Voir', () async {
                    await ProjectOfferDetailScreen(offer: o).launch(context);
                    _load();
                  })
                : o.isActive && o.project.latitude != null
                    ? _goldButton('Itinéraire vers le chantier', () => openChantierItinerary(context, o), icon: Icons.navigation_rounded)
                    : null),
          ),
        if (!widget.history) 4.height,
      ],
    );
  }
}

/// Chantier obtenu sur l'accueil, comme une ligne de commande : métier,
/// chantier et date, puis le statut (point de couleur + libellé court).
class _ChantierTile extends StatelessWidget {
  final ProjectOffer offer;
  final VoidCallback onTap;

  const _ChantierTile({required this.offer, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = offer.project;
    final color = _offerStateColor(offer);
    final date = p.start != null ? DateFormat('dd MMM yyyy', 'fr_FR').format(p.start!) : '';
    final label = offer.state == 'in_progress' ? 'En cours' : 'À venir';
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), color: _gold.withValues(alpha: 0.1)),
              child: const Icon(Icons.construction_rounded, color: _gold, size: 20),
            ),
            12.width,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(offer.trade, style: boldTextStyle(size: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
                  3.height,
                  Text(
                    [p.projectType, date].where((t) => t.isNotEmpty).join(' · '),
                    style: secondaryTextStyle(size: 13),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            8.width,
            Row(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
              5.width,
              Text(label, style: boldTextStyle(size: 12, color: color)),
            ]),
            4.width,
            const Icon(Icons.chevron_right_rounded, color: Colors.grey, size: 20),
          ],
        ),
      ),
    );
  }
}
