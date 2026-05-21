import 'dart:async';
import 'dart:typed_data';

import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:dio/dio.dart';
import 'package:dio_http2_adapter/dio_http2_adapter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('prepares request and lowercases HTTP/2 headers', () async {
    final core = _FakeCore(
      prepare: (request) => ApproovPreparedRequest.fromRequest(
        request,
        bodyStream: request.bodyBytes == null
            ? null
            : Stream<Uint8List>.value(request.bodyBytes!),
      ),
    );
    final http2 = _RecordingAdapter([
      ResponseBody.fromString('ok', 200),
    ]);
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      http2Adapter: http2,
    );

    final response = await adapter.fetch(
      _options('POST', 'https://api.example.com/v1/data',
          headers: {'X-Test': '1'}),
      Stream<Uint8List>.value(Uint8List.fromList([1, 2, 3])),
      null,
    );

    expect(response.statusCode, 200);
    expect(core.requests, hasLength(1));
    expect(core.requests.single.bodyBytes, [1, 2, 3]);
    expect(http2.requests.single.headers, containsPair('x-test', '1'));
    expect(http2.requests.single.followRedirects, isFalse);
    expect(await http2.bodies.single!.toList(), [
      Uint8List.fromList([1, 2, 3]),
    ]);
  });

  test('manual redirect re-runs Approov preparation for redirected URI', () async {
    final core = _FakeCore();
    final http2 = _RecordingAdapter([
      ResponseBody.fromString(
        '',
        302,
        headers: {
          'location': ['/new'],
        },
      ),
      ResponseBody.fromString('done', 200),
    ]);
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      http2Adapter: http2,
    );

    final response = await adapter.fetch(
      _options('GET', 'https://api.example.com/old', maxRedirects: 2),
      null,
      null,
    );

    expect(response.statusCode, 200);
    expect(core.requests.map((request) => request.uri.toString()), [
      'https://api.example.com/old',
      'https://api.example.com/new',
    ]);
    expect(response.isRedirect, isTrue);
    expect(response.redirects, hasLength(1));
    expect(response.redirects!.single.statusCode, 302);
  });

  test('303 redirect rewrites method to GET and drops body', () async {
    final core = _FakeCore();
    final http2 = _RecordingAdapter([
      ResponseBody.fromString(
        '',
        303,
        headers: {
          'location': ['https://api.example.com/result'],
        },
      ),
      ResponseBody.fromString('done', 200),
    ]);
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      http2Adapter: http2,
    );

    await adapter.fetch(
      _options('POST', 'https://api.example.com/create', maxRedirects: 2),
      Stream<Uint8List>.value(Uint8List.fromList([9])),
      null,
    );

    expect(http2.requests[0].method, 'POST');
    expect(http2.requests[1].method, 'GET');
    expect(http2.bodies[1], isNull);
  });

  test('protected HTTP/1 fallback uses already prepared request', () async {
    final core = _FakeCore();
    final http2 = _ThrowingH2Adapter();
    final http1 = _RecordingAdapter([
      ResponseBody.fromString('fallback', 200),
    ]);
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      http2Adapter: http2,
      http1FallbackAdapter: http1,
    );

    final response = await adapter.fetch(
      _options('GET', 'https://api.example.com/h2'),
      null,
      null,
    );

    expect(response.statusCode, 200);
    expect(core.requests, hasLength(1));
    expect(http1.requests.single.uri.toString(), 'https://api.example.com/h2');
  });

  test('fail-fast HTTP/2 fallback policy throws when h2 is unavailable',
      () async {
    final adapter = ApproovDioHttp2Adapter(
      core: _FakeCore(),
      fallbackPolicy: ApproovHttp2FallbackPolicy.failIfHttp2Unavailable,
      http2Adapter: _ThrowingH2Adapter(),
    );

    expect(
      () => adapter.fetch(
        _options('GET', 'https://api.example.com/h2'),
        null,
        null,
      ),
      throwsA(isA<DioException>()),
    );
  });

  test('body buffer limit replays body but marks request as streaming', () async {
    final core = _FakeCore();
    final http2 = _RecordingAdapter([
      ResponseBody.fromString('ok', 200),
    ]);
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      http2Adapter: http2,
      maxBodyBytesForSigning: 2,
    );

    await adapter.fetch(
      _options('POST', 'https://api.example.com/upload'),
      Stream<Uint8List>.fromIterable([
        Uint8List.fromList([1, 2]),
        Uint8List.fromList([3]),
      ]),
      null,
    );

    expect(core.requests.single.bodyBytes, isNull);
    expect(core.requests.single.bodyIsStreaming, isTrue);
    expect(await http2.bodies.single!.toList(), [
      Uint8List.fromList([1, 2]),
      Uint8List.fromList([3]),
    ]);
  });
}

RequestOptions _options(
  String method,
  String url, {
  Map<String, dynamic>? headers,
  int maxRedirects = 5,
}) {
  return RequestOptions(
    method: method,
    path: url,
    headers: headers ?? {},
    followRedirects: true,
    maxRedirects: maxRedirects,
    validateStatus: (_) => true,
  );
}

class _FakeCore extends ApproovTransportCore {
  _FakeCore({ApproovPreparedRequest Function(ApproovTransportRequest)? prepare})
      : _prepare = prepare;

  final ApproovPreparedRequest Function(ApproovTransportRequest)? _prepare;
  final requests = <ApproovTransportRequest>[];
  final invalidatedHosts = <String>[];

  @override
  int currentConfigEpoch = 1;

  @override
  void invalidatePinningForHost(String host) {
    invalidatedHosts.add(host);
  }

  @override
  Future<ApproovPinningConfig> preparePinningForUri(Uri uri) async {
    return ApproovPinningConfig(configEpoch: currentConfigEpoch);
  }

  @override
  Future<ApproovPreparedRequest> prepareTransportRequest(
    ApproovTransportRequest request,
  ) async {
    requests.add(request);
    final prepared = _prepare?.call(request) ??
        ApproovPreparedRequest.fromRequest(
          ApproovTransportRequest(
            method: request.method,
            uri: request.uri,
            headers: {
              ...request.headers,
              'Approov-Token': ['token'],
            },
            bodyBytes: request.bodyBytes,
            bodyIsStreaming: request.bodyIsStreaming,
          ),
        );
    return prepared;
  }
}

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this._responses);

  final List<ResponseBody> _responses;
  final requests = <RequestOptions>[];
  final bodies = <Stream<Uint8List>?>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    bodies.add(requestStream);
    return _responses.removeAt(0);
  }

  @override
  void close({bool force = false}) {}
}

class _ThrowingH2Adapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    throw DioH2NotSupportedException(options.uri, null);
  }

  @override
  void close({bool force = false}) {}
}
