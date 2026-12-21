import 'package:booking_system_flutter/component/mison_offline_banner.dart';
import 'package:booking_system_flutter/utils/auto_refresh_mixin.dart';
import 'package:booking_system_flutter/component/unread_badge.dart';
import 'package:booking_system_flutter/services/chat_unread_store.dart';
import 'package:booking_system_flutter/utils/image_cache_key.dart';
import 'package:booking_system_flutter/component/app_empty_state.dart';
import 'package:booking_system_flutter/component/loader_widget.dart';
import 'package:booking_system_flutter/component/mison_app_bar.dart';
import 'package:booking_system_flutter/main.dart';
import 'package:booking_system_flutter/model/mison_order_model.dart';
import 'package:booking_system_flutter/network/rest_apis.dart';
import 'package:booking_system_flutter/screens/chat/mison_order_chat_screen.dart';
import 'package:booking_system_flutter/network/network_utils.dart';
import 'package:booking_system_flutter/screens/support_chat/support_chat_screen.dart';
import 'package:booking_system_flutter/utils/colors.dart';
import 'package:booking_system_flutter/utils/constant.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:nb_utils/nb_utils.dart';

/// Discussions de l'utilisateur : une par commande ayant un ouvrier rattaché,
/// et en tête la conversation avec le support MISON dès qu'elle a un message
/// (message de l'équipe compris). Ouvre le chat temps réel (WebSocket).
class ChatListScreen extends StatefulWidget {
  @override
  _ChatListScreenState createState() => _ChatListScreenState();
}

class _ChatListScreenState extends State<ChatListScreen> with AutoRefreshMixin {
  late Future<MisonOrderResponse> _future;

  bool get _isProvider => appStore.userType == USER_TYPE_PROVIDER;

  @override
  void initState() {
    super.initState();
    _load();
    startAutoRefresh(); // commande acceptée / terminée : la liste suit
  }

  @override
  void dispose() {
    stopAutoRefresh();
    super.dispose();
  }

  /// Liste affichée depuis le téléphone (pas de réseau).
  bool _offline = false;

  /// Dernier message de la conversation avec le support (null : aucune).
  Map<String, dynamic>? _supportLast;

  /// Conversation support la plus récente ayant un message. Sans réseau :
  /// on garde la dernière connue.
  Future<void> _fetchSupport() async {
    try {
      final data = await handleResponse(
        await buildHttpResponse('chat/conversations', method: HttpMethodType.GET),
      );
      if (data is! List) return;
      Map<String, dynamic>? last;
      for (final c in data) {
        if (c is Map && c['kind'] == 'support' && c['last_message'] is Map) {
          final m = Map<String, dynamic>.from(c['last_message'] as Map);
          if (last == null || (m['created_at'] ?? '').toString().compareTo((last['created_at'] ?? '').toString()) > 0) {
            last = m;
          }
        }
      }
      if (mounted) setState(() => _supportLast = last);
    } catch (_) {}
  }

  Future<void> _openSupport() async {
    await const SupportChatScreen().launch(context);
    ChatUnreadStore.refresh();
    if (mounted) setState(_load);
  }

  @override
  Future<void> onAutoRefresh() async {
    _fetchSupport();
    final res = await _fetch();
    ChatUnreadStore.refresh();
    if (mounted) setState(() { _future = Future.value(res); });
  }

  void _load() {
    _future = _fetch();
    _fetchSupport();
    ChatUnreadStore.refresh();
  }

  Future<MisonOrderResponse> _fetch() async {
    final res = await getMisonOrders(offlineFallback: true);
    if (mounted && _offline != res.fromCache) setState(() => _offline = res.fromCache);
    return res;
  }

  /// Nom de l'interlocuteur : l'ouvrier pour un client, le client pour un ouvrier.
  String _peerName(MisonOrder o) {
    final name = _isProvider ? o.client?.fullName : o.artisan?.fullName;
    if (name != null && name.isNotEmpty) return name;
    return _isProvider ? 'Client' : 'Ouvrier';
  }

