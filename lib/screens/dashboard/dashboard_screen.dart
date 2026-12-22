import 'package:booking_system_flutter/utils/client_order_lock.dart';
import 'package:booking_system_flutter/component/mandatory_audio_dialog.dart' show showOpeningAudio;
import 'package:booking_system_flutter/component/opening_popup.dart';
import 'package:booking_system_flutter/component/unread_badge.dart';
import 'package:booking_system_flutter/services/chat_unread_store.dart';
import 'package:booking_system_flutter/component/mison_app_bar.dart';
import 'package:booking_system_flutter/component/dot_grid_background.dart';
import 'package:booking_system_flutter/component/image_border_component.dart';
import 'package:booking_system_flutter/main.dart';
import 'package:booking_system_flutter/screens/auth/sign_in_screen.dart';
import 'package:booking_system_flutter/screens/map/mison_artisans_map_screen.dart';
import 'package:booking_system_flutter/screens/chat/chat_list_screen.dart';
import 'package:booking_system_flutter/screens/dashboard/fragment/dashboard_fragment.dart';
import 'package:booking_system_flutter/screens/dashboard/fragment/mison_booking_fragment.dart';
import 'package:booking_system_flutter/screens/dashboard/fragment/profile_fragment.dart';
import 'package:booking_system_flutter/utils/colors.dart';
import 'package:booking_system_flutter/utils/constant.dart';
import 'package:booking_system_flutter/utils/images.dart';
import 'package:booking_system_flutter/utils/string_extensions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:booking_system_flutter/utils/app_update.dart';
import 'package:nb_utils/nb_utils.dart';

import '../../component/voice_search_component.dart';
import 'artisan_dashboard_screen.dart';

class DashboardScreen extends StatefulWidget {
  final bool? redirectToBooking;

  DashboardScreen({this.redirectToBooking});

  @override
  _DashboardScreenState createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  int currentIndex = 0;
  bool isInterNetConnect = true;

  @override
  void initState() {
    super.initState();
    ChatUnreadStore.start(); // pastilles « messages non lus »
    openColdStartAcceptedCall(); // appel décroché app fermée (iPhone et Android)
    // Prix proposé par l'ouvrier ou prestation à payer : la commande s'ouvre.
    Future.delayed(const Duration(seconds: 1), ClientOrderLock.start);
    // À l'ouverture : la note d'ouverture du back-office (client ou ouvrier),
    // s'il y en a une (les autorisations sont demandées avant, au lancement).
    // Avant : l'image en pop-up du back-office (clients), s'il y en a une.
    Future.delayed(const Duration(milliseconds: 1500), () async {
      await showOpeningPopup();
      await showOpeningAudio();
    });
    if (widget.redirectToBooking.validate(value: false)) {
      currentIndex = 1;
    }

    afterBuildCreated(() async {
      // Thème clair forcé — l'app ne suit plus le thème système.
    });

    /// Handle Firebase Notification click
    LiveStream().on(LIVESTREAM_FIREBASE, (value) {
      if (value == 3) {
        currentIndex = 3;
        setState(() {});
      }
    });

    // Firebase.initializeApp().then((value) {
    //   //When the app is in the background and opened directly from the push notification.
    //   FirebaseMessaging.onMessageOpenedApp.listen((message) async {
    //     //Handle onClick Notification
    //     log("data 1 ==> ${message.data}");
    //     handleNotificationClick(message);
    //   });
    //
    //   FirebaseMessaging.instance.getInitialMessage().then((RemoteMessage? message) {
    //     //Handle onClick Notification
    //     if (message != null) {
    //       log("data 2 ==> ${message.data}");
    //       handleNotificationClick(message);
    //     }
    //   });
    // }).catchError(onError);

    init();
  }

  void init() async {
    await 2.seconds.delay;
    // Nouvelle version (facultative) ou version trop ancienne (bloquante).
    if (mounted) checkAppUpdate(context);
  }

  @override
  void setState(fn) {
    if (mounted) super.setState(fn);
  }

  @override
  void dispose() {
    super.dispose();
    LiveStream().dispose(LIVESTREAM_FIREBASE);
  }

