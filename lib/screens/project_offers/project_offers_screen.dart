import 'dart:async';

import 'package:booking_system_flutter/component/mison_account_sheets.dart';
import 'package:booking_system_flutter/component/mison_app_bar.dart';
import 'package:booking_system_flutter/model/project_offer_model.dart';
import 'package:booking_system_flutter/network/rest_apis.dart';
import 'package:booking_system_flutter/utils/colors.dart';
import 'package:booking_system_flutter/utils/common.dart';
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
          () => launchMapFromLatLng(latitude: o.project.latitude!, longitude: o.project.longitude!),
          icon: Icons.directions_rounded);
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
  void didUpdateWidget(covariant ProjectOffersBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    _load();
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

  @override
  Widget build(BuildContext context) {
    final open = _offers.where((o) => o.isOpen).length;
    final mine = _offers.where((o) => o.state == 'accepted').length;
    if (open == 0 && mine == 0) return const SizedBox.shrink();
    final parts = [
      if (open > 0) '$open offre${open > 1 ? 's' : ''} à accepter',
      if (mine > 0) '$mine chantier${mine > 1 ? 's' : ''} obtenu${mine > 1 ? 's' : ''}',
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: GestureDetector(
        onTap: () async {
          await const ProjectOffersScreen().launch(context);
          _load();
        },
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: open > 0 ? _gold.withValues(alpha: 0.10) : context.cardColor,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: open > 0 ? _gold : context.dividerColor),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: _gold.withValues(alpha: 0.15), shape: BoxShape.circle),
                child: const Icon(Icons.construction_rounded, color: _gold, size: 22),
              ),
              12.width,
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Chantiers', style: boldTextStyle()),
                    2.height,
                    Text(parts.join(' · '), style: secondaryTextStyle(size: 13)),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: Colors.grey),
            ],
          ),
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
                Row(
                  children: [
                    const Icon(Icons.apartment_rounded, size: 16, color: _headerDark),
                    6.width,
                    Expanded(
                      child: Text(p.title, style: boldTextStyle(size: 16, color: _headerDark), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ],
                ),
                6.height,
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(color: color.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(20)),
                  child: Text(o.stateLabel, style: boldTextStyle(size: 14, color: color), maxLines: 1, overflow: TextOverflow.ellipsis),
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
                          const Icon(Icons.timelapse_rounded, size: 12, color: Colors.grey),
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
          if (o.distanceKm != null && (o.isOpen || o.state == 'accepted'))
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
          if (o.state == 'accepted' && !o.locationAvailable && o.locationAvailableAt != null)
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
                  const Icon(Icons.lock_clock_outlined, size: 16, color: Colors.grey),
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

  Future<void> _answer(bool accept) async {
    final ok = await showMisonConfirmSheet(
      context,
      title: accept ? 'Accepter ce chantier' : 'Refuser ce chantier',
      subtitle: accept
          ? 'Vous vous engagez à être présent sur le chantier « ${_offer.project.title} » comme ${_offer.trade}.'
          : "L'offre sera retirée de votre liste.",
      icon: accept ? Icons.construction_rounded : Icons.event_busy_rounded,
      confirmLabel: accept ? "Oui, j'accepte" : 'Oui, refuser',
      danger: !accept,
    );
    if (!ok) return;
    setState(() => _busy = true);
    try {
      final updated = await answerProjectOffer(_offer.id, accept: accept);
      TopToast.show(
        message: accept ? 'Place obtenue : vous êtes sur ce chantier.' : 'Offre refusée',
        type: TopToastType.success,
      );
      LiveStream().emit(LIVESTREAM_ARTISAN_HOME_REFRESH, true);
      if (!mounted) return;
      if (accept) {
        // Adresse exacte, notes du client et itinéraire maintenant visibles.
        setState(() => _offer = updated);
      } else {
        Navigator.of(context).pop();
      }
    } catch (e) {
      TopToast.show(message: e.toString(), type: TopToastType.error);
      // Complet ou annulé entre-temps : état à jour.
      try {
        final fresh = (await getProjectOffers()).where((o) => o.id == _offer.id).firstOrNull;
        if (fresh != null && mounted) setState(() => _offer = fresh);
      } catch (_) {}
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final o = _offer;
    Widget? bottom;
    if (o.isOpen) {
      bottom = Column(children: [
        _goldButton('Accepter', _busy ? null : () => _answer(true), busy: _busy),
        8.height,
        OutlinedButton(
          style: OutlinedButton.styleFrom(
            foregroundColor: rejected,
            side: BorderSide(color: rejected.withValues(alpha: 0.5)),
            minimumSize: const Size(double.infinity, 44),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          onPressed: _busy ? null : () => _answer(false),
          child: Text('Refuser', style: boldTextStyle(color: rejected, size: 14)),
        ),
      ]);
    } else if (o.isMine && o.project.latitude != null && o.project.longitude != null) {
      bottom = _goldButton('Itinéraire vers le chantier',
          () => launchMapFromLatLng(latitude: o.project.latitude!, longitude: o.project.longitude!),
          icon: Icons.directions_rounded);
    }
    return Scaffold(
      appBar: const MisonAppBar(title: 'Chantier'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          _offerCard(context, o, full: true, bottom: bottom),
          if (o.isOpen)
            Text(
              "Les notes du client s'affichent une fois la place obtenue, l'adresse exacte et "
              "l'itinéraire 24 h avant le début. Les places partent aux premiers qui acceptent.",
              textAlign: TextAlign.center,
              style: secondaryTextStyle(size: 12),
            ),
        ],
      ),
    );
  }
}
