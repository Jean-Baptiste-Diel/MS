import 'package:booking_system_flutter/model/project_offer_model.dart';
import 'package:booking_system_flutter/services/chat_unread_store.dart';
import 'package:booking_system_flutter/utils/log_redact.dart';
import 'package:nb_utils/nb_utils.dart' as nb_log show log;
import 'dart:async';
import 'dart:convert';

import 'package:booking_system_flutter/component/mandatory_audio_dialog.dart';
import 'dart:io';
import 'dart:typed_data';

import 'package:booking_system_flutter/component/mison_account_sheets.dart';
import 'package:booking_system_flutter/model/mison_notification_model.dart';
import 'package:booking_system_flutter/main.dart';
import 'package:booking_system_flutter/utils/app_review_prompt.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:booking_system_flutter/model/base_response_model.dart';
import 'package:booking_system_flutter/model/booking_status_model.dart';
import 'package:booking_system_flutter/model/login_model.dart';
import 'package:booking_system_flutter/model/user_data_model.dart';
import 'package:booking_system_flutter/network/network_utils.dart';
import 'package:booking_system_flutter/screens/auth/sign_in_screen.dart';
import 'package:booking_system_flutter/utils/configs.dart';
import 'package:booking_system_flutter/utils/constant.dart';
import 'package:booking_system_flutter/utils/start_reminder.dart';
import 'package:booking_system_flutter/utils/order_events.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:geolocator/geolocator.dart';
import 'package:nb_utils/nb_utils.dart';

import '../model/wallet_response.dart';
import '../model/mison_order_model.dart';
import '../model/mison_service_model.dart';
import '../utils/app_configuration.dart';
import '../utils/firebase_messaging_utils.dart';
import 'package:booking_system_flutter/utils/top_toast.dart';

//region Auth Api
/// Inscription d'un nouvel utilisateur (client) via l'API Mison
/// POST /api/auth/register (multipart/form-data)
/// Retourne un message, l'utilisateur doit vérifier son compte avec l'OTP
Future<BaseResponseModel> createUser(
  Map request, {
  File? profilePicture,
  Uint8List? profilePictureBytes,
  String? profilePictureFileName,
  File? identityDocument,
  Uint8List? identityDocumentBytes,
  String? identityDocumentFileName,
}) async {
  Completer<BaseResponseModel> completer = Completer();

  MultipartRequest multiPartRequest =
      await getMultiPartRequest('auth/register');

  // Email optionnel : n'est envoyé que s'il est renseigné
  final String email = request['email']?.toString().trim() ?? '';
  if (email.isNotEmpty) multiPartRequest.fields['email'] = email;

  // Champs requis
  multiPartRequest.fields['password'] = request['password']?.toString() ?? '';
  multiPartRequest.fields['phone'] =
      request['contact_number']?.toString() ?? '';
  multiPartRequest.fields['first_name'] =
      request['first_name']?.toString() ?? '';
  multiPartRequest.fields['last_name'] = request['last_name']?.toString() ?? '';
  multiPartRequest.fields['type'] =
      request['user_account_type']?.toString() ?? 'PARTICULIER';

  // Ajouter company_name si type = ENTREPRISE
  if (request['company_name'] != null &&
      request['company_name'].toString().isNotEmpty) {
    multiPartRequest.fields['company_name'] =
        request['company_name'].toString();
  }

  // Ajouter photo de profil si fourni (mobile file ou web bytes)
  if (profilePicture != null && profilePicture.existsSync()) {
    multiPartRequest.files.add(
        await MultipartFile.fromPath('profile_picture', profilePicture.path));
  } else if (profilePictureBytes != null && profilePictureBytes.isNotEmpty) {
    String fileName = profilePictureFileName ?? 'profile_picture.jpg';
    multiPartRequest.files.add(MultipartFile.fromBytes(
        'profile_picture', profilePictureBytes,
        filename: fileName));
  }

  // Ajouter pièce d'identité unique si fournie
  if (identityDocument != null && identityDocument.existsSync()) {
    multiPartRequest.files.add(await MultipartFile.fromPath(
        'identity_document', identityDocument.path));
  } else if (identityDocumentBytes != null &&
      identityDocumentBytes.isNotEmpty) {
    String fileName = identityDocumentFileName ?? 'identity_document.jpg';
    multiPartRequest.files.add(MultipartFile.fromBytes(
        'identity_document', identityDocumentBytes,
        filename: fileName));
  }

  _log("Register Request: ${jsonEncode(multiPartRequest.fields)}");

  await sendMultiPartRequest(
    multiPartRequest,
    onSuccess: (response) {
      if (response is String && response.isJson()) {
        completer.complete(BaseResponseModel.fromJson(jsonDecode(response)));
      } else {
        completer.complete(BaseResponseModel(message: 'Inscription réussie'));
      }
    },
    onError: (error) {
      completer.completeError(error?.toString() ?? errorSomethingWentWrong);
    },
  );

  return completer.future;
}

/// Prestataire rejeté : envoie les infos et documents corrigés.
/// POST /api/auth/artisan/resubmit (multipart, identifiant + mot de passe).
/// Seuls les champs non nuls sont envoyés ; [files] : nom du champ → image.
Future<String> resubmitArtisanDossier({
  required String identifier,
  required String password,
  Map<String, String> fields = const {},
  Map<String, XFile> files = const {},
}) async {
  final request = await getMultiPartRequest('auth/artisan/resubmit');
  request.fields['identifier'] = identifier;
  request.fields['password'] = password;
  request.fields.addAll(fields);
  for (final entry in files.entries) {
    request.files.add(MultipartFile.fromBytes(entry.key, await entry.value.readAsBytes(), filename: entry.value.name));
  }
  // Envoi direct : sendMultiPartRequest traite un 401 comme une session
  // expirée, alors qu'ici il signifie un mot de passe changé entre-temps.
  final Response response;
  try {
    response = await Response.fromStream(await request.send());
  } on SocketException {
    throw language.internetNotAvailable;
  }
  final body = response.body.isJson() ? jsonDecode(response.body) : null;
  final message = body is Map ? body['message']?.toString() : null;
  if (response.statusCode.isSuccessful()) return message ?? 'Dossier envoyé.';
  if (body is Map && message == null) {
    // Erreur de validation DRF : { champ: [message] }.
    final first = body.values.first;
    throw first is List && first.isNotEmpty ? first.first.toString() : errorSomethingWentWrong;
  }
  throw message ?? errorSomethingWentWrong;
}

