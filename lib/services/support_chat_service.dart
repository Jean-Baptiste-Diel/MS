import 'package:booking_system_flutter/utils/log_redact.dart';
import 'package:nb_utils/nb_utils.dart' as nb_log show log;
import 'package:nb_utils/nb_utils.dart' show HttpMethodType;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:booking_system_flutter/main.dart';
import 'package:booking_system_flutter/network/network_utils.dart';
import 'package:booking_system_flutter/utils/configs.dart';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

final String _WS_BASE = '${DOMAIN_URL.replaceFirst('https://', 'wss://').replaceFirst('http://', 'ws://')}/ws/chat';
const String _CONVERSATIONS_ENDPOINT = '${BASE_URL}chat/conversations';

/// refused : message non envoyé à cause de son contenu (numéro de téléphone),
/// affiché comme un message supprimé sur WhatsApp.
enum MessageStatus { sent, pending, failed, refused }
enum MessageType { text, image, audio, video, call, document }


/// Message refusé parce qu'il contient un numéro de téléphone.
const kPhoneNumberRefused = 'Message non envoyé : les numéros de téléphone ne passent pas ici.';

class SupportChatMessage {
  final String id;
  final String localId;
  String content;             // texte ou object_name pour les images (modifiable par son auteur)
  final String? imageUrl;     // URL pré-signée pour afficher l'image
  final String? audioUrl;     // URL pré-signée pour lire la note vocale
  final String? videoUrl;     // URL pré-signée pour lire la vidéo
  final String? documentUrl;  // URL pré-signée d'un document PDF (ex. devis)
  final String? documentName; // nom affiché du document
  final Uint8List? localBytes; // bytes locaux pour preview avant upload
  final String senderName;
  final bool isMe;
  final DateTime createdAt;
  final MessageType messageType;
  MessageStatus status;
  /// Comme WhatsApp : texte modifié (date), réactions [{emoji, user_id}].
  String? editedAt;
  List<Map<String, String>> reactions;
  /// Message écrit par le serveur (prix, facture, appel) : ni modifiable ni supprimable.
  final bool isSystem;
  /// Lu par l'autre personne (coches bleues, « Vu »).
  bool isRead;

  SupportChatMessage({
    required this.id,
    required this.localId,
    required this.content,
    this.imageUrl,
    this.audioUrl,
    this.videoUrl,
    this.documentUrl,
    this.documentName,
    this.localBytes,
    required this.senderName,
    required this.isMe,
    required this.createdAt,
    this.messageType = MessageType.text,
    this.status = MessageStatus.sent,
    this.editedAt,
    List<Map<String, String>>? reactions,
    this.isSystem = false,
    this.isRead = false,
  }) : reactions = reactions ?? [];

  static List<Map<String, String>> _parseReactions(dynamic raw) => raw is List
      ? [
          for (final r in raw)
            if (r is Map) {'emoji': r['emoji']?.toString() ?? '', 'user_id': r['user_id']?.toString() ?? ''},
        ]
      : [];

  /// Reprend le contenu modifié et les réactions envoyés par le serveur.
  void applyUpdate(SupportChatMessage other) {
    content = other.content;
    isRead = isRead || other.isRead;
    editedAt = other.editedAt;
    reactions = other.reactions;
  }

  bool get isImage => messageType == MessageType.image;
  bool get isAudio => messageType == MessageType.audio;
  bool get isVideo => messageType == MessageType.video;
  bool get isCall => messageType == MessageType.call;
  bool get isDocument => messageType == MessageType.document;

  /// Appel : "completed:<secondes>", "missed" ou "declined" (voir le serveur).
  String get callOutcome => content.split(':').first;
  int get callDurationSeconds => int.tryParse(content.split(':').skip(1).firstOrNull ?? '') ?? 0;

