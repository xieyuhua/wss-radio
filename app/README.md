# 云录音 App (Flutter)

配套服务端：`../server`。使用说明见仓库根目录的 README。

## 环境

- Flutter 3.22.2（Dart 3.4）
- Android SDK：platform 34、build-tools 33.0.1、minSdk 23
- JDK 17（Android Studio 自带 JBR 即可）
- Gradle 8.13 / AGP 8.1.0 / Kotlin 1.8.21

本项目已完成平台脚手架生成（`android/`、`ios/`）。

## 构建

```bash
cd app
flutter pub get
flutter build apk --release     # 产物: build/app/outputs/flutter-apk/app-release.apk
flutter build apk --debug       # 调试版
```

国内网络环境建议设置 Flutter 中国镜像（否则引擎 AAR 从 storage.googleapis.com 下载会失败）：

```bash
export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
```

`android/settings.gradle` 已内置阿里云 Maven 镜像；`android/gradle.properties` 设置了较短的 HTTP 超时。

## 依赖说明

`pubspec.yaml` 中对 `record_linux` 做了 `dependency_overrides`：
record 5.2.1 自带的 record_linux 0.7.2 未实现 `startStream`，会导致 Dart 编译失败，覆盖为 1.x 修复版。
App 仅面向 Android/iOS，Linux 实现不参与构建。

## 服务器地址

默认 `http://10.0.2.2:8080`（Android 模拟器访问宿主机）。登录页底部「服务器」可修改，真机请填局域网 IP。

## 录音格式

采用 PCM16 流式录制（16kHz / 单声道 / 5 秒一片），服务端按 `audio/pcm;rate=16000;channels=1` 参数转码为 MP3。
选择 PCM 是为了让 Android 与 iOS 走同一路径，避免各端容器格式不一致。

## 权限

- Android：`RECORD_AUDIO`、`INTERNET`、`FOREGROUND_SERVICE(_MICROPHONE)`、`POST_NOTIFICATIONS`；
  `usesCleartextTraffic=true` 允许 http 调试。
- iOS：`NSMicrophoneUsageDescription`、`UIBackgroundModes: audio`。