  Future<void> _openChat(MisonOrder o) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => MisonOrderChatScreen(orderId: o.id!, peerName: _peerName(o)),
      ),
    );
    if (mounted) setState(_load);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: const MisonAppBar(title: 'Discussions'),
      body: Column(children: [
        if (_offline) const MisonOfflineBanner(),
        Expanded(child: FutureBuilder<MisonOrderResponse>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return Center(child: LoaderWidget(colors: const [kMisonDark, kMisonGold]));
          }
          if (snap.hasError) {
            return AppEmptyState(
              type: AppEmptyStateType.error,
              title: snap.error.toString(),
              retryLabel: language.reload,
              onRetry: () => setState(_load),
            );
          }

          // Commandes où un ouvrier est rattaché : le chat est ouvert
          final chats = (snap.data?.data ?? [])
              .where((o) => o.id != null && o.canChat)
              .toList();

          final support = _supportLast;
          return RefreshIndicator(
            color: kMisonGold,
            onRefresh: () async {
              setState(_load);
              await _future;
            },
            child: chats.isEmpty && support == null
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      SizedBox(height: context.height() * 0.1),
                      AppEmptyState(
                        type: AppEmptyStateType.empty,
                        title: 'Aucune discussion',
                        subtitle: _isProvider
                            ? 'Vos échanges avec les clients apparaîtront ici dès que vous acceptez une commande.'
                            : 'Vos échanges avec les ouvriers apparaîtront ici dès qu\'un ouvrier accepte votre commande.',
                      ),
                    ],
                  )
                : ListView.separated(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                    itemCount: chats.length + (support != null ? 1 : 0),
                    separatorBuilder: (_, __) => 10.height,
                    // Pastille du nombre de messages non lus, comme WhatsApp.
                    itemBuilder: (_, index) {
                      // Support MISON toujours en tête.
                      if (support != null && index == 0) {
                        return ValueListenableBuilder<int>(
                          valueListenable: ChatUnreadStore.support,
                          builder: (_, unread, __) => _SupportTile(
                            last: support,
                            unread: unread,
                            onTap: _openSupport,
                          ),
                        );
                      }
                      final i = index - (support != null ? 1 : 0);
                      return ValueListenableBuilder<Map<String, int>>(
                        valueListenable: ChatUnreadStore.byOrder,
                        builder: (_, unread, __) => _ChatTile(
                          order: chats[i],
                          peerName: _peerName(chats[i]),
                          peerPhoto: _isProvider ? null : chats[i].artisan?.profilePictureUrl,
                          unread: unread[chats[i].id] ?? 0,
                          onTap: () => _openChat(chats[i]),
                        ),
                      );
                    },
                  ),
          );
        },
        )),
      ]),
    );
  }
}

class _ChatTile extends StatelessWidget {
  final MisonOrder order;
  final String peerName;
  final String? peerPhoto;
  final int unread;
  final VoidCallback onTap;

  const _ChatTile({
    required this.order,
    required this.peerName,
    required this.peerPhoto,
    required this.onTap,
    this.unread = 0,
  });