  factory SupportChatMessage.fromJson(Map<String, dynamic> json) {
    final senderId = (json['sender_id'] ?? json['sender'])?.toString() ?? '';
    final rawType = json['message_type']?.toString() ?? 'text';
    return SupportChatMessage(
      id: json['id']?.toString() ?? '',
      localId: '',
      content: json['content']?.toString() ?? '',
      imageUrl: json['image_url']?.toString(),
      audioUrl: json['audio_url']?.toString(),
      videoUrl: json['video_url']?.toString(),
      documentUrl: json['document_url']?.toString(),
      documentName: json['document_name']?.toString(),
      senderName: json['sender_name']?.toString() ?? '',
      isMe: senderId == appStore.uid,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())?.toLocal() ?? DateTime.now()
          : DateTime.now(),
      messageType: MessageType.values.where((t) => t.name == rawType).firstOrNull ?? MessageType.text,
      status: MessageStatus.sent,
      editedAt: json['edited_at']?.toString(),
      reactions: _parseReactions(json['reactions']),
      isSystem: json['is_system'] == true,
      isRead: json['is_read'] == true,
    );
  }

  /// Préfixe des discussions enregistrées sur le téléphone (hors ligne).
  static const cachePrefix = 'mison_chat_cache_';

  Map<String, dynamic> toCacheJson() => {
        'id': id,
        'content': content,
        'image_url': imageUrl,
        'audio_url': audioUrl,
        'video_url': videoUrl,
        'document_url': documentUrl,
        'document_name': documentName,
        'sender_name': senderName,
        'is_me': isMe,
        'created_at': createdAt.toIso8601String(),
        'message_type': messageType.name,
        'edited_at': editedAt,
        'reactions': reactions,
        'is_system': isSystem,
        'is_read': isRead,
      };

  factory SupportChatMessage.fromCacheJson(Map<String, dynamic> json) => SupportChatMessage(
        id: json['id']?.toString() ?? '',
        localId: '',
        content: json['content']?.toString() ?? '',
        imageUrl: json['image_url']?.toString(),
        audioUrl: json['audio_url']?.toString(),
        videoUrl: json['video_url']?.toString(),
        documentUrl: json['document_url']?.toString(),
        documentName: json['document_name']?.toString(),
        senderName: json['sender_name']?.toString() ?? '',
        isMe: json['is_me'] == true,
        createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '') ?? DateTime.now(),
        messageType: MessageType.values.where((t) => t.name == json['message_type']).firstOrNull ?? MessageType.text,
        editedAt: json['edited_at']?.toString(),
        reactions: _parseReactions(json['reactions']),
        isSystem: json['is_system'] == true,
        isRead: json['is_read'] == true,
      );

  factory SupportChatMessage.optimistic(String content) {
    final id = DateTime.now().millisecondsSinceEpoch.toString();
    return SupportChatMessage(
      id: '',
      localId: id,
      content: content,
      senderName: '',
      isMe: true,
      createdAt: DateTime.now(),
      status: MessageStatus.pending,
    );
  }

  factory SupportChatMessage.optimisticImage(String localPath, Uint8List bytes) {
    final id = DateTime.now().millisecondsSinceEpoch.toString();
    return SupportChatMessage(
      id: '',
      localId: id,
      content: localPath,
      localBytes: bytes,
      senderName: '',
      isMe: true,
      createdAt: DateTime.now(),
      messageType: MessageType.image,
      status: MessageStatus.pending,
    );
  }
}

class SupportChatService {
  WebSocketChannel? _channel;
  String? _conversationId;
  bool _isReady = false;
  bool _disposed = false;

  /// Émet l'historique initial (liste de messages)
  final _historyController = StreamController<List<SupportChatMessage>>.broadcast();

  /// Émet les nouveaux messages en temps réel
  final _newMessageController = StreamController<SupportChatMessage>.broadcast();

  /// Émet l'état de connexion (true = connecté, false = déconnecté)
  final _connectionController = StreamController<bool>.broadcast();

  /// Émet le message d'erreur envoyé par le serveur quand un message n'a pas pu être traité
  final _errorController = StreamController<String>.broadcast();
  /// Message refusé pour son contenu (numéro de téléphone) : réessayer ne
  /// servirait à rien, il faut le modifier.
  final _refusedController = StreamController<String>.broadcast();

