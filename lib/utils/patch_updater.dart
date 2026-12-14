import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:shorebird_code_push/shorebird_code_push.dart';

/// Correctifs Shorebird, en silence.
///
/// Par défaut, Shorebird ne cherche un correctif qu'au lancement de l'app.
/// Ici on vérifie aussi au retour dans l'app (au plus toutes les 15 min) et
/// le correctif est téléchargé dès qu'il existe, sans rien afficher : il
/// s'applique tout seul au prochain démarrage de MISON (app fermée puis
/// rouverte, ou relancée par le téléphone).
class PatchUpdater with WidgetsBindingObserver {
  PatchUpdater._();
  static final PatchUpdater instance = PatchUpdater._();

  static const Duration _minInterval = Duration(minutes: 15);

  final ShorebirdUpdater _updater = ShorebirdUpdater();
  bool _started = false;
  bool _busy = false;
  bool _ready = false; // correctif téléchargé : plus rien à faire
  DateTime? _lastCheck;

  /// À appeler une fois, après le lancement de l'app.
  void start() {
    if (_started || !_updater.isAvailable) return; // build sans Shorebird (debug…)
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    // Laisse l'app démarrer (et la vérification de Shorebird au lancement).
    Future.delayed(const Duration(seconds: 20), check);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) check();
  }

  Future<void> check() async {
    if (_busy || _ready) return;
    final now = DateTime.now();
    if (_lastCheck != null && now.difference(_lastCheck!) < _minInterval) return;
    _busy = true;
    _lastCheck = now;
    try {
      var status = await _updater.checkForUpdate();
      if (status == UpdateStatus.outdated) {
        try {
          await _updater.update();
        } on UpdateException catch (e) {
          debugPrint('[Patch] téléchargement impossible : ${e.message}');
        }
        status = await _updater.checkForUpdate();
      }
      if (status == UpdateStatus.restartRequired) {
        // Rien à afficher : appliqué au prochain démarrage.
        _ready = true;
        debugPrint('[Patch] correctif prêt, appliqué au prochain démarrage');
      }
    } catch (e) {
      debugPrint('[Patch] $e');
    } finally {
      _busy = false;
    }
  }
}
