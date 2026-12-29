import 'package:dio/dio.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../config/app_config.dart';

/// Result of an update check against GitHub Releases.
///
/// - When [error] is non-null, the check failed (network timeout, rate limit,
///   etc.) — callers must report the failure rather than claiming "up to date".
/// - When [cancelled] is true, the user cancelled the in-flight check.
typedef UpdateCheckResult = ({
  bool hasUpdate,
  bool cancelled,
  String? currentVersion,
  String? latestVersion,
  String? htmlUrl,
  String? releaseNotes,
  String? error,
});

/// Checks GitHub Releases for a version newer than the installed one.
Future<UpdateCheckResult> checkForUpdate({
  Dio? dio,
  CancelToken? cancelToken,
  String? installedVersion,
}) async {
  String? current = installedVersion;
  try {
    current ??= (await PackageInfo.fromPlatform()).version;
    final client = dio ??
        Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 10),
            receiveTimeout: const Duration(seconds: 15),
          ),
        );
    final response = await client.get<Map<String, dynamic>>(
      'https://api.github.com/repos/${AppConfig.githubRepo}/releases/latest',
      cancelToken: cancelToken,
      options: Options(
        headers: {
          // GitHub API rejects requests without a User-Agent.
          'User-Agent': AppConfig.appName,
          'Accept': 'application/vnd.github+json',
        },
      ),
    );
    final data = response.data;
    if (data == null) {
      return (
        hasUpdate: false,
        cancelled: false,
        currentVersion: current,
        latestVersion: null,
        htmlUrl: null,
        releaseNotes: null,
        error: '服务器返回数据为空',
      );
    }

    final tag = (data['tag_name'] ?? '').toString().trim();
    final latest =
        (tag.startsWith('v') || tag.startsWith('V')) ? tag.substring(1) : tag;
    if (latest.isEmpty) {
      return (
        hasUpdate: false,
        cancelled: false,
        currentVersion: current,
        latestVersion: null,
        htmlUrl: null,
        releaseNotes: null,
        error: '未获取到有效的远端版本号',
      );
    }
    final rawUrl = (data['html_url'] ?? '').toString().trim();
    final url = rawUrl.isNotEmpty
        ? rawUrl
        : 'https://github.com/${AppConfig.githubRepo}/releases/latest';
    final notes = (data['body'] ?? '').toString().trim();

    return (
      hasUpdate: compareVersions(latest, current) > 0,
      cancelled: false,
      currentVersion: current,
      latestVersion: latest,
      htmlUrl: url,
      releaseNotes: notes.isEmpty ? null : notes,
      error: null,
    );
  } on DioException catch (e) {
    if (e.type == DioExceptionType.cancel) {
      return (
        hasUpdate: false,
        cancelled: true,
        currentVersion: current,
        latestVersion: null,
        htmlUrl: null,
        releaseNotes: null,
        error: null,
      );
    }
    return (
      hasUpdate: false,
      cancelled: false,
      currentVersion: current,
      latestVersion: null,
      htmlUrl: null,
      releaseNotes: null,
      error: _describeDioError(e),
    );
  } catch (e) {
    return (
      hasUpdate: false,
      cancelled: false,
      currentVersion: current,
      latestVersion: null,
      htmlUrl: null,
      releaseNotes: null,
      error: '$e',
    );
  }
}

String _describeDioError(DioException e) {
  final status = e.response?.statusCode;
  if (e.type == DioExceptionType.connectionTimeout ||
      e.type == DioExceptionType.sendTimeout ||
      e.type == DioExceptionType.receiveTimeout) {
    return '连接 GitHub 超时，请检查网络或代理设置';
  }
  if (e.type == DioExceptionType.connectionError) {
    return '无法连接 GitHub，请检查网络或代理设置';
  }
  if (status == 403) {
    return 'GitHub API 访问受限（403），请稍后再试';
  }
  if (status == 404) {
    return '尚未找到已发布的版本（404）';
  }
  if (status != null) {
    return '请求失败（HTTP $status）';
  }
  return e.message ?? '网络请求失败';
}

/// Compares two semantic versions (`major.minor.patch`, ignoring `+build`
/// metadata and ranking stable releases above `-prerelease` of the same
/// core numbers). Returns >0 when [a] is newer, <0 when older, 0 when equal.
int compareVersions(String a, String b) {
  final pa = _parseVersion(a);
  final pb = _parseVersion(b);
  for (var i = 0; i < 3; i++) {
    final d = pa.numbers[i] - pb.numbers[i];
    if (d != 0) return d;
  }
  if (pa.prerelease == pb.prerelease) return 0;
  if (pa.prerelease == null) return 1;
  if (pb.prerelease == null) return -1;
  return pa.prerelease!.compareTo(pb.prerelease!);
}

({List<int> numbers, String? prerelease}) _parseVersion(String raw) {
  var v = raw.trim();
  if (v.startsWith('v') || v.startsWith('V')) {
    v = v.substring(1).trim();
  }
  // Strip `+build` metadata (e.g. `1.22.4+134` -> `1.22.4`).
  final plusIdx = v.indexOf('+');
  if (plusIdx >= 0) {
    v = v.substring(0, plusIdx);
  }
  String? prerelease;
  final dashIdx = v.indexOf('-');
  if (dashIdx >= 0) {
    final tail = v.substring(dashIdx + 1).trim();
    if (tail.isNotEmpty) prerelease = tail;
    v = v.substring(0, dashIdx);
  }

  final parts = v.split('.');
  final out = [0, 0, 0];
  for (var i = 0; i < 3 && i < parts.length; i++) {
    out[i] = int.tryParse(parts[i].trim()) ?? 0;
  }
  return (numbers: out, prerelease: prerelease);
}
