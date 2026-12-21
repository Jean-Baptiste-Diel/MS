import 'package:booking_system_flutter/main.dart';
import 'package:booking_system_flutter/component/mison_offline_banner.dart';
import 'dart:convert';
import 'package:booking_system_flutter/utils/configs.dart' show DOMAIN_URL;
import 'package:booking_system_flutter/screens/support_chat/chat_image_viewer.dart';
import 'package:booking_system_flutter/screens/support_chat/chat_video_player.dart';
import 'package:booking_system_flutter/services/chat_unread_store.dart';
import 'package:booking_system_flutter/utils/image_pick_sizes.dart';
import 'package:booking_system_flutter/utils/image_cache_key.dart';
import 'dart:async';
import 'dart:io';

import 'package:booking_system_flutter/utils/mison_call_utils.dart';
import 'package:booking_system_flutter/component/mison_app_bar.dart';
import 'package:booking_system_flutter/component/mison_account_sheets.dart';
import 'package:booking_system_flutter/component/dot_grid_background.dart';
import 'package:booking_system_flutter/component/loader_widget.dart';
import 'package:booking_system_flutter/network/network_utils.dart';
import 'package:booking_system_flutter/services/support_chat_service.dart';
import 'package:booking_system_flutter/utils/common.dart';
import 'package:booking_system_flutter/utils/feature_flags.dart';
import 'package:booking_system_flutter/utils/order_events.dart';
import 'package:booking_system_flutter/utils/top_toast.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:nb_utils/nb_utils.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode;

import 'voice_note_player.dart';

// Délai avant de marquer un message pending comme failed
const _kSendTimeout = Duration(seconds: 10);

class SupportChatScreen extends StatefulWidget {
  /// Quand renseigné, l'écran ouvre le chat privé client ↔ ouvrier de cette
  /// commande au lieu de la conversation de support.
  final String? orderId;
  final String title;
  final String emptyTitle;
  final String emptySubtitle;
  final IconData emptyIcon;

  /// Nom de l'interlocuteur à appeler ; si renseigné (chat de commande),
  /// un bouton d'appel s'affiche en face du nom.
  final String? callPeerName;

  const SupportChatScreen({
    Key? key,
    this.orderId,
    this.title = 'Support MISON',
    this.emptyTitle = 'Démarrez la conversation',
    this.emptySubtitle = 'Notre équipe vous répondra dans les plus brefs délais.',
    this.emptyIcon = Icons.support_agent_rounded,
    this.callPeerName,
  }) : super(key: key);

  @override
  State<SupportChatScreen> createState() => _SupportChatScreenState();
}

class _SupportChatScreenState extends State<SupportChatScreen> {
  StreamSubscription<String>? _refusedSub;
  final ValueNotifier<String?> _restoreText = ValueNotifier(null);

  final SupportChatService _service = SupportChatService();
  final ScrollController _scrollController = ScrollController();

  final List<SupportChatMessage> _messages = [];
  final Map<String, Timer> _pendingTimers = {};
  StreamSubscription? _historySub;
  StreamSubscription? _newMessageSub;
  StreamSubscription? _updatedSub;
  StreamSubscription? _readSub;
  StreamSubscription? _deletedSub;
  StreamSubscription? _connectionSub;
  StreamSubscription? _errorSub;
  StreamSubscription? _closedSub;
  StreamSubscription? _blockedSub;
  StreamSubscription<String?>? _orderEventsSub;
  bool _left = false;

  bool _isConnecting = true;

  /// Pas de réseau : derniers messages enregistrés, en lecture seule.
  bool _offline = false;

  String get _cacheKey =>
      '${SupportChatMessage.cachePrefix}${appStore.userId}_${widget.orderId ?? 'support'}';

  /// Garde les 200 derniers messages envoyés (hors images en cours d'envoi).
  void _saveCache() {
    final sent = _messages.where((m) => m.status == MessageStatus.sent && m.id.isNotEmpty).toList();
    final last = sent.length > 200 ? sent.sublist(sent.length - 200) : sent;
    setValue(_cacheKey, jsonEncode(last.map((m) => m.toCacheJson()).toList()), print: false);
  }

  List<SupportChatMessage> _cachedMessages() {
    final saved = getStringAsync(_cacheKey);
    if (saved.isEmpty) return [];
    try {
      return (jsonDecode(saved) as List)
          .whereType<Map>()
          .map((m) => SupportChatMessage.fromCacheJson(m.cast<String, dynamic>()))
          .toList();
    } catch (_) {
      return [];
    }
  }
  bool _wsConnected = false;
  String? _error;

  // Reconnexion automatique : le socket peut tomber sur simple perte réseau,
  // l'utilisateur ne doit pas avoir à quitter puis rouvrir l'écran.
  Timer? _reconnectTimer;
  int _reconnectAttempt = 0;
  static const _kMaxReconnectAttempts = 5;

  @override
  void initState() {
    super.initState();
    _initChat();
    // Commande terminée pendant la discussion : elle se ferme et disparaît.
    if (widget.orderId != null) {
      _orderEventsSub = OrderEvents.stream.listen((id) {
        if (id == null || id == widget.orderId) _checkStillOpen();
      });
    }
  }

  Future<void> _initChat() async {
    setState(() {
      _isConnecting = true;
      _error = null;
      _offline = false;
      // Garder les messages failed existants pour permettre le retry
      _messages.removeWhere((m) => m.status != MessageStatus.failed && m.status != MessageStatus.refused);
    });

    try {
      // Rafraîchir le token avant tout appel pour s'assurer qu'il est valide
      await refreshToken();

      final conversationId = widget.orderId != null
          ? await _service.createOrGetOrderConversation(widget.orderId!)
          : await _service.createOrGetConversation();
      // Prestation terminée : la discussion n'existe plus pour eux. (Un
      // blocage aussi empêche d'écrire, mais la discussion reste ouverte.)
      if (widget.orderId != null && !_service.canSend && !_service.isBlocked) {
        _leaveClosedChat();
        return;
      }
      await _service.connect(conversationId);

      _historySub = _service.historyStream.listen((history) {
        setState(() {
          // Supprimer les messages serveur existants, garder les failed locaux
          _messages.removeWhere((m) => m.status != MessageStatus.failed && m.status != MessageStatus.refused);
          _messages.insertAll(0, history);
          // Trier par date
          _messages.sort((a, b) => a.createdAt.compareTo(b.createdAt));
        });
        _saveCache();
        _scrollToBottom();
      });

      // Message modifié / réaction, ou supprimé pour tout le monde.
      _updatedSub?.cancel();
      _updatedSub = _service.updatedStream.listen((msg) {
        if (!mounted) return;
        setState(() {
          for (final m in _messages) {
            if (m.id == msg.id) m.applyUpdate(msg);
          }
        });
        _saveCache();
      });
      // L'autre a lu : mes messages passent en coches bleues, « Vu ».
      _readSub?.cancel();
      _readSub = _service.readByOtherStream.listen((_) {
        if (!mounted) return;
        setState(() {
          for (final m in _messages) {
            if (m.isMe) m.isRead = true;
          }
        });
        _saveCache();
      });
      _deletedSub?.cancel();
      _deletedSub = _service.deletedStream.listen((id) {
        if (!mounted) return;
        setState(() => _messages.removeWhere((m) => m.id == id));
        _saveCache();
      });

      _newMessageSub = _service.newMessageStream.listen((msg) {
        setState(() {
          if (msg.isMe) {
            _messages.removeWhere(
              (m) => m.status == MessageStatus.pending && m.content == msg.content,
            );
          }
          final exists = msg.id.isNotEmpty && _messages.any((m) => m.id == msg.id);
          if (!exists) _messages.add(msg);
        });
        _saveCache();
        _scrollToBottom();
      });

      // Le serveur n'a pas pu traiter un message : les messages sont traités
      // dans l'ordre, c'est donc le plus ancien encore en attente qui a échoué.
      // Il passe en "échec" tout de suite (avec le bouton réessayer).
      // La prestation s'est terminée pendant la discussion : lecture seule.
      _closedSub?.cancel();
      _closedSub = _service.closedStream.listen((_) => _leaveClosedChat());
      // L'interlocuteur m'a bloqué : plus d'envoi possible.
      _blockedSub?.cancel();
      _blockedSub = _service.blockedStream.listen((_) {
        if (mounted) setState(() {});
      });

      // Numéro de téléphone refusé : pas d'« Échec · Réessayer » (réessayer
      // ne changerait rien). La bulle disparaît, le texte revient dans la
      // saisie pour être corrigé, et la raison s'affiche.
      _refusedSub?.cancel();
      _refusedSub = _service.refusedStream.listen((reason) {
        if (!mounted) return;
        final pending = _messages.where(
          (m) => m.isMe && m.status == MessageStatus.pending && !m.isImage,
        );
        if (pending.isNotEmpty) {
          final msg = pending.first;
          _pendingTimers.remove(msg.localId)?.cancel();
          // Comme un message supprimé sur WhatsApp : la bulle reste, grisée.
          setState(() => msg.status = MessageStatus.refused);
          _restoreText.value = msg.content;
        }
      });

      _errorSub?.cancel();
      _errorSub = _service.errorStream.listen((error) {
        if (!mounted) return;
        final pending = _messages.where(
          (m) => m.isMe && m.status == MessageStatus.pending && !m.isImage,
        );
        if (pending.isNotEmpty) _markFailed(pending.first.localId);
        TopToast.show(message: error, type: TopToastType.error);
      });

      // Écouter les changements d'état de connexion WS
      _connectionSub?.cancel();
      _connectionSub = _service.connectionStream.listen((connected) {
        if (!mounted) return;
        setState(() => _wsConnected = connected);
        if (connected) {
          _reconnectAttempt = 0;
          _reconnectTimer?.cancel();
        } else {
          _scheduleReconnect();
        }
      });
      _reconnectAttempt = 0;
      setState(() => _wsConnected = true);
    } catch (e) {
      if (!mounted) return;
      final cached = isOfflineError(e) ? _cachedMessages() : <SupportChatMessage>[];
      if (cached.isNotEmpty) {
        // Hors ligne : les derniers messages enregistrés, sans envoi possible.
        setState(() {
          _offline = true;
          _messages
            ..removeWhere((m) => m.status != MessageStatus.failed && m.status != MessageStatus.refused)
            ..insertAll(0, cached)
            ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
        });
        _scrollToBottom();
      } else {
        setState(() => _error = e.toString());
      }
    } finally {
      if (mounted) setState(() => _isConnecting = false);
    }
  }

