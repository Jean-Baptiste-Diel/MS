import 'package:booking_system_flutter/component/mison_app_bar.dart';
import 'package:booking_system_flutter/screens/booking/mison_order_detail_screen.dart' show MisonOrderDetailScreen;
import 'package:booking_system_flutter/network/rest_apis.dart';
import 'package:booking_system_flutter/screens/chat/mison_order_chat_screen.dart' show MisonOrderChatScreen;
import 'package:booking_system_flutter/utils/mison_call_utils.dart' show startMisonOrderCall;
import 'package:booking_system_flutter/utils/top_toast.dart';
import 'package:flutter/material.dart';
import 'package:nb_utils/nb_utils.dart';


/// Panneau « Commencer la prestation » (même style que le panneau
/// d'annulation) : un seul bouton, chargement pendant la requête. Il ne se ferme
/// pas (ni geste, ni appui à côté, ni bouton retour) : il disparaît seulement
/// quand le prestataire a appuyé sur « Oui, commencer » et que c'est enregistré. Retourne true si la prestation a démarré.
/// Panneau déjà à l'écran (ouvert depuis le détail ou à l'arrivée) : un
/// second ne s'ouvre pas par-dessus.
bool misonStartSheetOpen = false;

Future<bool> showMisonStartPrestationSheet(BuildContext context, {required String orderId}) async {
  if (misonStartSheetOpen) return false;
  misonStartSheetOpen = true;
  try {
    // Prix pas encore validé alors qu'il doit l'être (prix fixé sur place,
    // client absent, accord obligatoire) : pas de « Commencer ». La commande
    // s'ouvre à la place, sur « Entrer le prix de la prestation ».
    var clientName = '';
    try {
      final order = (await getMisonOrderDetail(orderId)).data;
      clientName = order?.client?.fullName ?? '';
      if (order != null && !order.isPriceAgreed && (order.priceAtArrival || order.priceAgreementRequired)) {
        MisonOrderDetailScreen.openOnce(navigatorKey.currentState, orderId);
        return false;
      }
    } catch (_) {
      // Pas de réseau : le panneau s'ouvre ; le serveur refusera s'il manque le prix.
    }
    if (!context.mounted) return false;
    return await _showStartSheet(context, orderId: orderId, clientName: clientName);
  } finally {
    misonStartSheetOpen = false;
  }
}

Future<bool> _showStartSheet(BuildContext context, {required String orderId, String clientName = ''}) async {
  final started = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useRootNavigator: true, // au-dessus de la barre de navigation du bas
    isDismissible: false,
    enableDrag: false,
    backgroundColor: Colors.transparent,
    builder: (_) => PopScope(canPop: false, child: _StartPrestationSheet(orderId: orderId, clientName: clientName)),
  );
  return started ?? false;
}

class _StartPrestationSheet extends StatefulWidget {
  final String orderId;
  final String clientName;
  const _StartPrestationSheet({required this.orderId, this.clientName = ''});

  @override
  State<_StartPrestationSheet> createState() => _StartPrestationSheetState();
}

class _StartPrestationSheetState extends State<_StartPrestationSheet> {
  bool _isLoading = false;

  String get _peer => widget.clientName.trim().isNotEmpty ? widget.clientName.trim() : 'Client';

  /// Arrivé mais il ne voit pas le client : il l'appelle ou lui écrit, la
  /// page reste dessous (même boutons carrés que la fiche commande).
  void _call() => startMisonOrderCall(context, orderId: widget.orderId, otherPartyName: _peer);

  void _chat() => MisonOrderChatScreen.openOnce(Navigator.of(context), widget.orderId, peerName: _peer);

  Widget _squareButton({
    required IconData icon,
    required Color background,
    required Color iconColor,
    required VoidCallback onTap,
    bool border = false,
  }) =>
      SizedBox(
        width: 52,
        height: 52,
        child: Material(
          color: background,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: border ? const BorderSide(color: kMisonGold, width: 1.5) : BorderSide.none,
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Icon(icon, color: iconColor, size: 20),
          ),
        ),
      );

  Future<void> _confirm() async {
    if (_isLoading) return;
    setState(() => _isLoading = true);
    try {
      final res = await artisanStartOrder(widget.orderId);
      if (!mounted) return;
      Navigator.pop(context, true);
      TopToast.show(message: res.message ?? 'Prestation démarrée', type: TopToastType.success);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      TopToast.show(message: e.toString(), type: TopToastType.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.cardColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.fromLTRB(20, 12, 20, MediaQuery.of(context).padding.bottom + 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            12.height, // pas de poignée : le panneau ne se ferme pas d'un geste
            Center(
              child: Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: kMisonGold.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.play_arrow_rounded, color: kMisonGold, size: 36),
              ),
            ),
            16.height,
            Text('Commencer la prestation ?',
                textAlign: TextAlign.center, style: boldTextStyle(size: 20, color: kMisonDark)),
            8.height,
            Text('Vous êtes chez le client : lancez la prestation quand vous êtes prêt.',
                textAlign: TextAlign.center, style: secondaryTextStyle(size: 14)),
            24.height,

            // Oui, commencer (chargement pendant la requête), puis appel et message
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 52,
                    child: ElevatedButton(
                      onPressed: _isLoading ? null : _confirm,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: kMisonGold,
                        disabledBackgroundColor: kMisonGold.withValues(alpha: 0.4),
                        elevation: 0,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      child: _isLoading
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5),
                            )
                          : Text('Oui, commencer', style: boldTextStyle(color: Colors.white, size: 15)),
                    ),
                  ),
                ),
                12.width,
                _squareButton(
                  icon: Icons.call_rounded,
                  background: Colors.white,
                  iconColor: kMisonGold,
                  border: true,
                  onTap: _call,
                ),
                12.width,
                _squareButton(
                  icon: Icons.chat_bubble_outline_rounded,
                  background: kMisonGold,
                  iconColor: Colors.white,
                  onTap: _chat,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