  String get _statusLabel {
    switch (order.status?.trim().toUpperCase()) {
      case 'ASSIGNED':                     return 'Ouvrier proposé';
      case 'ACCEPTED':                     return 'Ouvrier trouvé';
      case 'AWAITING_TRAVEL_PAYMENT':      return 'Paiement du déplacement';
      case 'IN_PROGRESS':                  return 'Intervention en cours';
      case 'AWAITING_REALIZATION_PAYMENT': return 'Paiement de la prestation';
      default:                             return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final initial = peerName.isNotEmpty ? peerName[0].toUpperCase() : '?';

    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            // Avatar : photo de l'ouvrier, sinon initiale sur fond doré
            Container(
              width: 50,
              height: 50,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: kMisonGold.withValues(alpha: 0.15),
              ),
              clipBehavior: Clip.antiAlias,
              child: (peerPhoto != null && peerPhoto!.isNotEmpty)
                  ? CachedNetworkImage(
                      imageUrl: peerPhoto!,
                      cacheKey: imageCacheKey(peerPhoto!),
                      fit: BoxFit.cover,
                      errorWidget: (_, __, ___) => _initial(initial),
                    )
                  : _initial(initial),
            ),
            14.width,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(peerName,
                      style: boldTextStyle(size: unread > 0 ? 17 : 16, color: kMisonDark),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                  3.height,
                  Text(order.service?.name ?? 'Commande',
                      style: secondaryTextStyle(size: 14),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                  if (_statusLabel.isNotEmpty) ...[
                    3.height,
                    Text(_statusLabel,
                        style: boldTextStyle(size: 12, color: kMisonGold)),
                  ],
                ],
              ),
            ),
            8.width,
            // Messages non lus : pastille avec le nombre ; sinon icône de chat.
            if (unread > 0)
              UnreadCountBubble(count: unread)
            else
              Container(
                width: 38,
                height: 38,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  color: kMisonGold,
                ),
                child: const Icon(Icons.chat_bubble_outline_rounded,
                    color: Colors.white, size: 18),
              ),
          ],
        ),
      ),
    );
  }

  Widget _initial(String initial) => Center(
        child: Text(initial, style: boldTextStyle(size: 20, color: kMisonGold)),
      );
}

/// Conversation avec le support MISON, en tête des discussions : logo,
/// aperçu du dernier message, pastille des non lus.
class _SupportTile extends StatelessWidget {
  final Map<String, dynamic> last;
  final int unread;
  final VoidCallback onTap;

  const _SupportTile({required this.last, required this.unread, required this.onTap});

  String get _preview {
    final mine = last['sender_id']?.toString() == appStore.userId.toString();
    final String text;
    switch (last['message_type']?.toString()) {
      case 'image':
        text = 'Photo';
        break;
      case 'video':
        text = 'Vidéo';
        break;
      case 'audio':
        text = 'Message vocal';
        break;
      case 'call':
        text = 'Appel';
        break;
      case 'document':
        text = 'Document PDF';
        break;
      default:
        text = (last['content'] ?? '').toString().replaceAll('\n', ' ');
    }
    return mine ? 'Vous : $text' : text;
  }

  IconData? get _icon {
    switch (last['message_type']?.toString()) {
      case 'image':
        return Icons.camera_alt_rounded;
      case 'video':
        return Icons.videocam_rounded;
      case 'audio':
        return Icons.mic_rounded;
      case 'call':
        return Icons.call_rounded;
      case 'document':
        return Icons.picture_as_pdf_outlined;
      default:
        return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: kMisonGold.withValues(alpha: 0.35)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            // Photo du support : le « M » de MISON sur fond blanc, cerclé d'or
            // (le logo complet, carré et avec son fond, était illisible en rond).
            Container(
              width: 52,
              height: 52,
              padding: const EdgeInsets.fromLTRB(11, 12, 11, 10),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white,
                border: Border.all(color: kMisonGold, width: 1.5),
              ),
              child: Image.asset('assets/logo/logo_symbol.png', fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const Icon(Icons.support_agent_rounded, color: kMisonGold)),
            ),
            14.width,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Support MISON',
                      style: boldTextStyle(size: unread > 0 ? 17 : 16, color: kMisonDark),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                  3.height,
                  Row(
                    children: [
                      if (_icon != null) ...[
                        Icon(_icon, size: 15, color: appTextSecondaryColor),
                        4.width,
                      ],
                      Expanded(
                        child: Text(_preview,
                            style: unread > 0
                                ? boldTextStyle(size: 14, color: kMisonDark)
                                : secondaryTextStyle(size: 14),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            8.width,
            if (unread > 0)
              UnreadCountBubble(count: unread)
            else
              Container(
                width: 38,
                height: 38,
                decoration: const BoxDecoration(shape: BoxShape.circle, color: kMisonGold),
                child: const Icon(Icons.support_agent_rounded, color: Colors.white, size: 20),
              ),
          ],
        ),
      ),
    );
  }
}