/// Inscription d'un ouvrier via l'API Mison
/// POST /api/auth/register/artisan (multipart/form-data)
/// Champs requis: password, phone, first_name, last_name, service, profession_name, address
/// Champs optionnels: email, profile_picture (File ou bytes), experience_years, hourly_rate, daily_rate, city
/// Retourne un message, l'ouvrier doit vérifier son compte avec l'OTP
Future<BaseResponseModel> createArtisan(
  Map request, {
  File? profilePicture,
  Uint8List? profilePictureBytes,
  String? profilePictureFileName,
  File? identityDocument,
  Uint8List? identityDocumentBytes,
  String? identityDocumentFileName,
  File? identityDocumentBack,
  Uint8List? identityDocumentBackBytes,
  String? identityDocumentBackFileName,
  File? professionProof,
  Uint8List? professionProofBytes,
  String? professionProofFileName,
}) async {
  Completer<BaseResponseModel> completer = Completer();

  MultipartRequest multiPartRequest =
      await getMultiPartRequest('auth/register/artisan');

  // Récupération des champs avec les bons noms
  String email = request['email']?.toString().trim() ?? '';
  String password = request['password']?.toString() ?? '';
  String phone =
      request['phone']?.toString() ?? ''; // ✅ Changé: contact_number → phone
  String firstName = request['first_name']?.toString() ?? '';
  String lastName = request['last_name']?.toString() ?? '';
  String service =
      request['service']?.toString() ?? ''; // ✅ Changé: profession → service
  String professionName = request['profession_name']?.toString() ?? '';
  String address = request['address']?.toString() ?? '';

  // Validation des champs requis
  if (password.isEmpty ||
      phone.isEmpty ||
      firstName.isEmpty ||
      lastName.isEmpty ||
      service.isEmpty ||
      professionName.isEmpty ||
      address.isEmpty) {
    completer.completeError(language.requiredText);
    return completer.future;
  }

  // Profile picture (selfie) obligatoire pour ouvrier
  bool hasProfilePicture =
      (profilePicture != null && profilePicture.existsSync()) ||
          (profilePictureBytes != null && profilePictureBytes.isNotEmpty);
  if (!hasProfilePicture) {
    completer.completeError('La photo de profil est requise');
    return completer.future;
  }

  // Identity document (Recto) obligatoire
  bool hasIdentityDocument =
      (identityDocument != null && identityDocument.existsSync()) ||
          (identityDocumentBytes != null && identityDocumentBytes.isNotEmpty);
  if (!hasIdentityDocument) {
    completer.completeError('La pièce d\'identité (recto) est requise');
    return completer.future;
  }

  // Identity document (Verso) obligatoire
  bool hasIdentityDocumentBack =
      (identityDocumentBack != null && identityDocumentBack.existsSync()) ||
          (identityDocumentBackBytes != null && identityDocumentBackBytes.isNotEmpty);
  if (!hasIdentityDocumentBack) {
    completer.completeError('La pièce d\'identité (verso) est requise');
    return completer.future;
  }

  // Remplir les champs requis avec les bons noms
  if (email.isNotEmpty) multiPartRequest.fields['email'] = email;
  multiPartRequest.fields['password'] = password;
  multiPartRequest.fields['phone'] = phone;
  multiPartRequest.fields['first_name'] = firstName;
  multiPartRequest.fields['last_name'] = lastName;
  multiPartRequest.fields['service'] = service;
  multiPartRequest.fields['profession_name'] = professionName;
  multiPartRequest.fields['address'] = address;
  multiPartRequest.fields['experience_years'] = (request['experience_years'] ?? 0).toString();

  // Coordonnées GPS (optionnelles)
  multiPartRequest.fields['latitude'] = request['latitude']?.toString() ?? '';
  multiPartRequest.fields['longitude'] = request['longitude']?.toString() ?? '';

  // Champs complémentaires prestataire
  multiPartRequest.fields['age'] = request['age']?.toString() ?? '';
  multiPartRequest.fields['nationality'] = request['nationality']?.toString() ?? '';
  multiPartRequest.fields['education_level'] = request['education_level']?.toString() ?? '';
  multiPartRequest.fields['region'] = request['region']?.toString() ?? '';
  multiPartRequest.fields['department'] = request['department']?.toString() ?? '';
  multiPartRequest.fields['mobile_money_accounts'] = request['mobile_money_accounts']?.toString() ?? '';
  multiPartRequest.fields['join_whatsapp_community'] = request['join_whatsapp_community']?.toString() ?? '';
  multiPartRequest.fields['has_other_professions'] = request['has_other_professions']?.toString() ?? '';
  multiPartRequest.fields['other_professions'] = request['other_professions']?.toString() ?? '';

  // Ajouter photo de profil (profile_picture)
  if (profilePicture != null && profilePicture.existsSync()) {
    multiPartRequest.files.add(
        await MultipartFile.fromPath('profile_picture', profilePicture.path));
  } else if (profilePictureBytes != null && profilePictureBytes.isNotEmpty) {
    String fileName = profilePictureFileName ?? 'profile_picture.jpg';
    multiPartRequest.files.add(MultipartFile.fromBytes(
        'profile_picture', profilePictureBytes,
        filename: fileName));
  }

  // Pièce d'identité : recto (identity_document) et verso (identity_document_back),
  // chacun envoyé une seule fois.
  if (identityDocument != null && identityDocument.existsSync()) {
    multiPartRequest.files.add(await MultipartFile.fromPath(
        'identity_document', identityDocument.path));
  } else if (identityDocumentBytes != null &&
      identityDocumentBytes.isNotEmpty) {
    multiPartRequest.files.add(MultipartFile.fromBytes(
        'identity_document', identityDocumentBytes,
        filename: identityDocumentFileName ?? 'identity_document.jpg'));
  }
  if (identityDocumentBack != null && identityDocumentBack.existsSync()) {
    multiPartRequest.files.add(await MultipartFile.fromPath(
        'identity_document_back', identityDocumentBack.path));
  } else if (identityDocumentBackBytes != null &&
      identityDocumentBackBytes.isNotEmpty) {
    multiPartRequest.files.add(MultipartFile.fromBytes(
        'identity_document_back', identityDocumentBackBytes,
        filename: identityDocumentBackFileName ?? 'identity_document_back.jpg'));
  }

  // Ajouter preuve de profession (profession_proof) - optionnel
  if (professionProof != null && professionProof.existsSync()) {
    multiPartRequest.files.add(
        await MultipartFile.fromPath('profession_proof', professionProof.path));
  } else if (professionProofBytes != null && professionProofBytes.isNotEmpty) {
    String fileName = professionProofFileName ?? 'profession_proof.jpg';
    multiPartRequest.files.add(MultipartFile.fromBytes(
        'profession_proof', professionProofBytes,
        filename: fileName));
  }

  _log("Artisan Register Request Fields: ${jsonEncode(multiPartRequest.fields)}");
  _log("Artisan Register Request Files: ${multiPartRequest.files.length}");

  await sendMultiPartRequest(
    multiPartRequest,
    onSuccess: (response) {
      if (response is String && response.isJson()) {
        completer.complete(BaseResponseModel.fromJson(jsonDecode(response)));
      } else {
        completer.complete(
            BaseResponseModel(message: 'Inscription ouvrier réussie'));
      }
    },
    onError: (error) {
      completer.completeError(error?.toString() ?? errorSomethingWentWrong);
    },
  );

  return completer.future;
}

Future<LoginResponse> loginUser(Map request,
    {bool isSocialLogin = false}) async {
  try {
    LoginResponse res = LoginResponse.fromJson(await handleResponse(
        await buildHttpResponse(
            isSocialLogin ? 'auth/social-login' : 'auth/login',
            request: request,
            method: HttpMethodType.POST)));

    if (res.userData != null) {
      if (res.userData!.userType != USER_TYPE_USER &&
          res.userData!.userType != USER_TYPE_PROVIDER) {
        appStore.setLoading(false);
        throw language.lblNotValidUser;
      }
      if (res.userData!.status == 0) {
        appStore.setLoading(false);
        throw language.contactAdmin;
      }
    }
    return res;
  } on Exception catch (e) {
    throw e.toString();
  }
}

Future<LoginResponse> updateProfile(Map request) async {
  return LoginResponse.fromJson(await handleResponse(await buildHttpResponse(
      'update-profile',
      request: request,
      method: HttpMethodType.POST)));
}

