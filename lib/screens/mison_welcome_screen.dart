import 'package:booking_system_flutter/utils/remote_media.dart';
import 'dart:ui';
import 'package:booking_system_flutter/screens/dashboard/dashboard_screen.dart';
import 'package:booking_system_flutter/utils/constant.dart';
import 'package:booking_system_flutter/utils/images.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:nb_utils/nb_utils.dart';

/// Écran de bienvenue Mison avec image floutée et logo
/// Affiché au premier lancement de l'application
class MisonWelcomeScreen extends StatefulWidget {
  const MisonWelcomeScreen({Key? key}) : super(key: key);

  @override
  State<MisonWelcomeScreen> createState() => _MisonWelcomeScreenState();
}

class _MisonWelcomeScreenState extends State<MisonWelcomeScreen>
    with SingleTickerProviderStateMixin {
  // Même animation que l'écran de démarrage (symbole, nom, trait doré), en
  // version claire pour le fond sombre ; le bouton apparaît ensuite.
  static const Color _brandGold = Color(0xFFC49716);

  // Logo en blanc et doré sur le fond sombre, à partir des images de l'app
  // (pas de nouvelle image : un patch Shorebird n'ajoute pas d'images) :
  // le gris foncé (58, 58, 58) devient blanc, le doré reste doré.
  static const List<double> _symbolMatrix = [
    -0.3493, 0, 0, 0, 275.26, // doré (204, 153, 0)
    0, -1.0737, 0, 0, 317.27,
    0, 0, 4.3966, 0, 0,
    0, 0, 0, 1, 0,
  ];
  static const List<double> _textMatrix = [
    -0.4275, 0, 0, 0, 279.80, // doré (196, 151, 22)
    0, -1.1183, 0, 0, 319.86,
    0, 0, 6.4722, 0, -120.39,
    0, 0, 0, 1, 0,
  ];

  static Widget _light(Widget image, List<double> matrix) =>
      ColorFiltered(colorFilter: ColorFilter.matrix(matrix), child: image);
  late AnimationController _animationController;
  late Animation<double> _symbolScale;
  late Animation<double> _symbolFade;
  late Animation<double> _textFade;
  late Animation<Offset> _textSlide;
  late Animation<double> _lineWidth;
  late Animation<double> _buttonFade;

  @override
  void initState() {
    super.initState();
    _setupAnimations();
    _setStatusBar();
  }

  void _setStatusBar() {
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
      ),
    );
  }

  void _setupAnimations() {
    _animationController = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200));
    Animation<double> part(double from, double to, Curve curve) =>
        CurvedAnimation(parent: _animationController, curve: Interval(from, to, curve: curve));
    // 1) le symbole « M » grossit et apparaît
    _symbolScale = Tween<double>(begin: 0.5, end: 1).animate(part(0.0, 0.37, Curves.easeOutBack));
    _symbolFade = part(0.0, 0.25, Curves.easeIn);
    // 2) « MISON » monte en fondu
    _textFade = part(0.29, 0.57, Curves.easeOut);
    _textSlide = Tween<Offset>(begin: const Offset(0, 0.6), end: Offset.zero).animate(part(0.29, 0.61, Curves.easeOutCubic));
    // 3) un trait doré se dessine sous le nom
    _lineWidth = part(0.53, 0.82, Curves.easeInOut);
    // 4) le bouton « Commencer »
    _buttonFade = part(0.75, 1.0, Curves.easeOut);
    _animationController.forward();
  }

  @override
  void dispose() {
    _animationController.dispose();
    super.dispose();
  }

  void _onCommencer() async {
    await setValue(IS_FIRST_TIME, false);
    if (!mounted) return;
    // Accueil accessible sans compte ; la connexion est proposée pour commander.
    DashboardScreen().launch(context, isNewTask: true, pageRouteAnimation: PageRouteAnimation.Fade);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Background image
          MisonAssetImage(
            mison_welcome_bg,
            fit: BoxFit.cover,
            height: context.height(),
            width: context.width(),
            errorBuilder: (context, error, stackTrace) {
              // Fallback si l'image n'existe pas encore
              return Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      const Color(0xFF2D3436),
                      const Color(0xFF636E72),
                    ],
                  ),
                ),
              );
            },
          ),

          // Blur overlay
          BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
            child: Container(
              color: Colors.black.withValues(alpha: 0.5),
            ),
          ),

          // Content
          SafeArea(
            child: Column(
              children: [
                const Spacer(flex: 2),

                // Logo : symbole, nom et trait doré (comme au démarrage).
                FadeTransition(
                  opacity: _symbolFade,
                  child: ScaleTransition(
                    scale: _symbolScale,
                    child: _light(Image.asset('assets/logo/logo_symbol.png', width: 96), _symbolMatrix),
                  ),
                ),
                22.height,
                ClipRect(
                  child: SlideTransition(
                    position: _textSlide,
                    child: FadeTransition(
                      opacity: _textFade,
                      child: _light(Image.asset('assets/logo/logo_text.png', width: 220), _textMatrix),
                    ),
                  ),
                ),
                14.height,
                AnimatedBuilder(
                  animation: _lineWidth,
                  builder: (_, __) => Container(
                    width: 70 * _lineWidth.value,
                    height: 3,
                    decoration: BoxDecoration(color: _brandGold, borderRadius: BorderRadius.circular(2)),
                  ),
                ),

                const Spacer(flex: 3),

                // Commencer button
                AnimatedBuilder(
                  animation: _buttonFade,
                  builder: (context, child) {
                    return Opacity(
                      opacity: _buttonFade.value,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 32),
                        child: SizedBox(
                          width: double.infinity,
                          height: 56,
                          child: ElevatedButton(
                            onPressed: _onCommencer,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFFC99700),
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              elevation: 4,
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  Icons.construction,
                                  color: Colors.white,
                                  size: 22,
                                ),
                                12.width,
                                Text(
                                  'Commencer',
                                  style: boldTextStyle(
                                    size: 18,
                                    color: Colors.white,
                                  ),
                                ),
                                12.width,
                                const Icon(
                                  Icons.arrow_forward,
                                  color: Colors.white,
                                  size: 20,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),

                48.height,
              ],
            ),
          ),
        ],
      ),
    );
  }
}
