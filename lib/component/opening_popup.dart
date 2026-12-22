import 'package:booking_system_flutter/main.dart' show appStore;
import 'package:booking_system_flutter/utils/constant.dart' show USER_TYPE_PROVIDER;
import 'package:booking_system_flutter/utils/remote_media.dart';
import 'package:flutter/material.dart';
import 'package:nb_utils/nb_utils.dart';

/// Élément du back-office « Image : pop-up à l'ouverture de l'app (clients) ».
const kOpeningPopupImage = 'popup:ouverture_client';

bool _openingPopupShown = false;

/// Dernière ouverture de l'app (millisecondes).
const _kLastOpenKey = 'OPENING_POPUP_LAST_OPEN';

/// Pop-up seulement si l'app n'a pas été ouverte depuis au moins 4 h.
const _kMinAbsence = Duration(hours: 4);

/// À l'ouverture de l'app, côté client (et visiteur) : l'image mise dans le
/// back-office (ex. une promo), en grand, avec une croix pour la fermer.
/// Pas à chaque ouverture : seulement après 4 h sans ouvrir l'app (deux
/// ouvertures en 2 h : une seule fois). Sans image : rien.
Future<void> showOpeningPopup() async {
  if (_openingPopupShown) return; // une fois par ouverture de l'app
  _openingPopupShown = true;
  final now = DateTime.now().millisecondsSinceEpoch;
  final last = getIntAsync(_kLastOpenKey);
  await setValue(_kLastOpenKey, now);
  if (last > 0 && now - last < _kMinAbsence.inMilliseconds) return;
  if (appStore.isLoggedIn && appStore.userType == USER_TYPE_PROVIDER) return;
  await RemoteMedia.ready(timeout: const Duration(seconds: 6));
  final file = RemoteMedia.fileFor(kOpeningPopupImage);
  if (file == null) return;
  final context = navigatorKey.currentContext;
  if (context == null || !context.mounted) return;
  await showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.55),
    builder: (context) => Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Image.file(
              file,
              fit: BoxFit.contain,
              // Fichier abîmé : on ferme sans rien montrer.
              errorBuilder: (context, _, __) {
                WidgetsBinding.instance.addPostFrameCallback((_) => Navigator.of(context).maybePop());
                return const SizedBox.shrink();
              },
            ),
          ),
          Positioned(
            top: 8,
            right: 8,
            child: Material(
              color: Colors.black.withValues(alpha: 0.45),
              shape: const CircleBorder(side: BorderSide(color: Colors.white, width: 2)),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => Navigator.of(context).pop(),
                child: const Padding(
                  padding: EdgeInsets.all(5),
                  child: Icon(Icons.close_rounded, color: Colors.white, size: 22, semanticLabel: 'Fermer'),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