Future<UserData> getUserDetail(int id, {bool forceUpdate = true}) async {
  DateTime currentTimeStamp = DateTime.timestamp();
  DateTime lastSyncedTimeStamp = DateTime.fromMillisecondsSinceEpoch(
      getIntAsync(LAST_USER_DETAILS_SYNCED_TIME));
  lastSyncedTimeStamp = lastSyncedTimeStamp.add(Duration(minutes: 5));

  if (!forceUpdate && lastSyncedTimeStamp.isAfter(currentTimeStamp)) {
    _log('User details was synced recently');

    /// Throw empty string so that in this case no toast message will be shown
    throw '';
  } else {
    var res = LoginResponse.fromJson(await handleResponse(
        await buildHttpResponse('user-detail?id=$id',
            method: HttpMethodType.GET)));

    if (res.userData != null) {
      await setValue(LAST_USER_DETAILS_SYNCED_TIME,
          DateTime.timestamp().millisecondsSinceEpoch);
      return res.userData!;
    } else {
      throw errorSomethingWentWrong;
    }
  }
}

/// Save user data from API response
Future<void> saveUserData(UserData data,
    {bool forceSyncAppConfigurations = true, String? refreshToken}) async {
  if (data.apiToken.validate().isNotEmpty)
    await appStore.setToken(data.apiToken!);
  if (refreshToken != null && refreshToken.isNotEmpty)
    await appStore.setRefreshToken(refreshToken);
  appStore.setLoggedIn(true);

  await appStore.setUserId(data.id.validate());
  await appStore.setUId(data.uid.validate());
  await appStore.setFirstName(data.firstName.validate());
  await appStore.setLastName(data.lastName.validate());
  await appStore.setUserEmail(data.email.validate());
  await appStore.setUserName(data.username.validate());
  await appStore.setCountryId(data.countryId.validate());
  await appStore.setStateId(data.stateId.validate());
  await appStore.setCityId(data.cityId.validate());
  await appStore.setContactNumber(data.contactNumber.validate());
  await appStore.setLoginType(data.loginType.validate(value: LOGIN_TYPE_USER));
  await appStore.setAddress(data.address.validate());

  await appStore.setUserProfile(data.profileImage.validate());
  await appStore.setReferralCode(data.referral_code.validate());
  if (data.userType.validate().isNotEmpty)
    await appStore.setUserType(data.userType.validate());
  await setValue(ACCOUNT_TYPE, data.userAccountType.validate());
  await setValue(COMPANY_NAME, data.companyName.validate());

  /// Subscribe Firebase Topic
  subscribeToFirebaseTopic();

  /// Token PushKit iOS — indispensable pour sonner app fermée
  syncVoipToken();

  /// Envoyer le FCM token au backend Mison
  FirebaseMessaging.instance.getToken().then((token) {
    _log('════════════════════════════════════════════');
    _log('FCM TOKEN: $token');
    _log('════════════════════════════════════════════');
    if (token != null) saveFcmTokenToBackend(token);
  }).catchError((e) { _log('FCM getToken error: $e'); return null; });

  // Sync new configurations for secret keys
  if (forceSyncAppConfigurations)
    await setValue(LAST_APP_CONFIGURATION_SYNCED_TIME, 0);
  getAppConfigurations();
}

Future<void> clearPreferences() async {
  ChatUnreadStore.clear();
  cachedDashboardResponse = null;
  cachedBookingList = null;
  cachedCategoryList = null;
  cachedBookingStatusDropdown = null;
  cachedHelpDeskListData = null;

  if (!getBoolAsync(IS_REMEMBERED, defaultValue: true)) {
    await appStore.setUserEmail('');
    await removeKey(IS_EMAIL_VERIFIED);
  }
  setValue(CURRENT_ADDRESS, '');
  await appStore.setCurrentLocation(false);

  /// Firebase Notification
  unsubscribeFirebaseTopic(appStore.userId);
  await removeKey(LOGIN_TYPE);

  // Changement de compte : rien de l'ancien compte (appel qui sonne, notification
  // non lue) ne doit rouvrir une de ses commandes une fois l'autre compte connecté.
  try {
    await FlutterCallkitIncoming.endAllCalls();
  } catch (_) {}
  try {
    await FlutterLocalNotificationsPlugin().cancelAll();
  } catch (_) {}
  await removeKey('outgoing_call_order_id');

  // Commandes enregistrées pour l'affichage hors ligne : pas pour le compte suivant.
  await removeKey(_ordersCacheKey);
  await removeKey(_notificationsCacheKey);
  for (final key in sharedPreferences.getKeys().where((k) => k.startsWith('mison_chat_cache_')).toList()) {
    await removeKey(key);
  }
  await appStore.setLoggedIn(false);
  // Déconnecté = visiteur : l'app ne doit plus se comporter en prestataire.
  await appStore.setUserType('');
  await appStore.setFirstName('');
  await appStore.setLastName('');
  await appStore.setUserId(0);
  await appStore.setUserName('');
  await appStore.setContactNumber('');
  await appStore.setCountryId(0);
  await appStore.setStateId(0);
  await appStore.setUserProfile('');
  await appStore.setAddress('');
  await appStore.setCityId(0);
  await appStore.setUId('');
  await appStore.setLatitude(0.0);
  await appStore.setLongitude(0.0);
  await appStore.setToken('');
  await appStore.setRefreshToken('');
  await appStore.setLoginType('');
  // « Souviens-toi de moi » coché : le code PIN reste prérempli à la
  // prochaine connexion (comme l'identifiant).
  if (!getBoolAsync(IS_REMEMBERED, defaultValue: true)) await setValue(USER_PASSWORD, '', print: false);
  await removeKey(IS_SUBSCRIBED_FOR_PUSH_NOTIFICATION);

  try {
    FirebaseAuth.instance.signOut();
  } catch (e) {
    _log(e);
  }

  appStore.setUserWalletAmount();
}

Future<void> logout(BuildContext context) async {
  // Confirmation aux couleurs Mison
  if (!await showMisonLogoutSheet(context)) return;

  if (!await isNetworkAvailable()) {
    TopToast.show(message: errorInternetNotAvailable, type: TopToastType.error);
    return;
  }

  appStore.setLoading(true);
  logoutApi().catchError((e) => _log(e.toString()));

  await clearPreferences();
  if (cachedWalletHistoryList != null && cachedWalletHistoryList!.isNotEmpty) {
    cachedWalletHistoryList!.clear();
  }

  appStore.setLoading(false);
  TopToast.show(message: 'Vous êtes déconnecté.', type: TopToastType.success);
  SignInScreen().launch(context, isNewTask: true, pageRouteAnimation: PageRouteAnimation.Fade);
}

Future<void> logoutApi() async {
  try {
    Map request = {'refresh': appStore.refreshToken};
    await handleResponse(await buildHttpResponse('auth/logout',
        request: request, method: HttpMethodType.POST));
  } catch (e) {
    // Continue logout even if API fails
    _log('Logout API error: $e');
  }
}

/// Change password - Requiert une session authentifiée
/// POST /api/auth/change-password avec { old_password, new_password }
Future<BaseResponseModel> changeUserPassword(Map request) async {
  return BaseResponseModel.fromJson(await handleResponse(
      await buildHttpResponse('auth/change-password',
          request: request, method: HttpMethodType.POST)));
}

/// « Inviter un ami » : SMS MISON avec les liens de l'application.
/// POST /api/auth/invite avec { phone } (+221… ou numéro sénégalais sans indicatif)
Future<BaseResponseModel> inviteFriend(String phone) async {
  return BaseResponseModel.fromJson(await handleResponse(
      await buildHttpResponse('auth/invite', request: {'phone': phone}, method: HttpMethodType.POST)));
}

/// Forgot password - Envoie un OTP par email
/// POST /api/auth/forgot-password avec { email }
Future<BaseResponseModel> forgotPassword(Map request) async {
  return BaseResponseModel.fromJson(await handleResponse(
      await buildHttpResponse('auth/forgot-password',
          request: request, method: HttpMethodType.POST)));
}

