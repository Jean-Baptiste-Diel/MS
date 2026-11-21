import 'dart:async';
import 'dart:io' show Platform, exit;

import 'package:booking_system_flutter/component/mison_account_sheets.dart' show showMisonConfirmSheet;
import 'package:flutter/services.dart' show SystemNavigator;
import 'package:flutter/material.dart';
import 'package:nb_utils/nb_utils.dart' show navigatorKey;
import 'package:shorebird_code_push/shorebird_code_push.dart';

/// Correctifs Shorebird sans attendre un nouveau lancement de l'app.
///
/// Par défaut, Shorebird ne cherche un correctif qu'au lancement, et il ne
/// s'applique qu'au lancement suivant : une app laissée ouverte ou en
/// arrière-plan restait sur l'ancienne version. Ici :
/// - on vérifie aussi au retour dans l'app (au plus toutes les 15 min) ;
/// - un correctif est téléchargé dès qu'il existe ;
/// - une fois prêt, l'utilisateur est invité à fermer et rouvrir MISON
///   (Android : le bouton ferme l'app ; iPhone : Apple l'interdit, il la
///   ferme lui-même).
class PatchUpdater with WidgetsBindingObserver {
  PatchUpdater._();
  static final PatchUpdater instance = PatchUpdater._();

  static const Duration _minInterval = Duration(minutes: 15);

  final ShorebirdUpdater _updater = ShorebirdUpdater();
  bool _started = false;
  bool _busy = false;
  bool _asked = false; // une seule invitation par session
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
    if (_busy || _asked) return;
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
      if (status == UpdateStatus.restartRequired) await _askRestart();
    } catch (e) {
      debugPrint('[Patch] $e');
    } finally {
      _busy = false;
    }
  }

  Future<void> _askRestart() async {
    final context = navigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    _asked = true;
    final android = Platform.isAndroid;
    final close = await showMisonConfirmSheet(
      context,
      title: 'Mise à jour prête',
      subtitle: android
          ? 'Une nouvelle version de MISON est prête. Fermez l’application puis rouvrez-la pour en profiter.'
          : 'Une nouvelle version de MISON est prête. Fermez complètement l’application '
              '(balayez-la vers le haut) puis rouvrez-la pour en profiter.',
      icon: Icons.system_update_rounded,
      confirmLabel: android ? 'Fermer MISON' : 'J’ai compris',
      cancelLabel: 'Plus tard',
    );
    if (close && android) {
      // Le correctif s'applique au prochain démarrage du processus.
      await SystemNavigator.pop();
      exit(0);
    }
  }
}
