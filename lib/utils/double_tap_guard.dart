import 'dart:async';

import 'package:flutter/material.dart';

/// Double appui sur un bouton : la même fenêtre (popup, fiche du bas) ou la
/// même page s'ouvrait deux fois l'une sur l'autre. Pour toute l'app : si la
/// même chose est ouverte une 2e fois juste au-dessus de la 1re en moins de
/// [window], la 2e est refermée aussitôt (l'appel qui l'a ouverte reçoit
/// null, comme si elle avait été fermée sans choix).
class DoubleTapRouteGuard extends NavigatorObserver {
  static const Duration window = Duration(milliseconds: 800);

  /// Juste après l'ouverture d'une page ou d'une fenêtre, les appuis sont
  /// ignorés un court instant : un 2e appui rapide tombait sinon sur le
  /// bouton placé au même endroit dans la nouvelle page (ex. « Continuer »
  /// puis « Confirmer la commande »), ou refermait la fenêtre à peine ouverte.
  static const Duration shieldDuration = Duration(milliseconds: 450);
  static final ValueNotifier<bool> shield = ValueNotifier(false);
  static Timer? _shieldTimer;

  static void _raiseShield() {
    _shieldTimer?.cancel();
    shield.value = true;
    _shieldTimer = Timer(shieldDuration, () => shield.value = false);
  }

  Route<dynamic>? _last;
  String? _lastKey;
  DateTime _lastAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Ce qui identifie une ouverture : le type de fenêtre, ou l'écran affiché
  /// par la page. null : on ne sait pas comparer, jamais bloqué.
  String? _keyOf(Route<dynamic> route) {
    if (route is PopupRoute) return 'popup:${route.runtimeType}:${route.settings.name}';
    if (route is MaterialPageRoute) {
      final context = navigator?.context;
      if (context == null) return null;
      try {
        return 'page:${route.builder(context).runtimeType}';
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    // Pas pour la toute première page de l'app.
    if (previousRoute != null && (route is PageRoute || route is PopupRoute)) _raiseShield();
    final key = _keyOf(route);
    final now = DateTime.now();
    final duplicate = key != null &&
        key == _lastKey &&
        previousRoute != null &&
        identical(previousRoute, _last) &&
        _last!.isActive &&
        now.difference(_lastAt) < window;
    if (duplicate) {
      // Refermée juste après son ouverture (pas pendant le push en cours).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
      return;
    }
    _last = route;
    _lastKey = key;
    _lastAt = now;
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (identical(route, _last)) _last = null;
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (identical(route, _last)) _last = null;
  }
}

/// À placer au-dessus du Navigator (MaterialApp.builder) : bloque les appuis
/// pendant [DoubleTapRouteGuard.shieldDuration] après chaque ouverture.
class TapShield extends StatelessWidget {
  const TapShield({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: DoubleTapRouteGuard.shield,
      child: child,
      builder: (_, blocked, child) => AbsorbPointer(absorbing: blocked, child: child),
    );
  }
}