  @override
  Widget build(BuildContext context) {
    // Accueil prestataire seulement avec une session ouverte : déconnecté, le
    // téléphone garde le type du dernier compte, et l'accueil prestataire
    // s'affichait sans jeton (« Authentication credentials were not provided »).
    if (appStore.isLoggedIn && appStore.userType == USER_TYPE_PROVIDER) {
      return const ArtisanDashboardScreen();
    }

    return DoublePressBackWidget(
      message: language.lblBackPressMsg,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: DotGridBackground(
          child: AnimatedOpacity(
            opacity: 1,
            duration: const Duration(milliseconds: 500),
            child: [
            // Accueil Mison (les 4 accueils alternatifs du modèle ont été retirés).
            DashboardFragment(),
            Observer(
                builder: (context) => appStore.isLoggedIn
                    ? const MisonBookingFragment()
                    : const SignInScreen(isFromDashboard: true)),
            // Onglet « Notre réseau » : carte des prestataires autour du client.
            const MisonArtisansMapScreen(),
            if (appConfigurationStore.isEnableChat)
              Observer(
                  builder: (context) => appStore.isLoggedIn
                      ? ChatListScreen()
                      : const SignInScreen(isFromDashboard: true)),
            ProfileFragment(),
          ][currentIndex],
          ),
        ),
        bottomNavigationBar: NavigationBarTheme(
            data: NavigationBarThemeData(
              backgroundColor: context.scaffoldBackgroundColor,
              indicatorColor: kMisonGold.withValues(alpha: 0.15),
              labelTextStyle: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.selected)
                    ? boldTextStyle(size: 12, color: kMisonGold) // onglet actif en doré
                    : primaryTextStyle(size: 12, color: Colors.grey),
              ),
              surfaceTintColor: Colors.transparent,
              shadowColor: Colors.transparent,
            ),
            child: NavigationBar(
              selectedIndex: currentIndex,
              destinations: [
                NavigationDestination(
                  icon: ic_home.iconImage(color: appTextSecondaryColor),
                  selectedIcon: ic_home.iconImage(color: kMisonGold),
                  label: language.home,
                ),
                NavigationDestination(
                  icon: ic_ticket.iconImage(color: appTextSecondaryColor),
                  selectedIcon:
                      ic_ticket.iconImage(color: kMisonGold),
                  // Commandes passées (terminées ou annulées).
                  label: 'Historique',
                ),
                NavigationDestination(
                  icon: const Icon(Icons.map_outlined, color: appTextSecondaryColor),
                  selectedIcon: const Icon(Icons.map_rounded, color: kMisonGold),
                  label: 'Notre réseau',
                ),
                if (appConfigurationStore.isEnableChat)
                  NavigationDestination(
                    icon: UnreadBadge(
                      count: ChatUnreadStore.discussionsTotal,
                      child: ic_chat.iconImage(color: appTextSecondaryColor),
                    ),
                    selectedIcon: UnreadBadge(
                      count: ChatUnreadStore.discussionsTotal,
                      child: ic_chat.iconImage(color: kMisonGold),
                    ),
                    label: language.lblChat,
                  ),
                Observer(
                  builder: (context) {
                    return NavigationDestination(
                      icon: (appStore.isLoggedIn &&
                              appStore.userProfileImage.isNotEmpty)
                          ? IgnorePointer(
                              ignoring: true,
                              child: ImageBorder(
                                  src: appStore.userProfileImage, height: 26))
                          : ic_profile2.iconImage(color: appTextSecondaryColor),
                      selectedIcon: (appStore.isLoggedIn &&
                              appStore.userProfileImage.isNotEmpty)
                          ? IgnorePointer(
                              ignoring: true,
                              child: ImageBorder(
                                  src: appStore.userProfileImage, height: 26))
                          : ic_profile2.iconImage(color: kMisonGold),
                      label: language.profile,
                    );
                  },
                ),
              ],
              onDestinationSelected: (index) {
                currentIndex = index;
                setState(() {});
              },
            ),
          ),
        bottomSheet: Observer(builder: (context) {
          return VoiceSearchComponent().visible(appStore.isSpeechActivated);
        }),
      ),
    );
  }
}
