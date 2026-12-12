// Realtime push over MQTT: subscribes to notification topics, raises local
// notifications and tracks the unread badge count.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/recording.dart';

// A push received from the self-hosted MQTT broker.
class PushMessage {
  PushMessage({
    required this.messageId,
    required this.title,
    required this.body,
    required this.targetScreen,
    required this.targetId,
    required this.createdAt,
  });

  final int messageId;
  final String title;
  final String body;
  final String targetScreen;
  final String targetId;
  final DateTime createdAt;

  /// Parses the REST `/messages` item shape (snake_case DB fields).
  factory PushMessage.fromItem(Map<String, dynamic> json) => PushMessage(
        messageId: (json['id'] as num?)?.toInt() ?? 0,
        title: json['title'] as String? ?? '',
        body: json['body'] as String? ?? '',
        targetScreen: json['target_screen'] as String? ?? 'message',
        targetId: json['target_id'] as String? ?? '',
        createdAt: DateTime.tryParse(json['created_at'] as String? ?? '')?.toLocal() ?? DateTime.now(),
      );

  factory PushMessage.fromJson(Map<String, dynamic> json) => PushMessage(
        messageId: (json['message_id'] as num?)?.toInt() ?? 0,
        title: json['title'] as String? ?? '',
        body: json['body'] as String? ?? '',
        targetScreen: json['target_screen'] as String? ?? 'message',
        targetId: json['target_id'] as String? ?? '',
        createdAt: DateTime.tryParse(json['created_at'] as String? ?? '')?.toLocal() ?? DateTime.now(),
      );
}

/// Connects to the server's MQTT broker, subscribes to the user's push topics
/// and raises local notifications. Also caches the latest messages for the
/// in-app message list.
class PushService extends ChangeNotifier {
  PushService({this.onOpenTarget});

  /// Invoked when a notification (or list item) should navigate somewhere.
  final void Function(PushMessage msg)? onOpenTarget;

  final _notifications = FlutterLocalNotificationsPlugin();
  final List<PushMessage> _messages = [];
  final StreamController<PushMessage> _incoming = StreamController.broadcast();

  MqttServerClient? _client;
  StreamSubscription<List<MqttReceivedMessage<MqttMessage>>>? _sub;
  Timer? _reconnectTimer;
  String? _brokerHost;
  int _brokerPort = 1883;
  int? _userId;
  bool _initialized = false;
  bool _connected = false;
  bool _connecting = false;
  String? _lastError;
  final Set<int> _readIds = {};
  static const _kReadIds = 'push_read_ids';

  List<PushMessage> get messages => List.unmodifiable(_messages);
  Stream<PushMessage> get incoming => _incoming.stream;
  bool get connected => _connected;
  bool get connecting => _connecting;
  String? get lastError => _lastError;
  String? get brokerHost => _brokerHost;

  /// Number of unread notifications (shown as the tab badge).
  int get unreadCount => _messages.where((m) => !isRead(m)).length;

  bool isRead(PushMessage m) => _readIds.contains(m.messageId);

