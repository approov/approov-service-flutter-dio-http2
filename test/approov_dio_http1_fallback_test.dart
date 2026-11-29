import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:approov_service_flutter_dio_http2/src/approov_dio_http1_fallback_adapter.dart';
import 'package:approov_service_flutter_dio_http2/src/approov_http2_pinning_cache.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late _FakeCore core;
  late ApproovHttp2PinningCache cache;
  late List<_RecordingAdapter> created;
  late List<ApproovPinningConfig> pinnings;
  late ApproovDioHttp1FallbackAdapter fallback;

  setUp(() {
    core = _FakeCore();
    cache = ApproovHttp2PinningCache(core);
    created = <_RecordingAdapter>[];
    pinnings = <ApproovPinningConfig>[];
    fallback = ApproovDioHttp1FallbackAdapter(
      pinningCache: cache,
      createAdapter: (uri, pinning) {
        final adapter = _RecordingAdapter();
        created.add(adapter);
        pinnings.add(pinning);
        return adapter;
      },
    );
  });

  Future<void> fetch(String url) async {
    await fallback.fetch(RequestOptions(path: url), null, null);
  }

  test('reuses one adapter per origin', () async {
    await fetch('https://a.example.com/one');
    await fetch('https://a.example.com/two');
    await fetch('https://b.example.com/one');
    await fetch('https://b.example.com/two');

    expect(created, hasLength(2));
    expect(created[0].requests, hasLength(2));
    expect(created[1].requests, hasLength(2));
    expect(created.where((adapter) => adapter.closed), isEmpty);
  });

  test('replaces every adapter when the config epoch changes', () async {
    await fetch('https://a.example.com/one');
    await fetch('https://b.example.com/one');
    core.currentConfigEpoch = 2;
    await fetch('https://a.example.com/two');

    expect(created, hasLength(3));
    expect(created[0].closed, isTrue);
    expect(created[1].closed, isTrue);
    expect(created[2].closed, isFalse);
    expect(created[2].requests.single.uri.path, '/two');
  });

  test('replaces the adapter of an invalidated host', () async {
    await fetch('https://a.example.com/one');
    await fetch('https://b.example.com/one');
    cache.invalidateHost('a.example.com');
    await fetch('https://a.example.com/two');
    await fetch('https://b.example.com/two');

    expect(created, hasLength(3));
    expect(created[0].closed, isTrue);
    expect(created[1].closed, isFalse);
    expect(created[1].requests, hasLength(2));
    expect(created[2].requests.single.uri.path, '/two');
  });

  test('prepares the pinning of the request after a config change', () async {
    await fetch('https://a.example.com/one');
    core.currentConfigEpoch = 2;
    await fetch('https://a.example.com/two');

    expect(pinnings.map((pinning) => pinning.configEpoch), [1, 2]);
  });

  test('a bypassed request does not change the pinning of the next request',
      () async {
    await fallback.fetch(
      RequestOptions(
        path: 'https://a.example.com/one',
        extra: {approovShouldApplyPinningExtraKey: false},
      ),
      null,
      null,
    );
    await fetch('https://a.example.com/two');

    expect(pinnings, hasLength(2));
    expect(pinnings[0].pinningBypassed, isTrue);
    expect(pinnings[1].pinningBypassed, isFalse);
    expect(pinnings[1].securityContext, isNotNull);
  });

  test('close closes every adapter', () async {
    await fetch('https://a.example.com/one');
    await fetch('https://b.example.com/one');
    fallback.close();

    expect(created.every((adapter) => adapter.closed), isTrue);
  });
}

class _FakeCore extends ApproovTransportCore {
  @override
  int currentConfigEpoch = 1;

  @override
  void invalidatePinningForHost(String host) {}

  @override
  Future<ApproovPinningConfig> preparePinningForUri(Uri uri) async {
    return ApproovPinningConfig(
      configEpoch: currentConfigEpoch,
      securityContext: SecurityContext(withTrustedRoots: false),
    );
  }

  @override
  Future<ApproovPreparedRequest> prepareTransportRequest(
    ApproovTransportRequest request,
  ) async {
    return ApproovPreparedRequest.fromRequest(request);
  }
}

class _RecordingAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  var closed = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromString('ok', 200);
  }

  @override
  void close({bool force = false}) {
    closed = true;
  }
}