  Stream<List<SupportChatMessage>> get historyStream => _historyController.stream;
  Stream<SupportChatMessage> get newMessageStream => _newMessageController.stream;

  // Message modifié (ou nouvelle réaction) et message supprimé pour tout le monde.
  final _updatedController = StreamController<SupportChatMessage>.broadcast();
  final _deletedController = StreamController<String>.broadcast();
  Stream<SupportChatMessage> get updatedStream => _updatedController.stream;
  Stream<String> get deletedStream => _deletedController.stream;
  /// L'autre personne a lu mes messages (coches bleues).
  final _readByOtherController = StreamController<void>.broadcast();
  Stream<void> get readByOtherStream => _readByOtherController.stream;

  /// Comme WhatsApp : « edit » {content}, « delete », « react » {emoji}.
  Future<SupportChatMessage> messageAction(String id, String action, [Map<String, dynamic>? body]) async {
    final response = await buildHttpResponse('chat/messages/$id/$action', method: HttpMethodType.POST, request: body ?? {});
    return SupportChatMessage.fromJson(await handleResponse(response) as Map<String, dynamic>);
  }
  Stream<bool> get connectionStream => _connectionController.stream;
  Stream<String> get errorStream => _errorController.stream;
  Stream<String> get refusedStream => _refusedController.stream;

  /// false : conversation en lecture seule (prestation terminée, aucune
  /// nouvelle commande en cours entre le client et le prestataire).
  bool canSend = true;

  /// Blocage (chat de commande) : j'ai bloqué l'interlocuteur, ou il m'a bloqué.
  bool blockedByMe = false;
  bool blockedMe = false;
  bool get isBlocked => blockedByMe || blockedMe;

  final _blockedController = StreamController<void>.broadcast();
  /// L'interlocuteur m'a bloqué pendant la discussion (envoi refusé).
  Stream<void> get blockedStream => _blockedController.stream;

  final _closedController = StreamController<void>.broadcast();
  Stream<void> get closedStream => _closedController.stream;
  bool get isReady => _isReady;
  String? get conversationId => _conversationId;

  /// Crée ou récupère la conversation de support
  Future<String> createOrGetConversation() async {
    _log('SupportChat: POST $_CONVERSATIONS_ENDPOINT');
    _log('SupportChat: token = ${appStore.token.isEmpty ? "VIDE" : appStore.token.substring(0, 20)}...');

    final response = await http.post(
      Uri.parse(_CONVERSATIONS_ENDPOINT),
      headers: {
        HttpHeaders.authorizationHeader: 'Bearer ${appStore.token}',
        HttpHeaders.contentTypeHeader: 'application/json',
        HttpHeaders.acceptHeader: 'application/json',
      },
    );

    _log('SupportChat: status=${response.statusCode} body=${response.body}');

    if (response.statusCode == 200 || response.statusCode == 201) {
      final body = jsonDecode(response.body);
      // L'API peut retourner directement l'id ou le nester dans "conversation"
      _conversationId = (body['id'] ?? body['conversation']?['id'])?.toString() ?? '';
      if (_conversationId!.isEmpty) throw 'Conversation ID introuvable dans la réponse';
      return _conversationId!;
    } else {
      String detail = '';
      try {
        final body = jsonDecode(response.body);
        detail = body['detail'] ?? body['message'] ?? body['error'] ?? '';
      } catch (_) {
        detail = response.body;
      }
      throw 'Erreur ${response.statusCode}${detail.isNotEmpty ? " : $detail" : ""}';
    }
  }

