import 'dart:io';

import 'package:nb_utils/nb_utils.dart';
import 'package:permission_handler/permission_handler.dart';

/// Téléphone et version de l'app, envoyés au serveur avec chaque requête :
/// l'équipe voit dans le back-office qui est sur iPhone ou Android, et qui
/// n'a pas encore mis à jour MISON.
///
/// - X-App-Platform : « ios » ou « android »
/// - X-App-Os       : « iOS 18.1 », « Android 14 »
/// - X-App-Version  : « 1.0.3 (34) »
/// - X-App-Permissions : « notification=granted,microphone=denied,... »
///   (le super user voit dans le back-office les autorisations refusées)
final Map<String, String> appDeviceHeaders = {};

/// Lu une fois au démarrage (avant runApp). Ne lève jamais.
Future<void> loadAppDeviceHeaders() async {
  if (!Platform.isIOS && !Platform.isAndroid) return;
  appDeviceHeaders['X-App-Platform'] = Platform.isIOS ? 'ios' : 'android';
  try {
    final info = await getPackageInfo();
    final name = info.versionName ?? '';
    final code = info.versionCode ?? '';
    if (name.isNotEmpty) appDeviceHeaders['X-App-Version'] = code.isNotEmpty ? '$name ($code)' : name;
    appDeviceHeaders['X-App-Os'] = Platform.isIOS
        ? 'iOS ${_iosVersion(Platform.operatingSystemVersion)}'
        : _androidVersion(info.androidSDKVersion);
  } catch (_) {
    // Infos indisponibles : le système suffit.
  }
  await refreshAppPermissionsHeader();
}

/// Autorisations du téléphone, relues au démarrage et à chaque retour dans
/// l'app (l'utilisateur a pu les changer dans les Réglages). Ne lève jamais.
Future<void> refreshAppPermissionsHeader() async {
  if (!Platform.isIOS && !Platform.isAndroid) return;
  const permissions = {
    'notification': Permission.notification,
    'microphone': Permission.microphone,
    'location': Permission.locationWhenInUse,
    'camera': Permission.camera,
  };
  final parts = <String>[];
  for (final entry in permissions.entries) {
    try {
      final status = await entry.value.status;
      final value = status.isGranted || status.isProvisional
          ? 'granted'
          : status.isLimited
              ? 'limited'
              : status.isPermanentlyDenied || status.isRestricted
                  ? 'blocked'
                  : 'denied';
      parts.add('${entry.key}=$value');
    } catch (_) {
      // Autorisation non gérée sur ce téléphone : ignorée.
    }
  }
  if (parts.isNotEmpty) appDeviceHeaders['X-App-Permissions'] = parts.join(',');
}

/// « Version 18.1 (Build 22B83) » → « 18.1 ».
String _iosVersion(String raw) => RegExp(r'\d+(\.\d+)*').firstMatch(raw)?.group(0) ?? raw;

/// Niveau d'API Android → version lisible (« Android 14 »).
String _androidVersion(int? sdk) {
  if (sdk == null) return 'Android';
  const names = {
    21: '5.0', 22: '5.1', 23: '6', 24: '7.0', 25: '7.1', 26: '8.0', 27: '8.1',
    28: '9', 29: '10', 30: '11', 31: '12', 32: '12L', 33: '13', 34: '14',
    35: '15', 36: '16', 37: '17',
  };
  final name = names[sdk];
  return name != null ? 'Android $name' : 'Android (API $sdk)';
}
