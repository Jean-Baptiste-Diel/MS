import 'dart:async';

import 'package:booking_system_flutter/component/mison_account_sheets.dart';
import 'package:booking_system_flutter/component/mison_app_bar.dart';
import 'package:booking_system_flutter/model/project_offer_model.dart';
import 'package:booking_system_flutter/network/rest_apis.dart';
import 'package:booking_system_flutter/utils/common.dart';
import 'package:booking_system_flutter/utils/constant.dart';
import 'package:booking_system_flutter/utils/order_events.dart';
import 'package:booking_system_flutter/utils/top_toast.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:nb_utils/nb_utils.dart';

const Color _gold = Color(0xFFC49716);
const Color _green = Color(0xFF1E8E3E);
const Color _red = Color(0xFFB3261E);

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
  String? _busyId;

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
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _answer(ProjectOffer offer, bool accept) async {
    final ok = await showMisonConfirmSheet(
      context,
      title: accept ? 'Accepter ce chantier' : 'Refuser ce chantier',
      subtitle: accept
          ? 'Vous vous engagez à être présent sur le chantier « ${offer.project.title} » comme ${offer.trade}.'
          : "L'offre sera retirée de votre liste.",
      icon: accept ? Icons.construction_rounded : Icons.event_busy_rounded,
      confirmLabel: accept ? "Oui, j'accepte" : 'Oui, refuser',
      danger: !accept,
    );
    if (!ok) return;
    setState(() => _busyId = offer.id);
    try {
      await answerProjectOffer(offer.id, accept: accept);
      TopToast.show(
        message: accept ? 'Place obtenue : vous êtes sur ce chantier.' : 'Offre refusée',
        type: TopToastType.success,
      );
      LiveStream().emit(LIVESTREAM_ARTISAN_HOME_REFRESH, true);
    } catch (e) {
      TopToast.show(message: e.toString(), type: TopToastType.error);
    } finally {
      if (mounted) setState(() => _busyId = null);
      await _load();
    }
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

  Color _stateColor(ProjectOffer o) {
    if (o.isOpen) return _gold;
    if (o.isMine) return _green;
    if (o.state == 'cancelled' || o.state == 'removed') return _red;
    return Colors.grey;
  }

  Widget _card(ProjectOffer o) {
    final p = o.project;
    final highlighted = widget.offerId == o.id;
    final color = _stateColor(o);
    final start = p.start != null ? DateFormat("EEE d MMM 'à' HH:mm", 'fr_FR').format(p.start!) : '';
    final days = p.workDays.map((d) => _days[d] ?? d).join(', ');
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: o.isOpen || highlighted ? _gold : context.dividerColor, width: o.isOpen ? 1.5 : 1),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 10, offset: const Offset(0, 4))],
      ),
      child: Opacity(
        opacity: o.isOpen || o.isMine ? 1 : 0.6,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(o.trade.toUpperCase(), style: boldTextStyle(size: 12, color: _gold, letterSpacing: 0.8)),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(o.stateLabel, style: boldTextStyle(size: 11, color: color)),
                ),
              ],
            ),
            8.height,
            Text(p.title, style: boldTextStyle(size: 17), maxLines: 2, overflow: TextOverflow.ellipsis),
            if (p.projectType.isNotEmpty) ...[4.height, Text(p.projectType, style: secondaryTextStyle(size: 13))],
            10.height,
            if (start.isNotEmpty) _line(Icons.calendar_today_rounded, 'Début $start'),
            if (p.duration.isNotEmpty) _line(Icons.timelapse_rounded, 'Durée : ${p.duration}'),
            if (days.isNotEmpty) _line(Icons.view_week_rounded, days),
            if (o.dailyRate != null && o.dailyRate! > 0)
              _line(Icons.payments_outlined, '${NumberFormat.decimalPattern('fr_FR').format(o.dailyRate)} F CFA / jour'),
            if (o.isMine && p.address.isNotEmpty)
              _line(Icons.location_on_outlined, p.address)
            else if (o.distanceKm != null || p.zone.isNotEmpty)
              _line(
                Icons.location_on_outlined,
                [
                  if (p.zone.isNotEmpty) p.zone,
                  if (o.distanceKm != null) 'à ${o.distanceKm!.toStringAsFixed(o.distanceKm! < 10 ? 1 : 0)} km',
                ].join(' · '),
              ),
            if (p.description.isNotEmpty) ...[
              6.height,
              Text(p.description, style: primaryTextStyle(size: 13), maxLines: o.isMine ? 8 : 3, overflow: TextOverflow.ellipsis),
            ],
            if (o.isMine && p.notes.isNotEmpty) ...[
              8.height,
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: _gold.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(10)),
                child: Text('Notes du client : ${p.notes}', style: primaryTextStyle(size: 13)),
              ),
            ],
            if (o.isOpen) ...[
              14.height,
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busyId != null ? null : () => _answer(o, false),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _red,
                        side: const BorderSide(color: Color(0xFFE0E0E0)),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      child: Text('Refuser', style: boldTextStyle(color: _red)),
                    ),
                  ),
                  12.width,
                  Expanded(
                    flex: 2,
                    child: ElevatedButton(
                      onPressed: _busyId != null ? null : () => _answer(o, true),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _gold,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      child: _busyId == o.id
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : Text('Accepter', style: boldTextStyle(color: Colors.white)),
                    ),
                  ),
                ],
              ),
            ],
            if (o.isMine && p.latitude != null && p.longitude != null) ...[
              12.height,
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () => launchMapFromLatLng(latitude: p.latitude!, longitude: p.longitude!),
                  icon: const Icon(Icons.directions_rounded, size: 18),
                  label: const Text('Itinéraire vers le chantier'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _gold,
                    side: const BorderSide(color: _gold),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _line(IconData icon, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 15, color: Colors.grey),
            8.width,
            Expanded(child: Text(text, style: secondaryTextStyle(size: 13))),
          ],
        ),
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
