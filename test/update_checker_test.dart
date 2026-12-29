import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/network/update_checker.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

void main() {
  test('compareVersions strips +build metadata and ranks stable above prerelease', () {
    expect(compareVersions('1.22.5', '1.22.5+135'), 0);
    expect(compareVersions('v1.22.5', '1.22.4+134'), greaterThan(0));
    expect(compareVersions('1.22.4', '1.22.5+135'), lessThan(0));
    expect(compareVersions('1.22.5', '1.22.5-beta.1'), greaterThan(0));
  });

  test('checkForUpdate detects newer version and extracts release notes', () async {
    final dio = Dio();
    dio.httpClientAdapter = _FakeAdapter(
      (_) async => ResponseBody.fromString(
        jsonEncode({
          'tag_name': 'v1.22.5',
          'html_url': 'https://github.com/99cz99/paracosm/releases/tag/v1.22.5',
          'body': '修复检查更新超时与版本解析问题',
        }),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      ),
    );

    final newer = await checkForUpdate(
      dio: dio,
      installedVersion: '1.22.4+134',
    );
    expect(newer.error, isNull);
    expect(newer.hasUpdate, isTrue);
    expect(newer.latestVersion, '1.22.5');
    expect(newer.releaseNotes, '修复检查更新超时与版本解析问题');

    final same = await checkForUpdate(
      dio: dio,
      installedVersion: '1.22.5+135',
    );
    expect(same.error, isNull);
    expect(same.hasUpdate, isFalse);
  });

  test('checkForUpdate surfaces timeout and rate-limit errors instead of claiming up-to-date', () async {
    final timeoutDio = Dio();
    timeoutDio.httpClientAdapter = _FakeAdapter(
      (options) async => throw DioException.connectionTimeout(
        timeout: const Duration(seconds: 10),
        requestOptions: options,
      ),
    );
    final timedOut = await checkForUpdate(
      dio: timeoutDio,
      installedVersion: '1.22.4',
    );
    expect(timedOut.hasUpdate, isFalse);
    expect(timedOut.error, contains('超时'));

    final rateLimitedDio = Dio();
    rateLimitedDio.httpClientAdapter = _FakeAdapter(
      (_) async => ResponseBody.fromString(
        jsonEncode({'message': 'API rate limit exceeded'}),
        403,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      ),
    );
    final limited = await checkForUpdate(
      dio: rateLimitedDio,
      installedVersion: '1.22.4',
    );
    expect(limited.hasUpdate, isFalse);
    expect(limited.error, contains('403'));
  });
}
