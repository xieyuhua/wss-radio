import 'package:dio/dio.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Result of an update check.
class UpgradeResult {
  UpgradeResult({
    required this.hasUpdate,
    required this.forceUpdate,
    required this.currentVersion,
    required this.latestVersion,
    this.downloadUrl = '',
    this.releaseNotes = '',
  });

  final bool hasUpdate;
  final bool forceUpdate;
  final String currentVersion;
  final String latestVersion;
  final String downloadUrl;
  final String releaseNotes;
}

/// Checks the server for a newer app build. Version precedence is by
/// Android versionCode (integer), falling back to semver comparison.
class UpgradeService {
  UpgradeService(this._dio);
  final Dio _dio;

  Future<UpgradeResult?> check(String baseUrl) async {
    try {
      final info = await PackageInfo.fromPlatform();
      final currentCode = int.tryParse(info.buildNumber) ?? 0;

      final resp = await _dio.get(
        '$baseUrl/api/v1/app/upgrade',
        options: Options(receiveTimeout: const Duration(seconds: 8)),
      );
      final data = resp.data as Map<String, dynamic>;
      final latestCode = (data['version_code'] as num?)?.toInt() ?? 0;
      final minCode = (data['min_version_code'] as num?)?.toInt() ?? 0;
      final latestVersion = data['version'] as String? ?? '';

      final hasUpdate = latestCode > currentCode;
      if (!hasUpdate) {
        return UpgradeResult(
          hasUpdate: false,
          forceUpdate: false,
          currentVersion: '${info.version}+${info.buildNumber}',
          latestVersion: latestVersion,
        );
      }
      return UpgradeResult(
        hasUpdate: true,
        forceUpdate: minCode > 0 && currentCode < minCode,
        currentVersion: '${info.version}+${info.buildNumber}',
        latestVersion: latestVersion,
        downloadUrl: data['download_url'] as String? ?? '',
        releaseNotes: data['release_notes'] as String? ?? '',
      );
    } catch (_) {
      return null;
    }
  }
}