/// Reset password - Valide l'OTP et met à jour le mot de passe
/// POST /api/auth/reset-password avec { email, otp_code, new_password }
Future<BaseResponseModel> resetPassword(Map request) async {
  return BaseResponseModel.fromJson(await handleResponse(
      await buildHttpResponse('auth/reset-password',
          request: request, method: HttpMethodType.POST)));
}

/// Verify account with OTP
/// POST /api/auth/register/verify avec { email, otp_code }
/// Client : la réponse contient aussi les jetons de connexion (access,
/// refresh, user), comme auth/login. Prestataire : message seul (compte en
/// attente de validation).
Future<LoginResponse> verifyAccountOtp(Map request) async {
  return LoginResponse.fromJson(await handleResponse(
      await buildHttpResponse('auth/register/verify',
          request: request, method: HttpMethodType.POST)));
}

/// Vérifie si un email et/ou un numéro de téléphone existent déjà en base
/// GET /api/auth/check-availability?email=...&phone=...
/// Reponse back-end : { email?: { available: bool }, phone?: { available: bool } }
/// (une cle n'est presente que si le parametre correspondant a ete envoye)
/// Retourne { email_exists: bool, phone_exists: bool }
Future<Map<String, bool>> checkEmailPhoneAvailability({String? email, String? phone}) async {
  final Map<String, String> params = {};
  if (email != null && email.trim().isNotEmpty) params['email'] = email.trim();
  if (phone != null && phone.trim().isNotEmpty) params['phone'] = phone.trim();

  final String query = params.entries
      .map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}')
      .join('&');

  final response = await handleResponse(await buildHttpResponse(
      'auth/check-availability${query.isNotEmpty ? '?$query' : ''}',
      method: HttpMethodType.GET));

  final emailData = response['email'];
  final phoneData = response['phone'];

  return {
    'email_exists': emailData is Map && emailData['available'] == false,
    'phone_exists': phoneData is Map && phoneData['available'] == false,
  };
}

/// Resend OTP
/// POST /api/auth/resend-otp?purpose=verification|password_reset avec { email }
Future<BaseResponseModel> resendOtp(Map request,
    {String purpose = 'verification'}) async {
  return BaseResponseModel.fromJson(await handleResponse(
      await buildHttpResponse('auth/resend-otp?purpose=$purpose',
          request: request, method: HttpMethodType.POST)));
}

/// POST /api/auth/register/change-phone : en attente du code OTP, corrige le
/// numéro de l'inscription et envoie un nouveau code au bon numéro.
/// Retourne le numéro enregistré par le serveur.
Future<String> changeSignupPhone({
  required String phone,
  required String newPhone,
}) async {
  final res = await handleResponse(await buildHttpResponse(
    'auth/register/change-phone',
    request: {'phone': phone, 'new_phone': newPhone},
    method: HttpMethodType.POST,
  ));
  return (res is Map && res['phone'] is String) ? res['phone'] as String : newPhone;
}

/// Get current user profile
/// GET /api/auth/me
Future<UserData> getCurrentUserProfile() async {
  var response = await handleResponse(
      await buildHttpResponse('auth/me', method: HttpMethodType.GET));
  return UserData.fromMisonJson(response);
}

/// POST /api/auth/delete-account avec { password: PIN }
/// Anonymise le compte ; 409 si une commande est encore en cours.
Future<BaseResponseModel> deleteAccountCompletely(String pin) async {
  return BaseResponseModel.fromJson(await handleResponse(
      await buildHttpResponse('auth/delete-account',
          request: {'password': pin}, method: HttpMethodType.POST)));
}

//endregion

//endregion

//region Configurations Api
Future<void> getAppConfigurations(
    {bool isCurrentLocation = false, double? lat, double? long}) async {
  DateTime currentTimeStamp = DateTime.timestamp();
  DateTime lastSyncedTimeStamp = DateTime.fromMillisecondsSinceEpoch(
      getIntAsync(LAST_APP_CONFIGURATION_SYNCED_TIME));
  lastSyncedTimeStamp = lastSyncedTimeStamp.add(Duration(minutes: 5));

  if (lastSyncedTimeStamp.isAfter(currentTimeStamp)) {
    _log('App Configurations was synced recently');
  } else {
    // Utilisation de valeurs par défaut au lieu de l'appel API
    // TODO: Implémenter l'endpoint /api/configurations sur votre backend si vous avez besoin de configs dynamiques
    await setDefaultAppConfigurations();
    await setValue(LAST_APP_CONFIGURATION_SYNCED_TIME,
        DateTime.timestamp().millisecondsSinceEpoch);
  }
}

//endregion

Future<num> getUserWalletBalance() async {
  try {
    var res = WalletResponse.fromJson(await handleResponse(
        await buildHttpResponse('user-wallet-balance',
            method: HttpMethodType.GET)));

    return res.balance.validate();
  } catch (e) {
    appStore.setLoading(false);
    _log(e);
    return appStore.userWalletAmount;
  }
}

//endregion

//endregion

//region Category Api

//endregion

//endregion

//endregion

Future<BaseResponseModel> handymanRating(Map request) async {
  return BaseResponseModel.fromJson(await handleResponse(
      await buildHttpResponse('save-handyman-rating',
          request: request, method: HttpMethodType.POST)));
}
//endregion

Future<List<BookingStatusResponse>> bookingStatus(
    {required List<BookingStatusResponse> list}) async {
  Iterable res = await (handleResponse(
      await buildHttpResponse('booking-status', method: HttpMethodType.GET)));
  list = res.map((e) => BookingStatusResponse.fromJson(e)).toList();
  cachedBookingStatusDropdown = list;

  return list.validate();
}
//endregion

//endregion

//region Notification Api
/// GET /api/notifications - Historique des notifications Mison (+ non lues)
String get _notificationsCacheKey => 'mison_notifications_cache_${appStore.userId}';

/// [offlineFallback] : hors ligne, la dernière liste enregistrée (`fromCache`).
Future<MisonNotificationResponse> getMisonNotifications({bool offlineFallback = false}) async {
  try {
    final response = await buildHttpResponse('notifications', method: HttpMethodType.GET);
    final body = await handleResponse(response);
    final res = MisonNotificationResponse.fromJson(body);
    setValue(_notificationsCacheKey, jsonEncode(body), print: false);
    appStore.setUnreadCount(res.unreadCount);
    return res;
  } catch (e) {
    if (offlineFallback && isOfflineError(e)) {
      final saved = getStringAsync(_notificationsCacheKey);
      if (saved.isNotEmpty) {
        try {
          return MisonNotificationResponse.fromJson(jsonDecode(saved) as Map<String, dynamic>, fromCache: true);
        } catch (_) {}
      }
    }
    rethrow;
  }
}

/// POST /api/chat/messages/<id>/opened : notification d'un message de
/// l'équipe ouverte (suivi « ouvert » des messages groupés du back-office).
Future<void> markChatMessageOpened(String messageId) async {
  if (messageId.isEmpty) return;
  try {
    await buildHttpResponse('chat/messages/$messageId/opened', method: HttpMethodType.POST, request: {});
  } catch (_) {}
}

/// POST /api/notifications/read - Marque une notification ([id]) ou toutes comme lues
Future<void> markMisonNotificationsRead({String? id}) async {
  final response = await buildHttpResponse(
    'notifications/read',
    method: HttpMethodType.POST,
    request: id != null ? {'id': id} : {},
  );
  await handleResponse(response);
}

//endregion

//endregion

//endregion

Future<BaseResponseModel> addWishList(request) async {
  return BaseResponseModel.fromJson(await handleResponse(
      await buildHttpResponse('save-favourite',
          method: HttpMethodType.POST, request: request)));
}

Future<BaseResponseModel> removeWishList(request) async {
  return BaseResponseModel.fromJson(await handleResponse(
      await buildHttpResponse('delete-favourite',
          method: HttpMethodType.POST, request: request)));
}

