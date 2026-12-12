import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

import '../services/upgrade_service.dart';

/// Shows the update prompt. On "立即更新" the APK is downloaded inside the app
/// (with a progress bar) and then the system installer is launched — no browser
/// detour. Force updates cannot be dismissed except by updating.
Future<void> showUpgradeDialog(BuildContext context, UpgradeResult r) async {
  if (!r.hasUpdate) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: !r.forceUpdate,
    builder: (ctx) => PopScope(
      canPop: !r.forceUpdate,
      child: _UpgradeDialogBody(result: r),
    ),
  );
}

class _UpgradeDialogBody extends StatefulWidget {
  const _UpgradeDialogBody({required this.result});
  final UpgradeResult result;

  @override
  State<_UpgradeDialogBody> createState() => _UpgradeDialogBodyState();
}

class _UpgradeDialogBodyState extends State<_UpgradeDialogBody> {
  bool _downloading = false;
  double _progress = 0;
  String? _error;

  Future<void> _startDownload() async {
    final r = widget.result;
    if (r.downloadUrl.isEmpty) {
      setState(() => _error = '未配置下载地址');
      return;
    }
    setState(() {
      _downloading = true;
      _error = null;
      _progress = 0;
    });
    try {
      final dir = await getTemporaryDirectory();
      final path = '${dir.path}/wss-radio-${r.latestVersion}.apk';
      final partPath = '$path.part';
      final part = File(partPath);

      // Resume from a previous partial download when possible (HTTP Range).
      var startByte = 0;
      if (await part.exists()) {
        startByte = await part.length();
      }

      final dio = Dio(BaseOptions(
        receiveTimeout: const Duration(minutes: 5),
        followRedirects: true,
      ));

      final raf = await part.open(mode: startByte > 0 ? FileMode.append : FileMode.write);
      try {
        final response = await dio.get<ResponseBody>(
          r.downloadUrl,
          options: Options(
            responseType: ResponseType.stream,
            headers: startByte > 0 ? {'Range': 'bytes=$startByte-'} : null,
            validateStatus: (code) => code != null && (code == 200 || code == 206),
          ),
        );
        // If the server ignored Range (200), restart from zero.
        if (startByte > 0 && response.statusCode == 200) {
          await raf.truncate(0);
          startByte = 0;
        }
        final contentLength = int.tryParse(
                response.headers.value('content-length') ?? '') ??
            0;
        final total = startByte + contentLength;
        var received = startByte;
        await for (final chunk in response.data!.stream) {
          await raf.writeFrom(chunk);
          received += chunk.length;
          if (total > 0 && mounted) {
            setState(() => _progress = received / total);
          }
        }
      } finally {
        await raf.close();
      }

      // Move the completed .part into the final .apk path.
      final apk = File(path);
      if (await apk.exists()) await apk.delete();
      await part.rename(path);

      if (!mounted) return;
      // Launch the system package installer. open_filex maps .apk to
      // application/vnd.android.package-archive and uses a FileProvider.
      final res = await OpenFilex.open(path);
      if (!mounted) return;
      if (res.type != ResultType.done) {
        setState(() {
          _downloading = false;
          _error = '无法启动安装器：${res.message}（请允许“安装未知应用”权限）';
        });
        return;
      }
      setState(() => _downloading = false);
      if (!widget.result.forceUpdate) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _error = '下载失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.result;
    final pct = (_progress * 100).clamp(0, 100).toStringAsFixed(0);
    return AlertDialog(
      title: Text(r.forceUpdate ? '需要更新才能继续使用' : '发现新版本'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('当前版本：${r.currentVersion}'),
          const SizedBox(height: 4),
          Text('最新版本：${r.latestVersion}'),
          if (r.releaseNotes.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('更新说明', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(r.releaseNotes),
          ],
          if (_downloading) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(value: _progress > 0 ? _progress : null),
            const SizedBox(height: 6),
            Text('正在下载 $pct%', style: const TextStyle(fontSize: 12)),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!,
                style: TextStyle(
                    fontSize: 12, color: Theme.of(context).colorScheme.error)),
          ],
        ],
      ),
      actions: [
        if (!r.forceUpdate)
          TextButton(
            onPressed: _downloading ? null : () => Navigator.pop(context),
            child: const Text('稍后'),
          ),
        FilledButton(
          onPressed: _downloading ? null : _startDownload,
          child: Text(_downloading ? '下载中…' : '立即更新'),
        ),
      ],
    );
  }
}