  /// Crée ou récupère le chat privé client ↔ ouvrier d'une commande
  Future<String> createOrGetOrderConversation(String orderId) async {
    final response = await http.post(
      Uri.parse('$_CONVERSATIONS_ENDPOINT/order'),
      headers: {
        HttpHeaders.authorizationHeader: 'Bearer ${appStore.token}',
        HttpHeaders.contentTypeHeader: 'application/json',
        HttpHeaders.acceptHeader: 'application/json',
      },
      body: jsonEncode({'order_id': orderId}),
    );

    _log('OrderChat: status=${response.statusCode} body=${response.body}');

    if (response.statusCode == 200 || response.statusCode == 201) {
      final body = jsonDecode(response.body);
      _conversationId = body['id']?.toString() ?? '';
      if (_conversationId!.isEmpty) throw 'Conversation ID introuvable dans la réponse';
      // Prestation terminée : historique lisible, plus d'envoi ni d'appel.
      canSend = body['can_send'] != false;
      _readBlocked(body);
      return _conversationId!;
    }

    String detail = '';
    try {
      final body = jsonDecode(response.body);
      detail = body['detail'] ?? body['message'] ?? body['error'] ?? '';
    } catch (_) {
      detail = response.body;
    }
    throw 'Erreur ${response.statusCode}${detail.isNotEmpty ? " : $detail" : ""}';
  }

  /// Connecte (ou reconnecte) le WebSocket
  Future<void> connect(String conversationId) async {
    _conversationId = conversationId;
    _isReady = false;
    _channel?.sink.close();

    final uri = Uri.parse('$_WS_BASE/$conversationId?token=${appStore.token}');
    _channel = WebSocketChannel.connect(uri);

    // Monter le listener AVANT await ready pour ne pas rater l'historique
    _channel!.stream.listen(
      _handleIncoming,
      onError: (e) {
        _isReady = false;
        if (!_connectionController.isClosed) _connectionController.add(false);
        _log('SupportChat WS error: $e');
      },
      onDone: () {
        _isReady = false;
        if (!_connectionController.isClosed) _connectionController.add(false);
        _log('SupportChat WS closed');
      },
    );

    await _channel!.ready;
    _isReady = true;
    if (!_connectionController.isClosed) _connectionController.add(true);
    _log('SupportChat WS ready');
  }

  /// Reconnecte le WS — rafraîchit le token si nécessaire
  Future<bool> reconnect() async {
    if (_conversationId == null || _disposed) return false;
    try {
      final refreshed = await refreshToken();
      if (!refreshed) return false;
      await connect(_conversationId!);
      return true;
    } catch (e) {
      _log('SupportChat reconnect error: $e');
      return false;
    }
  }

  void _handleIncoming(dynamic data) {
    try {
      final json = jsonDecode(data.toString()) as Map<String, dynamic>;
      final type = json['type']?.toString();

      if (type == 'history') {
        // Historique complet : {"type": "history", "messages": [...]}
        final rawList = json['messages'] as List<dynamic>? ?? [];
        final history = rawList
            .map((e) => SupportChatMessage.fromJson(e as Map<String, dynamic>))
            .toList();
        if (!_historyController.isClosed) _historyController.add(history);
      } else if (type == 'message') {
        // Nouveau message en temps réel
        final message = SupportChatMessage.fromJson(json);
        if (!_newMessageController.isClosed) _newMessageController.add(message);
        // Conversation à l'écran : le message de l'autre est lu tout de suite
        // (sinon il resterait compté « non lu » dans les pastilles).
        if (!message.isMe) _channel?.sink.add(jsonEncode({'type': 'read'}));
      } else if (type == 'message_updated') {
        if (!_updatedController.isClosed) _updatedController.add(SupportChatMessage.fromJson(json));
      } else if (type == 'messages_read') {
        if (json['reader_id']?.toString() != appStore.uid && !_readByOtherController.isClosed) {
          _readByOtherController.add(null);
        }
      } else if (type == 'message_deleted') {
        final id = json['id']?.toString() ?? '';
        if (id.isNotEmpty && !_deletedController.isClosed) _deletedController.add(id);
      } else if (type == 'error') {
        // Message refusé par le serveur : {"type": "error", "message": "..."}
        final error = json['message']?.toString() ?? 'Message non envoyé, réessayez.';
        if (json['code'] == 'conversation_closed') {
          canSend = false;
          if (!_closedController.isClosed) _closedController.add(null);
        } else if (json['code'] == 'blocked') {
          canSend = false;
          blockedMe = blockedMe || !blockedByMe;
          if (!_blockedController.isClosed) _blockedController.add(null);
        } else if (json['code'] == 'phone_number') {
          // Texte court, quel que soit celui du serveur.
          if (!_refusedController.isClosed) _refusedController.add(kPhoneNumberRefused);
          return;
        }
        if (!_errorController.isClosed) _errorController.add(error);
      }
      // Les autres événements (ex: "typing") ne sont pas des messages : on les ignore.
    } catch (e) {
      _log('SupportChat parse error: $e');
    }
  }