//endregion

//endregion

//endregion

//region Get My post job

//endregion

//endregion

//endregion

//endregion

//endregion

//endregion
// region Loyalty
Future<BaseResponseModel> checkReferralCode(String referralCode) async {
  String encodedCode = Uri.encodeComponent(referralCode.trim());
  return BaseResponseModel.fromJson(await handleResponse(
      await buildHttpResponse('check-referral?referral_code=$encodedCode',
          method: HttpMethodType.POST)));
}

//endregion

// region Mison API - Orders & Services
// Documentation: BACKEND_API_README.md
// Base URL: https://api.mison.app/api/

/// GET /api/services - Liste des services disponibles
MisonServicesResponse? _cachedServices;
DateTime? _servicesCachedAt;

/// Dernière liste reçue, gardée sur le téléphone : affichée hors connexion
/// (les images suivent, via le cache disque de CachedNetworkImage).
const _kServicesCacheKey = 'mison_services_cache';

/// GET /api/banners - Images du carrousel de l'accueil (réglées dans le
/// back-office) : [{id, title, image_url, service_id}].
const _kHomeBannersCacheKey = 'mison_home_banners_cache';

List<Map<String, dynamic>> _bannersFrom(dynamic body) =>
    ((body as Map)['data'] as List? ?? []).whereType<Map>().map((b) => b.cast<String, dynamic>()).toList();

/// Images du carrousel. La liste reçue est enregistrée sur le téléphone : à
/// la prochaine ouverture (même hors connexion), [getSavedHomeBanners] la
/// rend tout de suite, et les images viennent du cache disque.
Future<List<Map<String, dynamic>>> getHomeBanners() async {
  final res = await handleResponse(await buildHttpResponse('banners', method: HttpMethodType.GET));
  final banners = _bannersFrom(res);
  if (banners.isNotEmpty) setValue(_kHomeBannersCacheKey, jsonEncode(res));
  return banners;
}

/// Dernière liste du carrousel enregistrée (vide si aucune).
List<Map<String, dynamic>> getSavedHomeBanners() {
  final saved = getStringAsync(_kHomeBannersCacheKey);
  if (saved.isEmpty) return [];
  try {
    return _bannersFrom(jsonDecode(saved));
  } catch (_) {
    return [];
  }
}

/// Prestataires de la carte (onglet Service), autour de [lat]/[lng]. Position
/// approximative (quelques centaines de mètres), décalée par le serveur.
/// [serviceId] : seulement les ouvriers de ce service.
Future<List<Map<String, dynamic>>> getArtisansMap({
  double? lat,
  double? lng,
  int radiusKm = 30,
  String? serviceId,
}) async {
  final params = [
    if (lat != null && lng != null) ...['lat=$lat', 'lng=$lng', 'radius_km=$radiusKm'],
    if (serviceId != null) 'service_id=$serviceId',
  ];
  final query = params.isEmpty ? '' : '?${params.join('&')}';
  final res = await handleResponse(await buildHttpResponse('artisans/map$query', method: HttpMethodType.GET));
  return ((res as Map)['data'] as List? ?? []).whereType<Map>().map((a) => a.cast<String, dynamic>()).toList();
}

Future<MisonServicesResponse> getMisonServices({bool forceRefresh = false}) async {
  final now = DateTime.now();
  if (!forceRefresh &&
      _cachedServices != null &&
      _servicesCachedAt != null &&
      now.difference(_servicesCachedAt!) < const Duration(minutes: 10)) {
    return _cachedServices!;
  }
  try {
    final response = await buildHttpResponse('services', method: HttpMethodType.GET);
    final body = await handleResponse(response);
    _cachedServices = MisonServicesResponse.fromJson(body);
    _servicesCachedAt = now;
    if ((_cachedServices!.data ?? []).isNotEmpty) setValue(_kServicesCacheKey, jsonEncode(body));
    return _cachedServices!;
  } catch (e) {
    if (_cachedServices != null) return _cachedServices!;
    // Hors connexion (ou serveur injoignable) : la liste enregistrée.
    final saved = getStringAsync(_kServicesCacheKey);
    if (saved.isNotEmpty) {
      try {
        _cachedServices = MisonServicesResponse.fromJson(jsonDecode(saved) as Map<String, dynamic>);
        return _cachedServices!;
      } catch (_) {}
    }
    throw e;
  }
}

/// GET /api/orders - Liste des commandes du client authentifié
/// @param status - Filtre optionnel: PENDING, ASSIGNED, ACCEPTED, IN_PROGRESS, COMPLETED, CANCELLED, REJECTED
/// Commande terminée ou annulée : ses messages sont supprimés sur le serveur,
/// et leur copie enregistrée sur le téléphone (hors ligne) aussi.
void _forgetClosedChats(List<MisonOrder> orders) {
  final prefix = 'mison_chat_cache_${appStore.userId}_';
  final open = orders.where((o) => o.id != null && o.canChat).map((o) => '$prefix${o.id}').toSet();
  for (final key in sharedPreferences.getKeys().where((k) => k.startsWith(prefix)).toList()) {
    if (!key.endsWith('_support') && !open.contains(key)) removeKey(key);
  }
}

/// Dernière liste complète des commandes, enregistrée par compte.
String get _ordersCacheKey => 'mison_orders_cache_${appStore.userId}';

/// [offlineFallback] : hors ligne, rend la dernière liste enregistrée
/// (`fromCache` vrai) au lieu d'une erreur. Réservé à l'affichage (« Mes
/// réservations ») : les rappels et l'accueil prestataire restent sur le serveur.
Future<MisonOrderResponse> getMisonOrders({String? status, bool offlineFallback = false}) async {
  final full = status == null || status.isEmpty;
  try {
    String endpoint = 'orders';
    if (!full) {
      endpoint += '?status=$status';
    }
    final response = await buildHttpResponse(endpoint, method: HttpMethodType.GET);
    final body = await handleResponse(response);
    final result = MisonOrderResponse.fromJson(body);
    if (full) {
      // Prestataire : rappel « Commencer » tant qu'il est arrivé sans commencer
      // (liste complète seulement, pour retirer aussi les rappels périmés).
      StartReminder.syncOrders(result.data ?? []);
      setValue(_ordersCacheKey, jsonEncode(body), print: false);
      _forgetClosedChats(result.data ?? []);
      // 3 commandes passées (client) ou terminées (ouvrier) : noter l'app.
      AppReviewPrompt.maybeAsk(result.data ?? []);
    }
    return result;
  } catch (e) {
    if (offlineFallback && full && isOfflineError(e)) {
      final saved = getStringAsync(_ordersCacheKey);
      if (saved.isNotEmpty) {
        try {
          return MisonOrderResponse.fromJson(jsonDecode(saved) as Map<String, dynamic>)..fromCache = true;
        } catch (_) {}
      }
    }
    rethrow;
  }
}

/// GET /api/orders/{id} - Détails d'une commande spécifique
/// GET / POST /api/artisans/availability — bouton « Disponible / Indisponible »
/// de l'accueil du prestataire. Retourne l'état enregistré sur le serveur.
Future<bool> getArtisanAvailability() async {
  final body = await handleResponse(await buildHttpResponse('artisans/availability', method: HttpMethodType.GET));
  return body['data']?['is_available'] != false;
}

Future<bool> setArtisanAvailability(bool isAvailable) async {
  final body = await handleResponse(await buildHttpResponse(
    'artisans/availability',
    request: {'is_available': isAvailable},
    method: HttpMethodType.POST,
  ));
  _orderChanged(); // commandes disponibles affichées / masquées
  return body['data']?['is_available'] != false;
}