  void _scheduleReconnect() {
    if (!mounted || _reconnectAttempt >= _kMaxReconnectAttempts) return;
    _reconnectTimer?.cancel();
    // Back-off progressif : 2s, 4s, 6s, 8s, 10s.
    final delay = Duration(seconds: 2 * (_reconnectAttempt + 1));
    _reconnectAttempt++;
    _reconnectTimer = Timer(delay, () async {
      if (!mounted || _service.isReady) return;
      final ok = await _service.reconnect();
      if (!mounted) return;
      if (ok) {
        setState(() => _wsConnected = true);
        _reconnectAttempt = 0;
      } else {
        _scheduleReconnect();
      }
    });
  }

  void _handleSend(String content, String messageType) {
    if (messageType == 'image') {
      _service.sendImageMessage(content);
    } else if (messageType == 'audio') {
      if (!_service.sendAudioMessage(content)) {
        TopToast.show(message: 'Note vocale non envoyée, réessayez.', type: TopToastType.error);
      }
    } else if (messageType == 'video') {
      if (!_service.sendVideoMessage(content)) {
        TopToast.show(message: 'Vidéo non envoyée, réessayez.', type: TopToastType.error);
      }
    } else {
      _sendMessage(content);
    }
  }

  void _sendMessage(String text, {String? retryLocalId}) async {
    if (text.isEmpty) return;

    // Si retry, remettre en pending
    if (retryLocalId != null) {
      setState(() {
        final idx = _messages.indexWhere((m) => m.localId == retryLocalId);
        if (idx != -1) _messages[idx].status = MessageStatus.pending;
      });
    }

    // Reconnecter automatiquement si WS fermé
    if (!_service.isReady) {
      setState(() => _wsConnected = false);
      final localId = retryLocalId ?? _addPending(text);
      final reconnected = await _service.reconnect();
      if (!reconnected) {
        _markFailed(localId);
        return;
      }
      setState(() => _wsConnected = true);
      final sent = _service.sendMessage(text);
      if (!sent) { _markFailed(localId); return; }
      _pendingTimers[localId]?.cancel();
      _pendingTimers[localId] = Timer(_kSendTimeout, () => _markFailed(localId));
      return;
    }

    final sent = _service.sendMessage(text);
    if (!sent) {
      _markFailed(retryLocalId ?? _addPending(text));
      return;
    }

    final localId = retryLocalId ?? _addPending(text);
    _pendingTimers[localId]?.cancel();
    _pendingTimers[localId] = Timer(_kSendTimeout, () => _markFailed(localId));
  }

  /// Ajoute un message optimiste, retourne son localId
  String _addPending(String content) {
    final msg = SupportChatMessage.optimistic(content);
    setState(() => _messages.add(msg));
    _scrollToBottom();
    return msg.localId;
  }