  /// Envoie un message texte, retourne true si envoyé, false si WS non prêt
  bool sendMessage(String content) {
    if (_channel == null || !_isReady) {
      _log('SupportChat: tentative d\'envoi mais WS non prêt');
      return false;
    }
    _channel!.sink.add(jsonEncode({'type': 'message', 'content': content}));
    _log('SupportChat: message envoyé → $content');
    return true;
  }

  /// Upload une image, retourne l'object_name ou null en cas d'erreur
  Future<String?> uploadImage(File file) async {
    if (_conversationId == null) return null;
    final ext = file.path.split('.').last.toLowerCase();
    final size = await file.length();
    _log('SupportChat uploadImage: path=${file.path} ext=$ext size=${size}B');
    final uri = Uri.parse('${BASE_URL}chat/conversations/$_conversationId/upload-image');
    final request = http.MultipartRequest('POST', uri)
      ..headers[HttpHeaders.authorizationHeader] = 'Bearer ${appStore.token}'
      ..files.add(await http.MultipartFile.fromPath('image', file.path));
    try {
      final streamed = await request.send();
      final response = await http.Response.fromStream(streamed);
      _log('SupportChat uploadImage: ${response.statusCode} ${response.body}');
      if (response.statusCode == 200 || response.statusCode == 201) {
        final body = jsonDecode(response.body);
        return body['object_name']?.toString();
      }
    } catch (e) {
      _log('SupportChat uploadImage error: $e');
    }
    return null;
  }

  /// Upload une note vocale (m4a), retourne l'object_name ou null en cas d'erreur
  Future<String?> uploadAudio(File file) async {
    if (_conversationId == null) return null;
    final uri = Uri.parse('${BASE_URL}chat/conversations/$_conversationId/upload-audio');
    final request = http.MultipartRequest('POST', uri)
      ..headers[HttpHeaders.authorizationHeader] = 'Bearer ${appStore.token}'
      ..files.add(await http.MultipartFile.fromPath('audio', file.path));
    try {
      final streamed = await request.send();
      final response = await http.Response.fromStream(streamed);
      _log('SupportChat uploadAudio: ${response.statusCode} ${response.body}');
      if (response.statusCode == 200 || response.statusCode == 201) {
        final body = jsonDecode(response.body);
        return body['object_name']?.toString();
      }
    } catch (e) {
      _log('SupportChat uploadAudio error: $e');
    }
    return null;
  }

  /// Upload une vidéo, retourne l'object_name. Échec : lève le message du
  /// serveur (ex. vidéo trop lourde) ou un message générique.
  Future<String> uploadVideo(File file) async {
    if (_conversationId == null) throw 'Discussion indisponible.';
    final uri = Uri.parse('${BASE_URL}chat/conversations/$_conversationId/upload-video');
    final request = http.MultipartRequest('POST', uri)
      ..headers[HttpHeaders.authorizationHeader] = 'Bearer ${appStore.token}'
      ..files.add(await http.MultipartFile.fromPath('video', file.path));
    http.Response response;
    try {
      response = await http.Response.fromStream(await request.send());
    } catch (e) {
      _log('SupportChat uploadVideo error: $e');
      throw "Échec de l'envoi de la vidéo, vérifiez votre connexion.";
    }
    _log('SupportChat uploadVideo: ${response.statusCode} ${response.body}');
    final body = response.body.isNotEmpty ? jsonDecode(response.body) : null;
    if ((response.statusCode == 200 || response.statusCode == 201) && body is Map && body['object_name'] != null) {
      return body['object_name'].toString();
    }
    throw (body is Map ? body['detail']?.toString() : null) ?? "Échec de l'envoi de la vidéo.";
  }

