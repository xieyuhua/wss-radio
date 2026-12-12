// Keeps recording alive in the background: foreground service notification,
// battery-optimization exemption and boot-time state restoration.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _kUserEnabled = 'keep_alive_user_enabled';

// Manages Android foreground-service keep-alive so the recording/upload and
/// MQTT connection survive the app leaving the foreground.
class KeepAliveService {
  /// Must be called once before [start].
  static Future<void> init() async {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'wss_radio_keepalive',
        channelName: '后台保活',
        channelDescription: '保持录音上传与消息推送连接',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(showNotification: false),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
  }

  static Future<bool> isRunning() => FlutterForegroundTask.isRunningService;

  /// Requests notification + battery-optimization exemptions, then starts the
  /// foreground service. Returns true on success.
  ///
  /// [recording] selects the notification text: during a recording we show a
  /// "录音中" notice; the persistent keep-alive shows a quieter generic notice.
  static Future<bool> start({bool recording = false}) async {
    if (!Platform.isAndroid) return false;
    await FlutterForegroundTask.requestNotificationPermission();
    if (await FlutterForegroundTask.isIgnoringBatteryOptimizations == false) {
      await FlutterForegroundTask.requestIgnoreBatteryOptimization();
    }
    await FlutterForegroundTask.startService(
      serviceId: 1001,
      notificationTitle: recording ? '正在录音' : '云录音正在运行',
      notificationText: recording ? '正在录音并实时上传' : '录音上传与消息推送保持连接',
      callback: keepAliveCallback,
    );
    return await FlutterForegroundTask.isRunningService;
  }

  static Future<void> stop() async {
    await FlutterForegroundTask.stopService();
  }

  /// Whether the user explicitly turned on keep-alive in Settings.
  static Future<bool> isUserEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kUserEnabled) ?? false;
  }

  static Future<void> setUserEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kUserEnabled, value);
  }

  /// Starts before recording. If a service is already running (keep-alive),
  /// update its notification to the "录音中" text; otherwise start a recording
  /// service that is stopped when the recording ends (unless the user opted in).
  static Future<void> startForRecording() async {
    if (!Platform.isAndroid) return;
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.updateService(
        notificationTitle: '正在录音',
        notificationText: '正在录音并实时上传',
      );
      return;
    }
    await start(recording: true);
  }

  /// Stops the service started for recording unless the user opted in. When the
  /// user keeps keep-alive on, revert the notification to the generic text.
  static Future<void> stopAfterRecordingUnlessUserEnabled() async {
    if (!Platform.isAndroid) return;
    if (!await FlutterForegroundTask.isRunningService) return;
    if (await isUserEnabled()) {
      await FlutterForegroundTask.updateService(
        notificationTitle: '云录音正在运行',
        notificationText: '录音上传与消息推送保持连接',
      );
      return;
    }
    await stop();
  }

  /// Whether the app is already exempt from battery optimization.
  static Future<bool> isBatteryOptimizationIgnored() =>
      FlutterForegroundTask.isIgnoringBatteryOptimizations;

  /// Shows the system prompt asking to ignore battery optimization.
  static Future<void> openBatterySettings() async {
    await FlutterForegroundTask.requestIgnoreBatteryOptimization();
  }

  static const _channel = MethodChannel('wss_radio/settings');

  /// Opens this app's system "应用详情" page (ACTION_APPLICATION_DETAILS_SETTINGS).
  /// On most Chinese ROMs that page contains the auto-start / background-run
  /// switches, so the user can enable them there directly.
  static Future<void> openAutoStartSettings() async {
    try {
      await _channel.invokeMethod('openAppSettings');
    } catch (_) {
      await FlutterForegroundTask.requestIgnoreBatteryOptimization();
    }
  }
}

/// Minimal isolate entrypoint; the actual work happens in the main isolate
/// (MQTT + uploads), this just keeps the process alive.
@pragma('vm:entry-point')
void keepAliveCallback() {
  FlutterForegroundTask.setTaskHandler(_KeepAliveHandler());
}

class _KeepAliveHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    debugPrint('keep-alive foreground task started');
  }

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp) async {}
}