  void _markFailed(String localId) {
    _pendingTimers.remove(localId)?.cancel();
    setState(() {
      final idx = _messages.indexWhere((m) => m.localId == localId);
      if (idx != -1) _messages[idx].status = MessageStatus.failed;
    });
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  void dispose() {
    ChatUnreadStore.refresh(); // pastilles à jour en revenant à la liste
    for (final t in _pendingTimers.values) {
      t.cancel();
    }
    _reconnectTimer?.cancel();
    _historySub?.cancel();
    _newMessageSub?.cancel();
    _updatedSub?.cancel();
    _readSub?.cancel();
    _deletedSub?.cancel();
    _connectionSub?.cancel();
    _errorSub?.cancel();
    _refusedSub?.cancel();
    _restoreText.dispose();
    _closedSub?.cancel();
    _blockedSub?.cancel();
    _orderEventsSub?.cancel();
    _service.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => hideKeyboard(context),
      child: Scaffold(
        backgroundColor: Colors.transparent,
        // Logo centré + fond de la page, comme l'accueil
        appBar: MisonAppBar(
          title: widget.title,
          // Bouton d'appel en face du nom (chat d'une commande uniquement)
          titleTrailing: _canCall
              ? GestureDetector(
                  onTap: () => isStartingCall.value ? null : startMisonOrderCall(
                    context,
                    orderId: widget.orderId!,
                    otherPartyName: widget.callPeerName!,
                  ),
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: kMisonGold,
                      boxShadow: [
                        BoxShadow(
                          color: kMisonGold.withValues(alpha: 0.35),
                          blurRadius: 8,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: const Icon(Icons.call_rounded, color: Colors.white, size: 20),
                  ),
                )
              : null,
          subtitle: Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _wsConnected ? Colors.green : kMisonGold,
                ),
              ),
              4.width,
              Text(
                _wsConnected ? 'Connecté' : 'Reconnexion...',
                style: secondaryTextStyle(size: 13),
              ),
            ],
          ),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back, color: kMisonDark),
            onPressed: () => finish(context),
          ),
          actions: _isOrderChat && !_isConnecting && _error == null && !_offline
              ? [_buildModerationMenu()]
              // Support : appeler l'équipe MISON (ça sonne dans le back-office).
              : (FeatureFlags.supportCall && !_isOrderChat && !_isConnecting && _error == null && !_offline &&
                      _service.conversationId != null
                  ? [
                      IconButton(
                        tooltip: 'Appeler le support',
                        icon: const Icon(Icons.call_rounded, color: kMisonDark),
                        onPressed: () => isStartingCall.value ? null : startSupportCall(context, conversationId: _service.conversationId!),
                      ),
                    ]
                  : null),
        ),
        body: DotGridBackground(
          child: Column(
            children: [
              // Toucher le bandeau : nouvel essai de connexion.
              if (_offline)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _initChat,
                  child: const MisonOfflineBanner(),
                ),
              Expanded(child: _buildBody()),
              if (!_isConnecting && _error == null && !_offline)
                _isOrderChat && _service.isBlocked ? _buildBlockedBar() : _buildInputBar(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_isConnecting) return LoaderWidget(colors: const [kMisonDark, kMisonGold]).center();

    if (_error != null) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.wifi_off_rounded, size: 48, color: Colors.grey),
          16.height,
          Text(_error!, style: secondaryTextStyle(), textAlign: TextAlign.center),
          16.height,
          AppButton(text: 'Réessayer', color: kMisonGold, onTap: _initChat),
        ],
      ).paddingSymmetric(horizontal: 32);
    }

    if (_messages.isEmpty) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(widget.emptyIcon, size: 64, color: Colors.grey),
          16.height,
          Text(widget.emptyTitle, style: boldTextStyle()),
          8.height,
          Text(widget.emptySubtitle, style: secondaryTextStyle(), textAlign: TextAlign.center),
        ],
      ).paddingSymmetric(horizontal: 32);
    }

    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      itemCount: _messages.length,
      itemBuilder: (context, index) {
        final msg = _messages[index];
        final bubble = _buildMessageBubble(msg);
        // Premier message d'une journée : « Aujourd'hui », « Hier » ou la date.
        final previous = index > 0 ? _messages[index - 1].createdAt : null;
        if (previous != null && _sameDay(previous, msg.createdAt)) return bubble;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [_buildDaySeparator(msg.createdAt), bubble],
        );
      },
    );
  }

  bool _sameDay(DateTime a, DateTime b) {
    final x = a.toLocal(), y = b.toLocal();
    return x.year == y.year && x.month == y.month && x.day == y.day;
  }

  /// Séparateur de jour, comme WhatsApp.
  Widget _buildDaySeparator(DateTime when) {
    final day = when.toLocal();
    final now = DateTime.now();
    final String label;
    if (_sameDay(day, now)) {
      label = "Aujourd'hui";
    } else if (_sameDay(day, now.subtract(const Duration(days: 1)))) {
      label = 'Hier';
    } else if (now.difference(day).inDays < 7) {
      final d = DateFormat('EEEE', 'fr_FR').format(day);
      label = d[0].toUpperCase() + d.substring(1);
    } else {
      label = DateFormat(day.year == now.year ? 'd MMMM' : 'd MMMM y', 'fr_FR').format(day);
    }
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 10),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: Colors.grey.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(label, style: secondaryTextStyle(size: 12, weight: FontWeight.w600)),
      ),
    );
  }

  /// Appel dans la conversation, façon WhatsApp : bulle alignée comme un
  /// message (à droite si j'ai appelé), icône ronde, « Appel vocal » et, en
  /// dessous, flèche de direction + durée ou issue. Un appui rappelle.
  Widget _buildCallEvent(SupportChatMessage msg) {
    final isMe = msg.isMe;
    final onBubble = Colors.white;
    final ok = isMe ? const Color(0xFF0B5D1E) : Colors.greenAccent.shade400;
    final missedIncoming = !isMe && msg.callOutcome != 'completed';

    final String title;
    final String subtitle;
    switch (msg.callOutcome) {
      case 'completed':
        final d = msg.callDurationSeconds;
        title = 'Appel vocal';
        subtitle = d >= 60 ? '${d ~/ 60} min ${(d % 60).toString().padLeft(2, '0')} s' : '$d s';
      case 'declined':
        title = isMe ? 'Appel vocal' : 'Appel vocal manqué';
        subtitle = isMe ? 'Refusé' : 'Vous avez refusé';
      default: // missed
        title = isMe ? 'Appel vocal' : 'Appel vocal manqué';
        subtitle = isMe ? 'Pas de réponse' : 'Appuyez pour rappeler';
    }
    final arrowColor = missedIncoming ? Colors.redAccent.shade100 : ok;
    final arrow = isMe
        ? Icons.north_east_rounded
        : missedIncoming
            ? Icons.call_missed_rounded
            : Icons.south_west_rounded;

    final canCallBack = _canCall;
    const radius16 = Radius.circular(16);

    return Align(
      alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(maxWidth: context.width() * 0.72, minWidth: 210),
        margin: const EdgeInsets.symmetric(vertical: 2),
        decoration: BoxDecoration(
          color: isMe ? const Color(0xFFC99700) : const Color(0xFF1A1A1A),
          borderRadius: BorderRadius.only(
            topLeft: radius16,
            topRight: radius16,
            bottomLeft: Radius.circular(isMe ? 16 : 4),
            bottomRight: Radius.circular(isMe ? 4 : 16),
          ),
          boxShadow: defaultBoxShadow(blurRadius: 4, spreadRadius: 0),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: canCallBack
                ? () => isStartingCall.value ? null : startMisonOrderCall(
                      context,
                      orderId: widget.orderId!,
                      otherPartyName: widget.callPeerName!,
                    )
                : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: onBubble.withValues(alpha: 0.15),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          missedIncoming ? Icons.phone_missed_rounded : Icons.call_rounded,
                          size: 21,
                          color: missedIncoming ? Colors.redAccent.shade100 : onBubble,
                        ),
                      ),
                      12.width,
                      Flexible(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              title,
                              style: boldTextStyle(size: 15, color: onBubble),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            3.height,
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(arrow, size: 14, color: arrowColor),
                                4.width,
                                Flexible(
                                  child: Text(
                                    subtitle,
                                    style: primaryTextStyle(size: 13, color: onBubble.withValues(alpha: 0.8)),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      8.width,
                    ],
                  ),
                  2.height,
                  Text(
                    DateFormat('HH:mm').format(msg.createdAt),
                    style: secondaryTextStyle(size: 11, color: onBubble.withValues(alpha: 0.7)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Message refusé (numéro de téléphone) : comme « Ce message a été
  /// supprimé » sur WhatsApp, en gris et en italique.
  Widget _buildRefusedBubble(SupportChatMessage msg) {
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        constraints: BoxConstraints(maxWidth: context.width() * 0.72),
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: Colors.grey.shade100,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(16),
            topRight: Radius.circular(16),
            bottomLeft: Radius.circular(16),
            bottomRight: Radius.circular(4),
          ),
          border: Border.all(color: Colors.grey.shade300),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.block_rounded, size: 16, color: Colors.grey.shade600),
            6.width,
            Flexible(
              child: Text(
                kPhoneNumberRefused,
                style: secondaryTextStyle(size: 13, color: Colors.grey.shade700, fontStyle: FontStyle.italic),
              ),
            ),
            8.width,
            Text(DateFormat('HH:mm').format(msg.createdAt), style: secondaryTextStyle(size: 11)),
          ],
        ),
      ),
    );
  }

  /// Mon dernier message envoyé (pas un message du serveur).
  SupportChatMessage? get _lastSentByMe {
    for (final m in _messages.reversed) {
      if (m.isMe && !m.isSystem && m.status == MessageStatus.sent) return m;
    }
    return null;
  }

  Widget _buildMessageBubble(SupportChatMessage msg) {
    if (msg.isCall) return _buildCallEvent(msg);
    final isMe = msg.isMe;
    const Color bubbleMe = Color(0xFFC99700);
    const Color bubbleOther = Color(0xFF1A1A1A);
    final isFailed = msg.status == MessageStatus.failed;
    final isPending = msg.status == MessageStatus.pending;
    if (msg.status == MessageStatus.refused) return _buildRefusedBubble(msg);
    final hasActions = msg.id.isNotEmpty && !isPending && !isFailed;
    final canReport = _isOrderChat && !isMe && msg.id.isNotEmpty;

    return Align(
      alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        // Appui long : réactions, modifier, supprimer, copier, signaler (comme WhatsApp).
        onLongPress: FeatureFlags.chatMessageActions
            ? (hasActions ? () => _showMessageActions(msg) : null)
            : (canReport ? () => _reportMessage(msg) : null),
        child: Column(
        crossAxisAlignment: isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          if (!isMe && msg.senderName.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 2),
              child: Text(msg.senderName, style: secondaryTextStyle(size: 13)),
            ),
          Container(
            constraints: BoxConstraints(maxWidth: context.width() * 0.72),
            margin: const EdgeInsets.symmetric(vertical: 2),
            // Photo ou vidéo : simple liseré autour de l'image, comme WhatsApp.
            padding: (msg.isImage || msg.isVideo)
                ? const EdgeInsets.all(3)
                : const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: isFailed
                  ? const Color(0xFFB00020)
                  : isMe
                      ? bubbleMe.withValues(alpha: isPending ? 0.6 : 1.0)
                      : bubbleOther,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(16),
                topRight: const Radius.circular(16),
                bottomLeft: Radius.circular(isMe ? 16 : 4),
                bottomRight: Radius.circular(isMe ? 4 : 16),
              ),
              boxShadow: defaultBoxShadow(blurRadius: 4, spreadRadius: 0),
            ),
            child: msg.isImage
                ? _buildImageContent(msg)
                : msg.isVideo
                ? _buildVideoContent(msg)
                : msg.isDocument
                ? _buildDocumentContent(msg)
                : msg.isAudio
                    ? VoiceNotePlayer(
                        url: (msg.audioUrl != null && msg.audioUrl!.isNotEmpty)
                            ? msg.audioUrl!
                            : '$DOMAIN_URL/media/minio/${msg.content}',
                      )
                    : Text(msg.content, style: primaryTextStyle(color: Colors.white)),
          ),
          if (FeatureFlags.chatMessageActions && msg.reactions.isNotEmpty) _buildReactions(msg),
          // Heure + indicateur d'état
          Padding(
            padding: const EdgeInsets.only(left: 4, right: 4, bottom: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (msg.editedAt != null) ...[
                  Text('modifié', style: secondaryTextStyle(size: 12, fontStyle: FontStyle.italic)),
                  4.width,
                ],
                Text(
                  DateFormat('HH:mm').format(msg.createdAt),
                  style: secondaryTextStyle(size: 12),
                ),
                if (isMe) ...[
                  4.width,
                  if (isPending)
                    const SizedBox(
                      width: 10,
                      height: 10,
                      child: CircularProgressIndicator(strokeWidth: 1.5, color: Colors.grey),
                    )
                  else if (isFailed)
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _sendMessage(msg.content, retryLocalId: msg.localId),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.error_outline, size: 12, color: Color(0xFFB00020)),
                          4.width,
                          Text(
                            'Échec · Réessayer',
                            style: secondaryTextStyle(size: 12, color: const Color(0xFFB00020)),
                          ),
                        ],
                      ),
                    )
                  else ...[
                    // Comme WhatsApp : ✓ gris = envoyé, ✓✓ bleu = lu.
                    Icon(
                      msg.isRead ? Icons.done_all : Icons.check,
                      size: 14,
                      color: msg.isRead ? const Color(0xFF34B7F1) : Colors.grey,
                    ),
                    // Dernier message envoyé : « Vu » ou « Pas encore lu », en
                    // toutes lettres (le client sait s'il doit attendre).
                    if (identical(msg, _lastSentByMe)) ...[
                      4.width,
                      Text(
                        msg.isRead ? 'Vu' : 'Pas encore lu',
                        style: secondaryTextStyle(
                          size: 12,
                          color: msg.isRead ? const Color(0xFF1C8FC0) : null,
                        ),
                      ),
                    ],
                  ],
                ],
              ],
            ),
          ),
        ],
        ),
      ),
    );
  }

  /// Document PDF envoyé par MISON (ex. un devis) : touché, il s'ouvre.
  Widget _buildDocumentContent(SupportChatMessage msg) {
    final name = (msg.documentName != null && msg.documentName!.isNotEmpty) ? msg.documentName! : 'Document PDF';
    return InkWell(
      onTap: () {
        final url = msg.documentUrl;
        if (url == null || url.isEmpty) {
          TopToast.show(message: 'Document indisponible pour le moment.', type: TopToastType.error);
          return;
        }
        commonLaunchUrl(url, launchMode: LaunchMode.externalApplication);
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.picture_as_pdf_outlined, color: Colors.white, size: 30),
          10.width,
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(name, style: boldTextStyle(color: Colors.white, size: 14), maxLines: 2, overflow: TextOverflow.ellipsis),
                2.height,
                Text('PDF · Toucher pour ouvrir', style: secondaryTextStyle(color: Colors.white70, size: 12)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildImageContent(SupportChatMessage msg) {
    final heroTag = 'chat-image-${msg.id}';
    // Optimistic : affichage depuis les bytes en mémoire
    if ((msg.status == MessageStatus.pending || msg.status == MessageStatus.failed) && msg.localBytes != null) {
      return GestureDetector(
        onTap: () => ChatImageViewer.open(context, bytes: msg.localBytes, heroTag: heroTag),
        child: Hero(
          tag: heroTag,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(13),
            child: Image.memory(msg.localBytes!, width: _mediaWidth, height: _mediaHeight, fit: BoxFit.cover),
          ),
        ),
      );
    }
    // Message confirmé : imageUrl si dispo, sinon proxy HTTPS en fallback
    final url = (msg.imageUrl != null && msg.imageUrl!.isNotEmpty)
        ? msg.imageUrl!
        : '$DOMAIN_URL/media/minio/${msg.content}';
    // Appui : l'image en grand (zoom, glisser vers le bas pour fermer).
    return GestureDetector(
      onTap: () => ChatImageViewer.open(context, url: url, heroTag: heroTag),
      child: Hero(
        tag: heroTag,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(13),
          child: CachedNetworkImage(
            imageUrl: url,
            cacheKey: imageCacheKey(url),
            width: _mediaWidth,
            height: _mediaHeight,
            fit: BoxFit.cover,
            placeholder: (_, __) => const SizedBox(
              width: _mediaWidth,
              height: _mediaHeight,
              child: Center(child: CircularProgressIndicator(strokeWidth: 2, color: kMisonGold)),
            ),
            errorWidget: (_, __, ___) => const Icon(Icons.broken_image, color: Colors.white),
          ),
        ),
      ),
    );
  }

  // Taille des photos et vidéos dans la discussion.
  static const double _mediaWidth = 240;
  static const double _mediaHeight = 260;

  /// Vidéo : vignette avec ▶, appui pour la lire en plein écran.
  Widget _buildVideoContent(SupportChatMessage msg) {
    final url = (msg.videoUrl != null && msg.videoUrl!.isNotEmpty)
        ? msg.videoUrl!
        : '$DOMAIN_URL/media/minio/${msg.content}';
    return GestureDetector(
      onTap: () => ChatVideoPlayer.open(context, url: url),
      child: Container(
        width: _mediaWidth,
        height: 180,
        decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(13)),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.2), shape: BoxShape.circle),
              child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 34),
            ),
            Positioned(
              left: 10,
              bottom: 8,
              child: Row(children: [
                const Icon(Icons.videocam_rounded, color: Colors.white70, size: 16),
                4.width,
                Text('Vidéo', style: secondaryTextStyle(size: 12, color: Colors.white70)),
              ]),
            ),
          ],
        ),
      ),
    );
  }

  bool get _isOrderChat => widget.orderId != null;

  String get _peerName => widget.callPeerName?.isNotEmpty == true ? widget.callPeerName! : 'cette personne';

  // ── Signaler / bloquer (chat de commande) ──────────────────────────────────

  Widget _buildModerationMenu() {
    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_vert_rounded, color: kMisonDark),
      onSelected: (value) {
        if (value == 'report') _reportUser();
        if (value == 'block') _block();
        if (value == 'unblock') _unblock();
      },
      itemBuilder: (_) => [
        const PopupMenuItem(
          value: 'report',
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.flag_outlined),
            title: Text('Signaler'),
          ),
        ),
        PopupMenuItem(
          value: _service.blockedByMe ? 'unblock' : 'block',
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              _service.blockedByMe ? Icons.lock_open_rounded : Icons.block_rounded,
              color: _service.blockedByMe ? null : const Color(0xFFE53935),
            ),
            title: Text(
              _service.blockedByMe ? 'Débloquer' : 'Bloquer',
              style: TextStyle(color: _service.blockedByMe ? null : const Color(0xFFE53935)),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _sendReport({String? messageId, required String reason}) async {
    final ok = await _service.report(messageId: messageId, reason: reason);
    TopToast.show(
      message: ok
          ? "Merci, votre signalement a été envoyé à l'équipe MISON. Il sera traité sous 24 h."
          : 'Signalement non envoyé, réessayez.',
      type: ok ? TopToastType.success : TopToastType.error,
    );
  }

  // ── Comme WhatsApp : réagir, modifier (15 min), supprimer ────────────────

  static const _reactionEmojis = ['👍', '❤️', '😂', '😮', '😢', '🙏'];
  static const _editWindow = Duration(minutes: 15);

  bool _canEdit(SupportChatMessage m) =>
      m.isMe && !m.isSystem && m.messageType == MessageType.text && DateTime.now().difference(m.createdAt) < _editWindow;

  bool _canDelete(SupportChatMessage m) => m.isMe && !m.isSystem && !m.isCall;

  String? _myReaction(SupportChatMessage m) =>
      m.reactions.where((r) => r['user_id'] == appStore.uid).map((r) => r['emoji']).firstOrNull;

  Widget _buildReactions(SupportChatMessage msg) {
    final counts = <String, int>{};
    for (final r in msg.reactions) {
      final e = r['emoji'] ?? '';
      if (e.isNotEmpty) counts[e] = (counts[e] ?? 0) + 1;
    }
    final mine = _myReaction(msg);
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 2),
      child: Wrap(
        spacing: 4,
        children: [
          for (final entry in counts.entries)
            GestureDetector(
              onTap: () => _react(msg, entry.key),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: entry.key == mine ? const Color(0xFFFDF3CF) : Colors.white,
                  border: Border.all(color: entry.key == mine ? const Color(0xFFC99700) : const Color(0xFFE0E0E0)),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(entry.value > 1 ? '${entry.key} ${entry.value}' : entry.key, style: const TextStyle(fontSize: 14)),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _showMessageActions(SupportChatMessage msg) async {
    final canReport = _isOrderChat && !msg.isMe;
    final mine = _myReaction(msg);
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!msg.isCall)
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    for (final e in _reactionEmojis)
                      InkWell(
                        borderRadius: BorderRadius.circular(24),
                        onTap: () => Navigator.pop(sheet, 'react:$e'),
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: e == mine ? const Color(0xFFFDF3CF) : Colors.transparent,
                          ),
                          child: Text(e, style: const TextStyle(fontSize: 26)),
                        ),
                      ),
                  ],
                ),
              if (msg.messageType == MessageType.text)
                ListTile(
                  leading: const Icon(Icons.copy_rounded),
                  title: const Text('Copier'),
                  onTap: () => Navigator.pop(sheet, 'copy'),
                ),
              if (_canEdit(msg))
                ListTile(
                  leading: const Icon(Icons.edit_rounded),
                  title: const Text('Modifier'),
                  onTap: () => Navigator.pop(sheet, 'edit'),
                ),
              if (_canDelete(msg))
                ListTile(
                  leading: const Icon(Icons.delete_outline_rounded, color: Color(0xFFB00020)),
                  title: const Text('Supprimer pour tout le monde', style: TextStyle(color: Color(0xFFB00020))),
                  onTap: () => Navigator.pop(sheet, 'delete'),
                ),
              if (canReport)
                ListTile(
                  leading: const Icon(Icons.flag_outlined),
                  title: const Text('Signaler'),
                  onTap: () => Navigator.pop(sheet, 'report'),
                ),
            ],
          ),
        ),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice.startsWith('react:')) {
      await _react(msg, choice.substring(6));
    } else if (choice == 'copy') {
      await Clipboard.setData(ClipboardData(text: msg.content));
      TopToast.show(message: 'Message copié');
    } else if (choice == 'edit') {
      await _editMessage(msg);
    } else if (choice == 'delete') {
      await _deleteMessage(msg);
    } else if (choice == 'report') {
      await _reportMessage(msg);
    }
  }

  Future<void> _react(SupportChatMessage msg, String emoji) async {
    try {
      final updated = await _service.messageAction(msg.id, 'react', {'emoji': emoji});
      if (!mounted) return;
      setState(() => msg.applyUpdate(updated));
      _saveCache();
    } catch (e) {
      TopToast.show(message: '$e', type: TopToastType.error);
    }
  }

  Future<void> _editMessage(SupportChatMessage msg) async {
    final ctrl = TextEditingController(text: msg.content);
    final text = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Modifier le message'),
        content: TextField(controller: ctrl, autofocus: true, maxLines: 5, minLines: 1),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Annuler')),
          TextButton(onPressed: () => Navigator.pop(dialog, ctrl.text.trim()), child: const Text('Enregistrer')),
        ],
      ),
    );
    if (text == null || text.isEmpty || text == msg.content || !mounted) return;
    try {
      final updated = await _service.messageAction(msg.id, 'edit', {'content': text});
      if (!mounted) return;
      setState(() => msg.applyUpdate(updated));
      _saveCache();
    } catch (e) {
      TopToast.show(message: '$e', type: TopToastType.error);
    }
  }

  Future<void> _deleteMessage(SupportChatMessage msg) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Supprimer ce message ?'),
        content: const Text('Il sera retiré de la discussion pour tout le monde.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Annuler')),
          TextButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Supprimer', style: TextStyle(color: Color(0xFFB00020))),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await _service.messageAction(msg.id, 'delete');
      if (!mounted) return;
      setState(() => _messages.removeWhere((m) => m.id == msg.id));
      _saveCache();
    } catch (e) {
      TopToast.show(message: '$e', type: TopToastType.error);
    }
  }

  Future<void> _reportMessage(SupportChatMessage msg) async {
    final reason = await showMisonReportSheet(
      context,
      title: 'Signaler ce message',
      subtitle: "Pourquoi signalez-vous ce message ? L'équipe MISON le vérifiera sous 24 h.",
    );
    if (reason == null) return;
    await _sendReport(messageId: msg.id, reason: reason);
  }

  Future<void> _reportUser() async {
    final reason = await showMisonReportSheet(
      context,
      title: 'Signaler $_peerName',
      subtitle: "Pourquoi signalez-vous cette personne ? L'équipe MISON vérifiera sous 24 h.",
    );
    if (reason == null) return;
    await _sendReport(reason: reason);
  }

  Future<void> _block() async {
    final reason = await showMisonReportSheet(
      context,
      icon: Icons.block_rounded,
      title: 'Bloquer $_peerName ?',
      subtitle: 'Vous ne verrez plus ses messages, et vous ne pourrez plus vous écrire ni vous appeler. '
          "L'équipe MISON sera prévenue. Pourquoi bloquez-vous cette personne ?",
    );
    if (reason == null) return;
    final ok = await _service.setBlocked(true, reason: reason);
    if (!mounted) return;
    if (!ok) {
      TopToast.show(message: 'Blocage impossible, réessayez.', type: TopToastType.error);
      return;
    }
    // Ses messages disparaissent tout de suite.
    setState(() => _messages.removeWhere((m) => !m.isMe));
    TopToast.show(message: "$_peerName est bloqué. L'équipe MISON a été prévenue.", type: TopToastType.success);
  }

  Future<void> _unblock() async {
    final ok = await _service.setBlocked(false);
    if (!mounted) return;
    if (!ok) {
      TopToast.show(message: 'Déblocage impossible, réessayez.', type: TopToastType.error);
      return;
    }
    TopToast.show(message: '$_peerName est débloqué.', type: TopToastType.success);
    _historySub?.cancel();
    _newMessageSub?.cancel();
    _updatedSub?.cancel();
    _deletedSub?.cancel();
    _initChat(); // ses messages réapparaissent
  }

  Widget _buildBlockedBar() {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(16, 14, 16, MediaQuery.of(context).padding.bottom + 14),
      color: context.cardColor,
      child: Row(
        children: [
          const Icon(Icons.block_rounded, color: Colors.grey),
          12.width,
          Expanded(
            child: Text(
              _service.blockedByMe
                  ? 'Vous avez bloqué $_peerName.'
                  : 'Vous ne pouvez plus écrire à cette personne.',
              style: secondaryTextStyle(size: 14),
            ),
          ),
          if (_service.blockedByMe)
            TextButton(
              onPressed: _unblock,
              child: Text('Débloquer', style: boldTextStyle(color: kMisonGold, size: 14)),
            ),
        ],
      ),
    );
  }

  /// Appel possible : chat d'une commande encore en cours.
  bool get _canCall => widget.orderId != null && widget.callPeerName != null && _service.canSend;

  Future<void> _checkStillOpen() async {
    if (_left) return;
    try {
      await _service.createOrGetOrderConversation(widget.orderId!);
      if (!_service.canSend && !_service.isBlocked) _leaveClosedChat();
      if (mounted) setState(() {});
    } catch (_) {
      // réseau : le serveur refusera de toute façon les envois
    }
  }

  /// La prestation est terminée : la discussion se ferme (elle n'apparaît plus
  /// dans « Discussions » jusqu'à une nouvelle commande ensemble).
  void _leaveClosedChat() {
    if (_left || !mounted) return;
    _left = true;
    removeKey(_cacheKey); // messages supprimés : la copie du téléphone aussi
    TopToast.show(message: 'Prestation terminée : cette discussion est fermée.');
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) Navigator.of(context).removeRoute(route);
  }

  Widget _buildInputBar() {
    return ChatInput(
      onUpload: _service.uploadImage,
      onUploadAudio: _service.uploadAudio,
      onUploadVideo: _service.uploadVideo,
      onSend: _handleSend,
      restoreText: _restoreText,
      enabled: _wsConnected,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────

class ChatInput extends StatefulWidget {
  final Future<String?> Function(File file) onUpload;
  final Future<String?> Function(File file) onUploadAudio;
  final Future<String> Function(File file) onUploadVideo;
  final void Function(String content, String messageType) onSend;

  /// Texte à remettre dans la saisie (message refusé, à corriger).
  final ValueNotifier<String?>? restoreText;
  final bool enabled;

  const ChatInput({
    Key? key,
    required this.onUpload,
    required this.onUploadAudio,
    required this.onUploadVideo,
    required this.onSend,
    this.restoreText,
    this.enabled = true,
  }) : super(key: key);

  @override
  State<ChatInput> createState() => _ChatInputState();
}

class _ChatInputState extends State<ChatInput> {
  /// Message refusé : son texte revient dans la saisie (si elle est vide).
  void _onRestoreText() {
    final text = widget.restoreText?.value;
    if (text == null || text.isEmpty) return;
    if (_textController.text.trim().isEmpty) {
      _textController.text = text;
      _textController.selection = TextSelection.collapsed(offset: text.length);
    }
    widget.restoreText?.value = null;
  }

  final _textController = TextEditingController();
  final _focusNode = FocusNode();
  final _picker = ImagePicker();

  File? _selectedImage;
  File? _selectedVideo;
  bool _isUploading = false;

  // Vidéo : 1 min au plus, 50 Mo au plus (même limite que le serveur).
  static const _maxVideoDuration = Duration(minutes: 1);
  static const _maxVideoBytes = 50 * 1024 * 1024;

  bool get _hasAttachment => _selectedImage != null || _selectedVideo != null;

  /// Envoi de vidéos désactivé pour l'instant (aussi côté serveur) : passer à
  /// true pour réafficher « Vidéo de la galerie » et « Filmer une vidéo ».
  static const _videoEnabled = true;

  // ── Note vocale : maintenir le micro pour enregistrer, relâcher pour
  // envoyer, glisser vers la gauche pour annuler.
  static const _maxRecordDuration = Duration(minutes: 2);
  static const _minRecordDuration = Duration(seconds: 1);
  static const _cancelSlideDistance = 90.0;
  static const _lockSlideDistance = 55.0;

  final _recorder = AudioRecorder();
  Future<void>? _recorderStarting;
  Timer? _recordTimer;
  bool _isRecording = false;
  bool _isLocked = false;
  bool _isPaused = false;
  Duration _recordElapsed = Duration.zero;
  double _slideDx = 0;
  // 0 → 1 : progression du glissement vers le cadenas (comme WhatsApp).
  double _slideUp = 0;
  // Point rouge qui clignote pendant l'enregistrement.
  Timer? _blinkTimer;
  bool _dotVisible = true;
  Offset? _pointerDownPos;
  bool _hasText = false;

  bool get _slideCancels => _slideDx < -_cancelSlideDistance;

  @override
  void initState() {
    super.initState();
    widget.restoreText?.addListener(_onRestoreText);
    _textController.addListener(() {
      final hasText = _textController.text.trim().isNotEmpty;
      if (hasText != _hasText) setState(() => _hasText = hasText);
    });
  }

  Future<void> _startRecording() async {
    if (!widget.enabled || _isUploading || _isRecording) return;
    if (!await _recorder.hasPermission()) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Autorisez l\'accès au micro pour envoyer une note vocale.')),
      );
      return;
    }
    final dir = await getTemporaryDirectory();
    final path = '${dir.path}/note_${DateTime.now().millisecondsSinceEpoch}.m4a';
    HapticFeedback.mediumImpact();
    setState(() {
      _isRecording = true;
      _isLocked = false;
      _isPaused = false;
      _recordElapsed = Duration.zero;
      _slideDx = 0;
      _slideUp = 0;
      _dotVisible = true;
    });
    _blinkTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted && !_isPaused) setState(() => _dotVisible = !_dotVisible);
    });
    // AAC mono 64 kb/s : ~0,5 Mo par minute, qualité voix suffisante.
    _recorderStarting = _recorder.start(
      const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, sampleRate: 44100, numChannels: 1),
      path: path,
    );
    _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _isPaused) return;
      setState(() => _recordElapsed += const Duration(seconds: 1));
      if (_recordElapsed >= _maxRecordDuration) _stopRecording(send: true);
    });
  }

  Future<void> _stopRecording({required bool send}) async {
    if (!_isRecording) return;
    _recordTimer?.cancel();
    _blinkTimer?.cancel();
    final elapsed = _recordElapsed;
    setState(() {
      _isRecording = false;
      _isLocked = false;
      _isPaused = false;
      _slideUp = 0;
    });

    // L'appui a pu être relâché avant la fin du démarrage de l'enregistreur.
    try {
      await _recorderStarting;
    } catch (e) {
      log('record start: $e');
      return;
    }

    // Annulée, ou trop courte (moins d'1 s, appui bref) : abandonnée sans message.
    if (!send || elapsed < _minRecordDuration) {
      await _recorder.cancel();
      return;
    }

    final path = await _recorder.stop();
    if (path == null || !mounted) return;
    final file = File(path);
    setState(() => _isUploading = true);
    try {
      final objectName = await widget.onUploadAudio(file);
      if (!mounted) return;
      if (objectName == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Échec de l\'envoi de la note vocale')),
        );
        return;
      }
      widget.onSend(objectName, 'audio');
    } finally {
      if (mounted) setState(() => _isUploading = false);
      file.delete().catchError((_) => file);
    }
  }

  /// Enregistrement verrouillé : pause / reprise (comme WhatsApp).
  Future<void> _togglePause() async {
    try {
      await _recorderStarting;
      if (_isPaused) {
        await _recorder.resume();
      } else {
        await _recorder.pause();
      }
      if (mounted) setState(() {
        _isPaused = !_isPaused;
        _dotVisible = true;
      });
    } catch (e) {
      log('record pause: $e');
    }
  }

  String _formatElapsed(Duration d) =>
      '${d.inMinutes}:${d.inSeconds.remainder(60).toString().padLeft(2, '0')}';

  Future<void> _pickImage(ImageSource source) async {
    final picked = await _picker.pickImage(
      source: source,
      imageQuality: kChatPhotoQuality,
      maxWidth: kChatPhotoMaxSide,
      maxHeight: kChatPhotoMaxSide,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _selectedImage = File(picked.path);
      _selectedVideo = null;
    });
    await _previewAndSend();
  }

  /// Comme WhatsApp : la photo ou la vidéo en grand, une légende, Envoyer.
  /// La légende part en message juste après la photo.
  Future<void> _previewAndSend() async {
    if (!_hasAttachment) return;
    final caption = await Navigator.of(context).push<String>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _MediaPreviewPage(image: _selectedImage, video: _selectedVideo, initialCaption: _textController.text),
    ));
    if (!mounted) return;
    if (caption == null) {
      setState(() {
        _selectedImage = null;
        _selectedVideo = null;
      });
      return;
    }
    // Texte déjà tapé : devenu la légende.
    if (caption.isNotEmpty) _textController.clear();
    await _send(caption: caption);
  }

  /// « Galerie » : une photo OU une vidéo, au choix dans la même galerie.
  Future<void> _pickFromGallery() async {
    if (!_videoEnabled) return _pickImage(ImageSource.gallery);
    final picked = await _picker.pickMedia(
      imageQuality: kChatPhotoQuality,
      maxWidth: kChatPhotoMaxSide,
      maxHeight: kChatPhotoMaxSide,
    );
    if (picked == null || !mounted) return;
    if (_isVideoFile(picked)) {
      await _useVideo(File(picked.path));
    } else {
      setState(() {
        _selectedImage = File(picked.path);
        _selectedVideo = null;
      });
      await _previewAndSend();
    }
  }

  static const _videoExtensions = {'.mp4', '.mov', '.m4v', '.3gp', '.webm', '.mkv', '.avi'};

  bool _isVideoFile(XFile file) {
    final mime = file.mimeType ?? '';
    if (mime.startsWith('video/')) return true;
    if (mime.startsWith('image/')) return false;
    final path = file.path.toLowerCase();
    final dot = path.lastIndexOf('.');
    return dot >= 0 && _videoExtensions.contains(path.substring(dot));
  }

  Future<void> _pickVideo(ImageSource source) async {
    final picked = await _picker.pickVideo(source: source, maxDuration: _maxVideoDuration);
    if (picked == null || !mounted) return;
    await _useVideo(File(picked.path));
  }

  Future<void> _useVideo(File file) async {
    if (await file.length() > _maxVideoBytes) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Vidéo trop lourde (50 Mo maximum) : choisissez une vidéo plus courte.')),
      );
      return;
    }
    setState(() {
      _selectedVideo = file;
      _selectedImage = null;
    });
    await _previewAndSend();
  }

  void _showImageSourceSheet() {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Icon(Icons.photo_library_outlined, color: kMisonGold),
                // Photo ou vidéo, dans la même galerie.
                title: const Text('Galerie'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _pickFromGallery();
                },
              ),
              ListTile(
                leading: Icon(Icons.camera_alt_outlined, color: kMisonGold),
                title: const Text('Appareil photo'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _pickImage(ImageSource.camera);
                },
              ),
              if (_videoEnabled) ...[
              ListTile(
                leading: Icon(Icons.videocam_outlined, color: kMisonGold),
                title: const Text('Filmer une vidéo'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _pickVideo(ImageSource.camera);
                },
              ),
              ],
              8.height,
            ],
          ),
        );
      },
    );
  }

  Future<void> _send({String caption = ''}) async {
    if (_isUploading) return;

    if (_selectedVideo != null) {
      setState(() => _isUploading = true);
      try {
        final objectName = await widget.onUploadVideo(_selectedVideo!);
        if (!mounted) return;
        widget.onSend(objectName, 'video');
        if (caption.isNotEmpty) widget.onSend(caption, 'text');
        setState(() => _selectedVideo = null);
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
      } finally {
        if (mounted) setState(() => _isUploading = false);
      }
    } else if (_selectedImage != null) {
      setState(() => _isUploading = true);
      try {
        final objectName = await widget.onUpload(_selectedImage!);
        if (!mounted) return;
        if (objectName == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Échec de l\'upload')),
          );
          return;
        }
        widget.onSend(objectName, 'image');
        if (caption.isNotEmpty) widget.onSend(caption, 'text');
        setState(() => _selectedImage = null);
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erreur: $e')),
        );
      } finally {
        if (mounted) setState(() => _isUploading = false);
      }
    } else {
      final text = _textController.text.trim();
      if (text.isEmpty) return;
      _textController.clear();
      widget.onSend(text, 'text');
    }
  }

  @override
  void dispose() {
    widget.restoreText?.removeListener(_onRestoreText);
    _recordTimer?.cancel();
    _blinkTimer?.cancel();
    _recorder.dispose();
    _textController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.cardColor,
        boxShadow: defaultBoxShadow(blurRadius: 8, spreadRadius: 0),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_hasAttachment) _buildPreview(),
            if (_isRecording && _isLocked)
              _buildLockedRecordingBar()
            else
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.add_circle_outline_rounded),
                    color: kMisonGold,
                    onPressed: (widget.enabled && !_isUploading && !_isRecording) ? _showImageSourceSheet : null,
                  ),
                  Expanded(
                    child: _isRecording
                        ? _buildRecordingIndicator()
                        : AppTextField(
                      textFieldType: TextFieldType.OTHER,
                      controller: _textController,
                      focus: _focusNode,
                      minLines: 1,
                      maxLines: 5,
                      textCapitalization: TextCapitalization.sentences,
                      keyboardType: TextInputType.multiline,
                      enabled: widget.enabled && !_isUploading && !_hasAttachment,
                      onFieldSubmitted: (_) => _send(),
                      decoration: inputDecoration(context).copyWith(
                        hintText: _selectedVideo != null
                            ? 'Vidéo prête à envoyer'
                            : _selectedImage != null
                                ? 'Image prête à envoyer'
                                : 'Votre message...',
                        hintStyle: secondaryTextStyle(),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      ),
                    ),
                  ),
                  8.width,
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Container(
                        decoration: boxDecorationDefault(borderRadius: radius(40), color: kMisonGold),
                        child: _isUploading
                            ? const SizedBox(
                                width: 48,
                                height: 48,
                                child: Center(
                                  child: SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                  ),
                                ),
                              )
                            : (_hasText || _hasAttachment)
                                ? IconButton(
                                    icon: const Icon(Icons.send_rounded, color: Colors.white),
                                    onPressed: widget.enabled ? _send : null,
                                  )
                                : _buildMicButton(),
                      ),
                      // Cadenas au-dessus du micro : glisser vers le haut verrouille.
                      if (_isRecording && !_isLocked)
                        Positioned(
                          bottom: 58 + 24 * _slideUp,
                          right: 2,
                          child: _LockHint(progress: _slideUp),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMicButton() {
    return Listener(
      onPointerDown: (e) {
        // Enregistrement verrouillé : le bouton est devenu « envoyer ».
        if (_isRecording && _isLocked) {
          _stopRecording(send: true);
          return;
        }
        if (widget.enabled && !_isUploading && !_isRecording) {
          _pointerDownPos = e.position;
          _startRecording();
        }
      },
      onPointerMove: (e) {
        if (_isRecording && _pointerDownPos != null) {
          final dx = e.position.dx - _pointerDownPos!.dx;
          final dy = e.position.dy - _pointerDownPos!.dy;
          setState(() {
            _slideDx = dx;
            _slideUp = (-dy / _lockSlideDistance).clamp(0.0, 1.0);
            if (dy < -_lockSlideDistance && !_isLocked) {
              _isLocked = true;
              HapticFeedback.heavyImpact();
            }
          });
          if (dx < -_cancelSlideDistance) {
            _stopRecording(send: false);
            _pointerDownPos = null;
          }
        }
      },
      onPointerUp: (e) {
        if (_isRecording && !_isLocked) {
          _stopRecording(send: !_slideCancels);
        }
        _pointerDownPos = null;
      },
      onPointerCancel: (e) {
        if (_isRecording && !_isLocked) {
          _stopRecording(send: false);
        }
        _pointerDownPos = null;
      },
      child: SizedBox(
        width: 48,
        height: 48,
        child: Icon(
          _isRecording ? (_isLocked ? Icons.send_rounded : Icons.mic_rounded) : Icons.mic_none_rounded,
          color: widget.enabled ? Colors.white : Colors.white54,
        ),
      ),
    );
  }

  Widget _buildRecordingIndicator() {
    // Le texte suit le doigt et s'efface à mesure qu'on glisse vers l'annulation.
    final cancelProgress = (-_slideDx / _cancelSlideDistance).clamp(0.0, 1.0);
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: boxDecorationDefault(
        borderRadius: radius(24),
        color: context.cardColor,
        border: Border.all(color: kMisonGold.withValues(alpha: 0.5), width: 1),
      ),
      child: Row(
        children: [
          Opacity(
            opacity: _dotVisible ? 1 : 0.15,
            child: const Icon(Icons.mic_rounded, color: Colors.red, size: 20),
          ),
          6.width,
          Text(_formatElapsed(_recordElapsed), style: boldTextStyle(size: 14)),
          Expanded(
            child: Transform.translate(
              offset: Offset(_slideDx.clamp(-_cancelSlideDistance, 0.0) * 0.6, 0),
              child: Opacity(
                opacity: 1 - cancelProgress * 0.8,
                child: Text(
                  '‹  Glisser pour annuler',
                  style: secondaryTextStyle(size: 13, color: Colors.grey.shade600),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Enregistrement verrouillé, comme WhatsApp : chrono en haut ; poubelle,
  /// pause / reprise et envoyer en bas. Le doigt peut être relâché.
  Widget _buildLockedRecordingBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Opacity(
                opacity: _isPaused || _dotVisible ? 1 : 0.15,
                child: Icon(Icons.fiber_manual_record, color: _isPaused ? Colors.grey : Colors.red, size: 14),
              ),
              8.width,
              Text(_formatElapsed(_recordElapsed), style: boldTextStyle(size: 16)),
              12.width,
              Expanded(
                child: Text(
                  _isPaused ? 'En pause' : 'Enregistrement…',
                  style: secondaryTextStyle(size: 13),
                ),
              ),
            ],
          ),
          10.height,
          Row(
            children: [
              IconButton(
                tooltip: 'Supprimer',
                onPressed: () => _stopRecording(send: false),
                icon: Icon(Icons.delete_outline_rounded, color: Colors.grey.shade700, size: 28),
              ),
              const Spacer(),
              InkWell(
                customBorder: const CircleBorder(),
                onTap: _togglePause,
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.red, width: 2),
                  ),
                  child: Icon(_isPaused ? Icons.mic_rounded : Icons.pause_rounded, color: Colors.red),
                ),
              ),
              const Spacer(),
              Container(
                decoration: boxDecorationDefault(borderRadius: radius(40), color: kMisonGold),
                child: IconButton(
                  tooltip: 'Envoyer',
                  onPressed: () => _stopRecording(send: true),
                  icon: const Icon(Icons.send_rounded, color: Colors.white),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPreview() {
    return Container(
      height: 80,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          if (_selectedVideo != null)
            GestureDetector(
              onTap: () => ChatVideoPlayer.open(context, file: _selectedVideo),
              child: Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(8)),
                child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 32),
              ),
            )
          else
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.file(
                _selectedImage!,
                width: 64,
                height: 64,
                fit: BoxFit.cover,
              ),
            ),
          8.width,
          Expanded(
            child: Text(
              _selectedVideo != null
                  ? (_isUploading ? 'Envoi de la vidéo…' : 'Vidéo prête à envoyer')
                  : 'Image prête à envoyer',
              style: secondaryTextStyle(),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 20),
            onPressed: _isUploading
                ? null
                : () => setState(() {
                      _selectedImage = null;
                      _selectedVideo = null;
                    }),
          ),
        ],
      ),
    );
  }
}