  /// Envoie une vidéo via WS, retourne true si envoyé
  bool sendVideoMessage(String objectName) {
    if (_channel == null || !_isReady) {
      _log('SupportChat: tentative d\'envoi vidéo mais WS non prêt');
      return false;
    }
    _channel!.sink.add(jsonEncode({
      'type': 'message',
      'message_type': 'video',
      'content': objectName,
    }));
    return true;
  }

  /// Envoie une note vocale via WS, retourne true si envoyé
  bool sendAudioMessage(String objectName) {
    if (_channel == null || !_isReady) {
      _log('SupportChat: tentative d\'envoi audio mais WS non prêt');
      return false;
    }
    _channel!.sink.add(jsonEncode({
      'type': 'message',
      'message_type': 'audio',
      'content': objectName,
    }));
    return true;
  }

  /// Envoie un message image via WS, retourne true si envoyé
  bool sendImageMessage(String objectName) {
    if (_channel == null || !_isReady) {
      _log('SupportChat: tentative d\'envoi image mais WS non prêt');
      return false;
    }
    _channel!.sink.add(jsonEncode({
      'type': 'message',
      'message_type': 'image',
      'content': objectName,
    }));
    _log('SupportChat: image envoyée → $objectName');
    return true;
  }

  // ── Modération (chat de commande) ─────────────────────────────────────────

  void _readBlocked(Map body) {
    blockedByMe = body['blocked_by_me'] == true;
    blockedMe = body['blocked_me'] == true;
  }

  Future<http.Response> _postModeration(String action, Map<String, dynamic> body) {
    return http.post(
      Uri.parse('$_CONVERSATIONS_ENDPOINT/$_conversationId/$action'),
      headers: {
        HttpHeaders.authorizationHeader: 'Bearer ${appStore.token}',
        HttpHeaders.contentTypeHeader: 'application/json',
        HttpHeaders.acceptHeader: 'application/json',
      },
      body: jsonEncode(body),
    );
  }

  /// Signale un message de l'interlocuteur ([messageId]) ou l'interlocuteur
  /// lui-même. Retourne true si le signalement est envoyé.
  Future<bool> report({String? messageId, required String reason}) async {
    if (_conversationId == null) return false;
    try {
      final response = await _postModeration('report', {
        if (messageId != null) 'message_id': messageId,
        'reason': reason,
      });
      _log('OrderChat report: ${response.statusCode}');
      return response.statusCode == 201;
    } catch (e) {
      _log('OrderChat report error: $e');
      return false;
    }
  }

  /// Bloque (ou débloque) l'interlocuteur. Retourne true si c'est fait.
  Future<bool> setBlocked(bool blocked, {String reason = 'other'}) async {
    if (_conversationId == null) return false;
    try {
      final response = await _postModeration(blocked ? 'block' : 'unblock', {'reason': reason});
      _log('OrderChat ${blocked ? 'block' : 'unblock'}: ${response.statusCode}');
      if (response.statusCode != 200) return false;
      final body = jsonDecode(response.body) as Map;
      canSend = body['can_send'] != false;
      _readBlocked(body);
      return true;
    } catch (e) {
      _log('OrderChat block error: $e');
      return false;
    }
  }

  void dispose() {
    _disposed = true;
    _channel?.sink.close();
    _historyController.close();
    _updatedController.close();
    _readByOtherController.close();
    _deletedController.close();
    _newMessageController.close();
    _connectionController.close();
    _errorController.close();
    _refusedController.close();
    _closedController.close();
    _blockedController.close();
  }
}

/// Journaux de ce fichier : données sensibles toujours masquées (jetons,
/// codes, noms, numéros), voir log_redact.dart.
void _log(Object? value) => nb_log.log(redactForLog(value));