  Future<void> markRead(PushMessage m) async {
    if (m.messageId == 0 || _readIds.contains(m.messageId)) return;
    _readIds.add(m.messageId);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kReadIds, _readIds.map((e) => '$e').toList());
  }

  Future<void> markAllRead() async {
    for (final m in _messages) {
      _readIds.add(m.messageId);
    }
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kReadIds, _readIds.map((e) => '$e').toList());
  }

  Future<void> _loadReadIds() async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_kReadIds) ?? const [];
    for (final s in list) {
      final id = int.tryParse(s);
      if (id != null) _readIds.add(id);
    }
  }

  // New channel id: Android channels are immutable once created, so bumping
  // the id is the only way to force High importance + sound after a previous
  // channel may have been created without them. v4 bundles a sound file in
  // res/raw — the most reliable option across ROMs (a content:// system sound
  // URI can be unresolvable and leave the channel silent).
  static const _channelId = 'wss_radio_push_v4';
  static const _soundResource = RawResourceAndroidNotificationSound('notification_chime');

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    await _loadReadIds();

    const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
    const iosSettings = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );
    await _notifications.initialize(
      const InitializationSettings(android: androidSettings, iOS: iosSettings),
      onDidReceiveNotificationResponse: (resp) {
        final payload = resp.payload;
        if (payload == null || payload.isEmpty) return;
        try {
          final msg = PushMessage.fromJson(jsonDecode(payload) as Map<String, dynamic>);
          onOpenTarget?.call(msg);
        } catch (_) {}
      },
    );

    // Android 13+ requires an explicit runtime permission for notifications.
    final android = _notifications
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    final granted = await android?.requestNotificationsPermission();
    debugPrint('notification permission granted: $granted');
    // Max-importance channel with a bundled sound: heads-up banner + ring +
    // vibrate. The sound is shipped in res/raw/notification_chime.wav.
    await android?.createNotificationChannel(const AndroidNotificationChannel(
      _channelId,
      '推送通知',
      description: '录音与系统消息推送（响铃）',
      importance: Importance.max,
      playSound: true,
      sound: _soundResource,
      enableVibration: true,
      showBadge: true,
    ));
  }

  /// Connects and subscribes. [host] is the API host (same machine as broker).
  /// [userId] adds the per-user topic on top of the broadcast topic.
  Future<void> connect({required String host, int port = 1883, int? userId, String? topicPrefix}) async {
    _brokerHost = host;
    _brokerPort = port;
    _userId = userId;
    await _connect(topicPrefix ?? 'wss-radio');
  }

  Future<void> _connect(String topicPrefix) async {
    final host = _brokerHost;
    if (host == null) return;
    await _disconnect();
    _connecting = true;
    notifyListeners();

    final client = MqttServerClient.withPort(host, 'wss-radio-app-${_userId ?? 0}-${DateTime.now().millisecondsSinceEpoch}', _brokerPort)
      ..keepAlivePeriod = 30
      ..connectTimeoutPeriod = 8000
      ..autoReconnect = true
      ..logging(on: false)
      ..onConnected = () {
        _connected = true;
        _lastError = null;
        notifyListeners();
      }
      ..onDisconnected = () {
        _connected = false;
        notifyListeners();
      }
      ..onAutoReconnected = () {
        _connected = true;
        _lastError = null;
        notifyListeners();
      };

    try {
      await client.connect();
      if (client.connectionStatus?.state != MqttConnectionState.connected) {
        throw Exception('MQTT 连接被拒绝: ${client.connectionStatus?.returnCode}');
      }
    } catch (e) {
      _lastError = _describeError(e);
      _connected = false;
      _connecting = false;
      notifyListeners();
      try {
        client.disconnect();
      } catch (_) {}
      _scheduleReconnect(topicPrefix);
      return;
    }

    final topics = ['$topicPrefix/all'];
    if (_userId != null) topics.add('$topicPrefix/user/$_userId');
    for (final t in topics) {
      final tok = client.subscribe(t, MqttQos.atLeastOnce);
      // mqtt_client's subscribe is sync but logs errors; verify by sending.
      if (tok == null) {
        debugPrint('subscribe failed for $t');
      }
    }

    _client = client;
    _connected = true;
    _connecting = false;
    _sub = client.updates?.listen((events) {
      for (final e in events) {
        final payload = e.payload as MqttPublishMessage;
        // mqtt_client's bytesToStringAsString decodes byte-by-byte as Latin-1,
        // which mangles multi-byte UTF-8 (Chinese). Decode as UTF-8 instead.
        final text = utf8.decode(payload.payload.message, allowMalformed: true);
        _handlePayload(text);
      }
    });
    notifyListeners();
  }

  String _describeError(Object e) {
    final s = e.toString();
    if (s.contains('Connection refused') || s.contains('SocketException')) {
      return '无法连接推送服务器（$brokerHost:$_brokerPort），请检查服务器地址与网络';
    }
    if (s.contains('timeout') || s.contains('Timeout')) {
      return '推送服务器连接超时（$brokerHost:$_brokerPort）';
    }
    return s;
  }

  void _handlePayload(String text) {
    try {
      final msg = PushMessage.fromJson(jsonDecode(text) as Map<String, dynamic>);
      _messages.insert(0, msg);
      if (_messages.length > 200) _messages.removeLast();
      _showNotification(msg);
      _incoming.add(msg);
      notifyListeners();
    } catch (e) {
      debugPrint('push parse failed: $e');
    }
  }

  Future<void> _showNotification(PushMessage msg) async {
    try {
      await _notifications.show(
        msg.messageId == 0
            ? DateTime.now().millisecondsSinceEpoch.remainder(1 << 31)
            : msg.messageId,
        msg.title,
        msg.body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            _channelId,
            '推送通知',
            channelDescription: '录音与系统消息推送（响铃）',
            importance: Importance.max,
            priority: Priority.max,
            enableVibration: true,
            playSound: true,
            sound: _soundResource,
            ticker: msg.title,
            category: AndroidNotificationCategory.message,
            visibility: NotificationVisibility.public,
            icon: '@mipmap/ic_launcher',
          ),
          iOS: const DarwinNotificationDetails(
            presentAlert: true,
            presentSound: true,
            presentBanner: true,
            interruptionLevel: InterruptionLevel.timeSensitive,
          ),
        ),
        payload: jsonEncode({
          'message_id': msg.messageId,
          'title': msg.title,
          'body': msg.body,
          'target_screen': msg.targetScreen,
          'target_id': msg.targetId,
          'created_at': msg.createdAt.toIso8601String(),
        }),
      );
    } catch (e) {
      debugPrint('show notification failed: $e');
    }
  }

  /// Opens the system notification settings for this app so the user can check
  /// whether the channel/permission was muted by the OS.
  Future<void> openNotificationSettings() async {
    await _channel.invokeMethod('openNotificationSettings');
  }

  static const _channel = MethodChannel('wss_radio/settings');

  /// Whether notifications are currently enabled for the app (Android 13+).
  Future<bool?> notificationsEnabled() async {
    final android = _notifications
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    return android?.areNotificationsEnabled();
  }

  /// Local self-test notification from the Settings page, so users can verify
  /// that notification permission and channel settings work.
  Future<void> showTestNotification() async {
    await _showNotification(PushMessage(
      messageId: DateTime.now().millisecondsSinceEpoch.remainder(1 << 31),
      title: '测试通知',
      body: '如果你看到了这条通知，说明通知权限和渠道正常',
      targetScreen: 'message',
      targetId: '',
      createdAt: DateTime.now(),
    ));
  }

  void _scheduleReconnect(String topicPrefix) {
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 10), () {
      if (_client != null || _connecting) return;
      unawaited(_connect(topicPrefix));
    });
  }

  /// Reconnect with a new host (e.g. after the user edits the server address).
  Future<void> reconnect({required String host, int port = 1883, int? userId, String? topicPrefix}) async {
    _brokerHost = host;
    _brokerPort = port;
    _userId = userId;
    await _connect(topicPrefix ?? 'wss-radio');
  }

  Future<void> _disconnect() async {
    await _sub?.cancel();
    _sub = null;
    try {
      _client?.disconnect();
    } catch (_) {}
    _client = null;
    _connected = false;
  }

  /// Merges server history into the list. With [replace] (first page) the
  /// server order is authoritative; otherwise older pages are appended.
  void mergeHistory(List<PushMessage> history, {bool replace = false}) {
    if (replace) {
      _messages
        ..clear()
        ..addAll(history);
    } else {
      final ids = _messages.map((m) => m.messageId).toSet();
      for (final m in history) {
        if (!ids.contains(m.messageId)) _messages.add(m);
      }
    }
    _messages.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    notifyListeners();
  }

  /// Clears cached history (live pushes are kept if arriving later).
  void clearHistory() {
    _messages.clear();
    notifyListeners();
  }

  /// Removes messages from the in-memory list after a server-side hide/delete.
  void removeLocal(Iterable<int> ids) {
    final set = ids.toSet();
    _messages.removeWhere((m) => set.contains(m.messageId));
    notifyListeners();
  }

  /// Converts a message to the model used by the list UI (which also feeds the
  /// player page for 'player' targets).
  Recording? noopRecording() => null;

  Future<void> shutdown() async {
    _reconnectTimer?.cancel();
    await _disconnect();
  }

  @override
  void dispose() {
    _reconnectTimer?.cancel();
    _sub?.cancel();
    _client?.disconnect();
    _incoming.close();
    super.dispose();
  }
}