/// Aperçu avant l'envoi, comme WhatsApp : photo (zoomable) ou vidéo en plein
/// écran sur fond noir, champ « Ajouter une légende » et bouton Envoyer.
/// Renvoie la légende (vide possible), ou null si l'envoi est annulé.
class _MediaPreviewPage extends StatefulWidget {
  final File? image;
  final File? video;
  final String initialCaption;
  const _MediaPreviewPage({this.image, this.video, this.initialCaption = ''});

  @override
  State<_MediaPreviewPage> createState() => _MediaPreviewPageState();
}

class _MediaPreviewPageState extends State<_MediaPreviewPage> {
  late final TextEditingController _caption = TextEditingController(text: widget.initialCaption.trim());

  @override
  void dispose() {
    _caption.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.close_rounded, color: Colors.white),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: widget.video != null
                ? Center(
                    child: GestureDetector(
                      onTap: () => ChatVideoPlayer.open(context, file: widget.video),
                      child: Container(
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.2), shape: BoxShape.circle),
                        child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 48),
                      ),
                    ),
                  )
                : InteractiveViewer(
                    maxScale: 4,
                    child: Center(child: Image.file(widget.image!, fit: BoxFit.contain)),
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _caption,
                      minLines: 1,
                      maxLines: 4,
                      textCapitalization: TextCapitalization.sentences,
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        hintText: 'Ajouter une légende…',
                        hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.6)),
                        filled: true,
                        fillColor: Colors.white.withValues(alpha: 0.12),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
                      ),
                    ),
                  ),
                  10.width,
                  Container(
                    decoration: const BoxDecoration(color: kMisonGold, shape: BoxShape.circle),
                    child: IconButton(
                      icon: const Icon(Icons.send_rounded, color: Colors.white),
                      onPressed: () => Navigator.of(context).pop(_caption.text.trim()),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Cadenas au-dessus du micro pendant l'enregistrement (comme WhatsApp) :
/// ouvert avec une flèche vers le haut, il se ferme et passe au doré à mesure
/// que le doigt glisse vers lui.
class _LockHint extends StatelessWidget {
  final double progress;
  const _LockHint({required this.progress});

  @override
  Widget build(BuildContext context) {
    final color = Color.lerp(Colors.grey.shade600, kMisonGold, progress)!;
    return Container(
      width: 44,
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        color: context.cardColor,
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.15), blurRadius: 8, offset: const Offset(0, 2)),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(progress >= 0.95 ? Icons.lock_rounded : Icons.lock_open_rounded, color: color, size: 22),
          Opacity(
            opacity: 1 - progress,
            child: Icon(Icons.keyboard_arrow_up_rounded, color: Colors.grey.shade500, size: 22),
          ),
        ],
      ),
    );
  }
}