/// POST /api/artisans/location — position du prestataire libre (app ouverte),
/// affichée aux clients qui cherchent un prestataire.
Future<void> postArtisanLocation(double latitude, double longitude) async {
  final response = await buildHttpResponse(
    'artisans/location',
    request: {'latitude': latitude, 'longitude': longitude},
    method: HttpMethodType.POST,
  );
  // 204 : position enregistrée, réponse vide (pas de JSON à lire).
  if (response.statusCode == 204) return;
  await handleResponse(response);
}

/// GET /api/orders/{id}/nearby-artisans — écran de recherche du client :
/// positions approximatives des prestataires disponibles autour de lui.
Future<Map<String, dynamic>> getOrderNearbyArtisans(String orderId) async {
  final response = await buildHttpResponse('orders/$orderId/nearby-artisans', method: HttpMethodType.GET);
  final body = await handleResponse(response);
  return (body is Map && body['data'] is Map) ? Map<String, dynamic>.from(body['data']) : <String, dynamic>{};
}

/// Action réussie sur une commande (bouton) : toutes les pages ouvertes
/// (détail, « Mes commandes », pages et accueil du prestataire) se mettent à
/// jour tout de suite, sans attendre la notification ni l'actualisation
/// automatique. [orderId] null : toutes les commandes sont concernées.
void _orderChanged([String? orderId]) => OrderEvents.emit(orderId);

/// Avis laissés par les clients sur un prestataire.
/// GET /api/artisans/{id}/reviews → { average_rating, total_reviews, reviews: [...] }
Future<Map<String, dynamic>> getArtisanReviews(String artisanId) async {
  final res = await handleResponse(
      await buildHttpResponse('artisans/$artisanId/reviews', method: HttpMethodType.GET));
  return ((res as Map)['data'] as Map?)?.cast<String, dynamic>() ?? {};
}

/// Signale l'avis laissé sur la commande [orderId] : il disparaît pour moi et
/// l'équipe Mison est prévenue.
Future<void> reportArtisanReview(String artisanId, String orderId, {required String reason}) async {
  await handleResponse(await buildHttpResponse(
    'artisans/$artisanId/reviews/$orderId/report',
    request: {'reason': reason},
    method: HttpMethodType.POST,
  ));
}

Future<MisonOrderDetailResponse> getMisonOrderDetail(String orderId) async {
  try {
    final response = await buildHttpResponse('orders/$orderId', method: HttpMethodType.GET);
    final result = MisonOrderDetailResponse.fromJson(await handleResponse(response));
    StartReminder.syncOrder(result.data);
    return result;
  } catch (e) {
    throw e;
  }
}

/// POST /api/orders/{id}/cancel - Annuler une commande
/// [reason] : motif facultatif choisi par le client (envoyé seulement s'il est renseigné).
Future<void> cancelMisonOrder(String orderId, {String? reason}) async {
  try {
    final response = await buildHttpResponse(
      'orders/$orderId/cancel',
      method: HttpMethodType.POST,
      request: (reason != null && reason.isNotEmpty) ? {'reason': reason} : null,
    );
    await handleResponse(response);
    _orderChanged(orderId);
  } catch (e) {
    throw e;
  }
}

/// POST /api/orders/{id}/change-artisan - Le client écarte l'ouvrier affecté :
/// la recherche repart pour la même commande.
Future<void> changeOrderArtisan(String orderId) async {
  await handleResponse(await buildHttpResponse('orders/$orderId/change-artisan', method: HttpMethodType.POST));
  _orderChanged(orderId);
}

/// POST /api/auth/fcm-token - Enregistrer le token FCM de l'appareil
/// Le backend utilise ce token pour envoyer des notifications push ciblées
Future<void> saveFcmTokenToBackend(String fcmToken) async {
  try {
    await buildHttpResponse(
      'auth/fcm-token',
      method: HttpMethodType.POST,
      request: {'fcm_token': fcmToken},
    );
  } catch (e) {
    _log('saveFcmToken error: $e');
  }
}

/// POST /api/orders - Créer une nouvelle commande
/// @param request - Contient service (UUID), description, service_date (ISO8601), service_address
Future<MisonOrderDetailResponse> createMisonOrder(MisonCreateOrderRequest request) async {
  try {
    final response = await buildHttpResponse(
      'orders',
      request: request.toJson(),
      method: HttpMethodType.POST,
    );
    final created = MisonOrderDetailResponse.fromJson(await handleResponse(response));
    _orderChanged(created.data?.id);
    return created;
  } catch (e) {
    throw e;
  }
}

/// POST /api/orders/{id}/accept - Artisan accepte une commande (PENDING → ACCEPTED)
Future<MisonActionResponse> artisanAcceptOrder(String orderId) async {
  try {
    final response = await buildHttpResponse(
      'orders/$orderId/accept',
      method: HttpMethodType.POST,
    );
    final result = MisonActionResponse.fromJson(await handleResponse(response));
    _orderChanged(orderId);
    // Message audio à écouter obligatoirement juste après l'acceptation,
    // puis la page de la commande.
    Future.delayed(const Duration(milliseconds: 300), () => showAfterAcceptAudioThenOrder(orderId));
    return result;
  } catch (e) {
    throw e;
  }
}

/// POST /api/orders/{id}/artisan-decision - Décision de l'artisan sur une commande (REJECT)
Future<MisonActionResponse> artisanDecisionMisonOrder(String orderId, String decision) async {
  try {
    final request = MisonArtisanDecisionRequest(decision: decision);
    final response = await buildHttpResponse(
      'orders/$orderId/artisan-decision',
      request: request.toJson(),
      method: HttpMethodType.POST,
    );
    final result = MisonActionResponse.fromJson(await handleResponse(response));
    _orderChanged(orderId);
    return result;
  } catch (e) {
    throw e;
  }
}

/// POST /api/orders/{id}/rate-client - L'ouvrier note le client (fin de prestation).
/// Le client ne voit pas cette note ; l'équipe MISON la voit.
Future<MisonActionResponse> rateMisonClient(String orderId, int rating, String review) async {
  final request = MisonRateOrderRequest(rating: rating, review: review);
  final response = await buildHttpResponse(
    'orders/$orderId/rate-client',
    request: request.toJson(),
    method: HttpMethodType.POST,
  );
  final result = MisonActionResponse.fromJson(await handleResponse(response));
  _orderChanged(orderId);
  return result;
}

/// POST /api/orders/{id}/rate - Noter une commande complétée
/// @param orderId - UUID de la commande
/// @param rating - Note de 1 à 5
/// @param review - Commentaire libre, facultatif (peut être vide)
Future<MisonActionResponse> rateMisonOrder(String orderId, int rating, String review) async {
  try {
    final request = MisonRateOrderRequest(rating: rating, review: review);
    final response = await buildHttpResponse(
      'orders/$orderId/rate',
      request: request.toJson(),
      method: HttpMethodType.POST,
    );
    final result = MisonActionResponse.fromJson(await handleResponse(response));
    _orderChanged(orderId);
    return result;
  } catch (e) {
    throw e;
  }
}

/// GET /api/worker-requests - Liste des demandes d'ouvrier du client authentifié
Future<MisonWorkerRequestResponse> getWorkerRequests() async {
  try {
    final response = await buildHttpResponse('worker-requests', method: HttpMethodType.GET);
    return MisonWorkerRequestResponse.fromJson(await handleResponse(response));
  } catch (e) {
    throw e;
  }
}

/// POST /api/worker-requests/{id}/cancel - Annuler une demande d'ouvrier
Future<void> cancelWorkerRequest(String requestId) async {
  try {
    final response = await buildHttpResponse('worker-requests/$requestId/cancel', method: HttpMethodType.POST);
    await handleResponse(response);
    _orderChanged();
  } catch (e) {
    throw e;
  }
}

/// POST /api/worker-requests - Créer une demande d'ouvrier
Future<MisonOrderDetailResponse> createWorkerRequest(MisonWorkerRequestModel request) async {
  try {
    final response = await buildHttpResponse(
      'worker-requests',
      request: request.toJson(),
      method: HttpMethodType.POST,
    );
    _log('createWorkerRequest → ${request.toJson()}');
    final res = MisonOrderDetailResponse.fromJson(await handleResponse(response));
    _log('createWorkerRequest ← ${res.message}');
    _orderChanged();
    return res;
  } catch (e) {
    throw e;
  }
}

/// POST /api/orders/{id}/request-invoice - Demande de facture : postée dans le
/// chat support du client, qui y recevra la facture.
Future<MisonActionResponse> requestOrderInvoice(String orderId) async {
  final response = await buildHttpResponse('orders/$orderId/request-invoice', method: HttpMethodType.POST);
  return MisonActionResponse.fromJson(await handleResponse(response));
}

/// POST /api/orders/{id}/call-log - Fin d'un appel (envoyée par l'appelant) :
/// l'appel s'affiche dans la conversation. [outcome] : completed / missed / declined.
/// Si l'envoi échoue (réseau coupé…), la fin d'appel est gardée sur le
/// téléphone et renvoyée plus tard ([flushPendingCallLogs]).
Future<void> logOrderCall(String orderId, {required String outcome, int durationSeconds = 0}) async {
  if (!await _sendCallLog(orderId, outcome, durationSeconds)) {
    await _queueCallLog({'order_id': orderId, 'outcome': outcome, 'duration_seconds': durationSeconds});
  }
}

const _kPendingCallLogs = 'pending_call_logs';

/// true = envoyée (ou refusée définitivement par le serveur : inutile de réessayer).
Future<bool> _sendCallLog(String orderId, String outcome, int durationSeconds) async {
  try {
    final response = await buildHttpResponse('orders/$orderId/call-log',
        method: HttpMethodType.POST,
        request: {'outcome': outcome, 'duration_seconds': durationSeconds});
    if (response.statusCode >= 400 && response.statusCode < 500) return true;
    await handleResponse(response);
    return true;
  } catch (e) {
    _log('logOrderCall: $e');
    return false;
  }
}

Future<void> _queueCallLog(Map<String, dynamic> entry) async {
  try {
    final p = await SharedPreferences.getInstance();
    final list = p.getStringList(_kPendingCallLogs) ?? [];
    list.add(jsonEncode(entry));
    await p.setStringList(_kPendingCallLogs, list.length > 20 ? list.sublist(list.length - 20) : list);
  } catch (_) {}
}

bool _flushingCallLogs = false;

/// Renvoie les fins d'appel restées sur le téléphone (démarrage, retour dans l'app).
Future<void> flushPendingCallLogs() async {
  if (_flushingCallLogs) return;
  _flushingCallLogs = true;
  try {
    final p = await SharedPreferences.getInstance();
    final list = p.getStringList(_kPendingCallLogs) ?? [];
    if (list.isEmpty) return;
    await p.remove(_kPendingCallLogs);
    for (final raw in list) {
      try {
        final e = jsonDecode(raw) as Map<String, dynamic>;
        final ok = await _sendCallLog(
          e['order_id'].toString(), e['outcome'].toString(), (e['duration_seconds'] as num?)?.toInt() ?? 0);
        if (!ok) await _queueCallLog(e);
      } catch (_) {}
    }
  } catch (_) {
  } finally {
    _flushingCallLogs = false;
  }
}

/// Accord sur le prix avant le déplacement : proposer (ou contre-proposer),
/// accepter ou refuser le prix proposé par l'autre partie.
/// [materials] : matériel à acheter (facultatif), payé par le client avec la
/// prestation et reversé en entier à l'ouvrier.
Future<MisonActionResponse> proposeOrderPrice(String orderId, int price, {int? materials}) =>
    _priceAction(orderId, 'propose-price', {'price': price, if (materials != null && materials > 0) 'materials': materials});

Future<MisonActionResponse> acceptOrderPrice(String orderId) => _priceAction(orderId, 'accept-price');

Future<MisonActionResponse> declineOrderPrice(String orderId) => _priceAction(orderId, 'decline-price');

Future<MisonActionResponse> _priceAction(String orderId, String action, [Map<String, dynamic>? body]) async {
  final response = await buildHttpResponse(
    'orders/$orderId/$action',
    method: HttpMethodType.POST,
    request: body,
  );
  final result = MisonActionResponse.fromJson(await handleResponse(response));
  _orderChanged(orderId);
  return result;
}

/// POST /api/orders/{id}/depart - L'ouvrier part chez le client (mini-carte)
/// [priceOnSite] : l'ouvrier part voir avant de fixer son prix (prix sur place).
Future<MisonActionResponse> artisanDepart(String orderId, {bool priceOnSite = false}) async {
  final response = await buildHttpResponse(
    'orders/$orderId/depart',
    method: HttpMethodType.POST,
    request: priceOnSite ? {'price_on_site': true} : null,
  );
  final result = MisonActionResponse.fromJson(await handleResponse(response));
    _orderChanged(orderId);
    return result;
}

/// Position de l'ouvrier envoyée avec les étapes sur place (arrivée, début,
/// fin) : le serveur vérifie qu'il est à 50 m au plus du client. Vide si la
/// localisation est indisponible.
Future<Map<String, dynamic>> _stepPosition() async {
  try {
    Position? p;
    try {
      p = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 8)),
      );
    } catch (_) {}
    p ??= await Geolocator.getLastKnownPosition();
    if (p == null) return {};
    return {'latitude': p.latitude, 'longitude': p.longitude, 'accuracy': p.accuracy};
  } catch (_) {
    return {};
  }
}

/// POST /api/orders/{id}/arrive - L'ouvrier est arrivé chez le client
Future<MisonActionResponse> artisanArrive(String orderId) async {
  final response = await buildHttpResponse('orders/$orderId/arrive', method: HttpMethodType.POST, request: await _stepPosition());
  final result = MisonActionResponse.fromJson(await handleResponse(response));
    _orderChanged(orderId);
    return result;
}

/// POST /api/orders/{id}/start - Artisan démarre une commande (ACCEPTED → IN_PROGRESS)
Future<MisonActionResponse> artisanStartOrder(String orderId) async {
  try {
    final response = await buildHttpResponse(
      'orders/$orderId/start',
      method: HttpMethodType.POST,
      request: await _stepPosition(),
    );
    final result = MisonActionResponse.fromJson(await handleResponse(response));
    StartReminder.cancel(orderId); // prestation commencée : plus de rappel
    _orderChanged(orderId);
    return result;
  } catch (e) {
    throw e;
  }
}

/// POST /api/orders/{id}/complete - Artisan termine une commande (IN_PROGRESS → COMPLETED)
Future<MisonActionResponse> artisanCompleteOrder(String orderId) async {
  try {
    final response = await buildHttpResponse(
      'orders/$orderId/complete',
      method: HttpMethodType.POST,
      request: await _stepPosition(),
    );
    final result = MisonActionResponse.fromJson(await handleResponse(response));
    _orderChanged(orderId);
    return result;
  } catch (e) {
    throw e;
  }
}

/// GET /api/artisans - Liste des artisans disponibles
Future<MisonArtisanListResponse> getMisonArtisans() async {
  try {
    final response = await buildHttpResponse('artisans', method: HttpMethodType.GET);
    return MisonArtisanListResponse.fromJson(await handleResponse(response));
  } catch (e) {
    throw e;
  }
}

/// POST /api/orders/{id}/set-realization-fee - Le prestataire définit les frais de prestation (IN_PROGRESS → AWAITING_REALIZATION_PAYMENT)
Future<MisonActionResponse> setRealizationFee(String orderId, num amount) async {
  try {
    final response = await buildHttpResponse(
      'orders/$orderId/set-realization-fee',
      method: HttpMethodType.POST,
      request: {'realization_fee': amount, ...await _stepPosition()},
    );
    final result = MisonActionResponse.fromJson(await handleResponse(response));
    _orderChanged(orderId);
    return result;
  } catch (e) {
    throw e;
  }
}

/// POST /api/payments/checkout - Client initie un paiement Wave pour une commande
Future<MisonActionResponse> paymentCheckout(String orderId) async {
  try {
    final response = await buildHttpResponse(
      'payments/checkout',
      method: HttpMethodType.POST,
      // Wave n'accepte que des URL https : /payment/success et /payment/error
      // du back-end redirigent vers mison://payment/… pour rouvrir l'app.
      // DOMAIN_URL = le serveur que l'app utilise (dev ou prod).
      // Le back-end y ajoute ?order_id=….
      request: {
        'order_id': orderId,
        'success_url': '$DOMAIN_URL/payment/success',
        'error_url': '$DOMAIN_URL/payment/error',
      },
    );
    return MisonActionResponse.fromJson(await handleResponse(response));
  } catch (e) {
    throw e;
  }
}

/// POST /api/payments/checkout/orange - Initie un paiement Orange Money
Future<MisonActionResponse> paymentCheckoutOrange(String orderId) async {
  try {
    final response = await buildHttpResponse(
      'payments/checkout/orange',
      method: HttpMethodType.POST,
      request: {
        'order_id': orderId,
        'success_url': 'mison://payment/success?order_id=$orderId',
        'cancel_url': 'mison://payment/error?order_id=$orderId',
      },
    );
    return MisonActionResponse.fromJson(await handleResponse(response));
  } catch (e) {
    throw e;
  }
}

/// POST /api/orders/{id}/call-token - Initie ou rejoint un appel VoIP Agora
/// [notify] : false quand on rejoint un appel entrant — évite de refaire
/// sonner l'appelant.
Future<MisonCallTokenResponse> getCallToken(String orderId, {bool notify = true}) async {
  try {
    final response = await buildHttpResponse(
      'orders/$orderId/call-token',
      method: HttpMethodType.POST,
      request: {'notify': notify},
    );
    return MisonCallTokenResponse.fromJson(await handleResponse(response));
  } catch (e) {
    throw e;
  }
}

/// POST /api/chat/conversations/{id}/call - Appeler le support MISON depuis
/// la discussion : ça sonne dans le back-office.
Future<MisonCallTokenResponse> getSupportCallToken(String conversationId) async {
  final response = await buildHttpResponse('chat/conversations/$conversationId/call', method: HttpMethodType.POST);
  return MisonCallTokenResponse.fromJson(await handleResponse(response));
}

/// Renvoie le token FCM courant au backend.
/// Appelé au démarrage : un token régénéré (réinstallation, restauration,
/// mise à jour système) rend l'ancien inutilisable côté serveur.
Future<void> refreshPushTokens() async {
  try {
    final token = await FirebaseMessaging.instance.getToken();
    if (token != null && token.isNotEmpty) await saveFcmTokenToBackend(token);
  } catch (e) {
    _log('refreshPushTokens error: $e');
  }
}

/// POST /api/auth/voip-token - Token PushKit iOS
/// Nécessaire pour recevoir un appel quand l'app est fermée sur iOS.
Future<void> saveVoipTokenToBackend(String voipToken) async {
  try {
    await buildHttpResponse(
      'auth/voip-token',
      method: HttpMethodType.POST,
      request: {'voip_token': voipToken},
    );
  } catch (e) {
    _log('saveVoipToken error: $e');
  }
}

//endregion Mison API

/// Journaux de ce fichier : données sensibles toujours masquées (jetons,
/// codes, noms, numéros), voir log_redact.dart.
void _log(Object? value) => nb_log.log(redactForLog(value));


// ── Commandes payées en espèces : ce que l'ouvrier doit à MISON ─────────────

class CashDebtItem {
  final String orderId;
  final String reference;
  final String service;
  final int amount;
  final String date;
  final bool due;
  CashDebtItem.fromJson(Map json)
      : orderId = json['order_id']?.toString() ?? '',
        reference = json['reference']?.toString() ?? '',
        service = json['service']?.toString() ?? '',
        amount = int.tryParse('${json['amount']}') ?? 0,
        date = json['date']?.toString() ?? '',
        due = json['due'] == true;
}

class CashBalance {
  final int owed;
  final int due;
  final bool blocked;
  final int deadlineHour;
  final List<CashDebtItem> debts;
  CashBalance.fromJson(Map json)
      : owed = int.tryParse('${json['owed']}') ?? 0,
        due = int.tryParse('${json['due']}') ?? 0,
        blocked = json['blocked'] == true,
        deadlineHour = int.tryParse('${json['deadline_hour']}') ?? 18,
        debts = [for (final d in (json['debts'] as List? ?? [])) if (d is Map) CashDebtItem.fromJson(d)];
}

/// GET /api/payments/cash-balance
Future<CashBalance> getCashBalance() async {
  final response = await buildHttpResponse('payments/cash-balance', method: HttpMethodType.GET);
  return CashBalance.fromJson(await handleResponse(response) as Map);
}

/// POST /api/payments/cash-balance : lien de paiement du règlement
/// ([provider] : 'wave' ou 'orange').
Future<String> payCashBalance({String provider = 'wave'}) async {
  final response = await buildHttpResponse('payments/cash-balance', method: HttpMethodType.POST, request: {'provider': provider});
  final body = await handleResponse(response);
  if (body is! Map) return '';
  return (body['wave_launch_url'] ?? body['deeplink'])?.toString() ?? '';
}

/// POST /api/orders/{id}/paid-cash : le client a payé l'ouvrier en espèces.
Future<MisonActionResponse> declarePaidCash(String orderId) async {
  final response = await buildHttpResponse('orders/$orderId/paid-cash', method: HttpMethodType.POST);
  final result = MisonActionResponse.fromJson(await handleResponse(response));
  _orderChanged(orderId);
  return result;
}


// ── Offres de chantier (projets du site, côté ouvrier) ─────────────────────

/// GET /api/project-offers : offres reçues (à accepter, acceptées, récentes).
Future<List<ProjectOffer>> getProjectOffers() async {
  final res = await handleResponse(await buildHttpResponse('project-offers', method: HttpMethodType.GET));
  final list = (res is Map ? res['data'] : null) as List? ?? [];
  return list.map((e) => ProjectOffer.fromJson(Map<String, dynamic>.from(e as Map))).toList();
}

/// POST /api/project-offers/{id}/withdraw : l'ouvrier se désiste, sa place
/// redevient disponible pour les autres.
Future<ProjectOffer> withdrawProjectOffer(String offerId) => _projectOfferAction(offerId, 'withdraw');

Future<ProjectOffer> _projectOfferAction(String offerId, String action) async {
  final response = await buildHttpResponse(
    'project-offers/$offerId/$action',
    method: HttpMethodType.POST,
  );
  if (response.statusCode == 409) {
    String message = "Cette offre n'est plus disponible.";
    try {
      final body = jsonDecode(response.body);
      if (body is Map && body['message'] != null) message = body['message'].toString();
    } catch (_) {}
    throw message;
  }
  final res = await handleResponse(response);
  return ProjectOffer.fromJson(Map<String, dynamic>.from((res as Map)['data'] as Map));
}
