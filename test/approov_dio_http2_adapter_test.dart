import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:dio/dio.dart';
import 'package:dio_http2_adapter/dio_http2_adapter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:approov_service_flutter_dio_http2/src/approov_http2_pinning_cache.dart';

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

  test('manual redirect re-runs Approov preparation for redirected URI',
      () async {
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

  test('relative redirect resolves against the URI the app wrote', () async {
    final core = _FakeCore(
      prepare: (request) => ApproovPreparedRequest.fromRequest(
        ApproovTransportRequest(
          method: request.method,
          uri: request.uri.replace(queryParameters: {'key': 'secret-value'}),
          headers: request.headers,
          bodyBytes: request.bodyBytes,
          bodyIsStreaming: request.bodyIsStreaming,
        ),
      ),
    );
    final http2 = _RecordingAdapter([
      ResponseBody.fromString('', 302, headers: {
        'location': [''],
      }),
      ResponseBody.fromString('', 302, headers: {
        'location': ['#top'],
      }),
      ResponseBody.fromString('done', 200),
    ]);
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      http2Adapter: http2,
    );

    await adapter.fetch(
      _options('GET', 'https://api.example.com/v1/items?key=secret-name'),
      null,
      null,
    );

    expect(core.requests.map((request) => request.uri.toString()), [
      'https://api.example.com/v1/items?key=secret-name',
      'https://api.example.com/v1/items?key=secret-name',
      'https://api.example.com/v1/items?key=secret-name#top',
    ]);
    expect(http2.requests.map((request) => request.uri.query),
        everyElement('key=secret-value'));
  });

  group('redirect credential headers', () {
    const appHeaders = {
      'Authorization': 'Bearer app',
      'WWW-Authenticate': 'Basic',
      'Cookie': 'a=b',
      'Cookie2': 'c=d',
      'Proxy-Authorization': 'Basic proxy',
      'Proxy-Authenticate': 'Basic',
      'X-Other': '1',
    };

    Future<_FakeCore> redirectTo(String location) async {
      final core = _FakeCore();
      final adapter = ApproovDioHttp2Adapter(
        core: core,
        http2Adapter: _RecordingAdapter([
          ResponseBody.fromString('', 302, headers: {
            'location': [location],
          }),
          ResponseBody.fromString('done', 200),
        ]),
      );
      await adapter.fetch(
        _options('GET', 'https://api.example.com/old',
            headers: Map.of(appHeaders)),
        null,
        null,
      );
      return core;
    }

    test('are kept on a same origin redirect', () async {
      final core = await redirectTo('/new');
      expect(core.requests[1].headers.keys, appHeaders.keys);
    });

    for (final location in [
      'https://other.example.com/new',
      'http://api.example.com/new',
      'https://api.example.com:8443/new',
    ]) {
      test('are dropped on a redirect to $location', () async {
        final core = await redirectTo(location);
        expect(core.requests[0].headers.keys, containsAll(appHeaders.keys));
        expect(core.requests[1].headers.keys, ['X-Other']);
      });
    }
  });

  test('a redirect hop keeps the query the app wrote only when it inherits it',
      () async {
    final http2 = _RecordingAdapter([
      ResponseBody.fromString('', 302, headers: {
        'location': [''],
      }),
      ResponseBody.fromString('', 302, headers: {
        'location': ['#top'],
      }),
      ResponseBody.fromString('', 302, headers: {
        'location': ['/v1/items?key=from-server'],
      }),
      ResponseBody.fromString('', 302, headers: {
        'location': [''],
      }),
      ResponseBody.fromString('done', 200),
    ]);
    final core = _FakeCore();
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      http2Adapter: http2,
    );

    await adapter.fetch(
      _options('GET', 'https://api.example.com/v1/items?key=secret-name'),
      null,
      null,
    );

    // an empty or fragment-only location inherits the query the app wrote, so its placeholders are substituted
    // again; a query the server sent, and any hop that inherits it, is the server's (spec 7.3)
    expect(core.requests.map((request) => request.queryIsAppOwn),
        [true, true, true, false, false]);
  });

  test('redirect hops carry the first hop mutator and no Approov headers',
      () async {
    final mutator = ApproovServiceMutator();
    final core = _FakeCore(
      prepare: (request) => ApproovPreparedRequest.fromRequest(
        ApproovTransportRequest(
          method: request.method,
          uri: request.uri,
          headers: {
            ...request.headers,
            'Approov-Token': ['token-${request.uri.path}'],
          },
          bodyBytes: request.bodyBytes,
          bodyIsStreaming: request.bodyIsStreaming,
          mutator: request.mutator,
        ),
        mutator: request.mutator ?? mutator,
      ),
    );
    final http2 = _RecordingAdapter([
      ResponseBody.fromString('', 302, headers: {
        'location': ['/two'],
      }),
      ResponseBody.fromString('', 302, headers: {
        'location': ['https://other.example.com/three'],
      }),
      ResponseBody.fromString('done', 200),
    ]);
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      http2Adapter: http2,
    );

    await adapter.fetch(
      _options('GET', 'https://api.example.com/one', headers: {'X-App': '1'}),
      null,
      null,
    );

    expect(core.requests.map((request) => request.mutator),
        [isNull, same(mutator), same(mutator)]);
    for (final request in core.requests) {
      expect(request.headers.keys, ['X-App']);
    }
    expect(http2.requests.map((request) => request.headers['approov-token']),
        ['token-/one', 'token-/two', 'token-/three']);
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

  test('307 redirect preserves bodyless non-GET request', () async {
    final core = _FakeCore();
    final http2 = _RecordingAdapter([
      ResponseBody.fromString(
        '',
        307,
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

    final response = await adapter.fetch(
      _options('PUT', 'https://api.example.com/create', maxRedirects: 2),
      null,
      null,
    );

    expect(response.statusCode, 200);
    expect(http2.requests[0].method, 'PUT');
    expect(http2.requests[1].method, 'PUT');
    expect(http2.bodies[0], isNull);
    expect(http2.bodies[1], isNull);
    expect(core.requests.map((request) => request.uri.toString()), [
      'https://api.example.com/create',
      'https://api.example.com/result',
    ]);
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

  test('protected HTTP/1 fallback honors pinning bypass', () async {
    final core = _FakeCore(
      prepare: (request) => ApproovPreparedRequest.fromRequest(
        request,
        shouldApplyPinning: false,
      ),
      forceNoConnection: true,
    );
    final http1 = _RecordingAdapter([
      ResponseBody.fromString('fallback', 200),
    ]);
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      http2Adapter: _ThrowingH2Adapter(),
      http1FallbackAdapter: http1,
    );

    final response = await adapter.fetch(
      _options('GET', 'https://api.example.com/h2'),
      null,
      null,
    );

    expect(response.statusCode, 200);
    expect(core.pinningUris, isEmpty);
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

  test('body buffer limit replays body but marks request as streaming',
      () async {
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

  test('body buffer limit does not wait for the rest of an oversized stream',
      () async {
    final core = _FakeCore();
    final http2 = _RecordingAdapter([
      ResponseBody.fromString('ok', 200),
    ]);
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      http2Adapter: http2,
      maxBodyBytesForSigning: 2,
    );
    final controller = StreamController<Uint8List>();

    final fetch = adapter.fetch(
      _options('POST', 'https://api.example.com/upload'),
      controller.stream,
      null,
    );
    controller.add(Uint8List.fromList([1, 2, 3]));

    final response = await fetch.timeout(const Duration(seconds: 1));
    expect(response.statusCode, 200);
    expect(core.requests.single.bodyBytes, isNull);
    expect(core.requests.single.bodyIsStreaming, isTrue);

    final body = http2.bodies.single!.toList();
    controller.add(Uint8List.fromList([4]));
    final closed = controller.close();
    expect(await body, [
      Uint8List.fromList([1, 2, 3]),
      Uint8List.fromList([4]),
    ]);
    await closed;
  });

  test('skip streaming body digest policy preserves original stream', () async {
    final core = _FakeCore();
    final http2 = _RecordingAdapter([
      ResponseBody.fromString('ok', 200),
    ]);
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      http2Adapter: http2,
      bodySigningPolicy: ApproovBodySigningPolicy.skipDigestForStreamingBodies,
    );

    await adapter.fetch(
      _options('POST', 'https://api.example.com/upload'),
      Stream<Uint8List>.fromIterable([
        Uint8List.fromList([4]),
        Uint8List.fromList([5, 6]),
      ]),
      null,
    );

    expect(core.requests.single.bodyBytes, isNull);
    expect(core.requests.single.bodyIsStreaming, isTrue);
    expect(await http2.bodies.single!.toList(), [
      Uint8List.fromList([4]),
      Uint8List.fromList([5, 6]),
    ]);
  });

  test('fail streaming body digest policy buffers a body within the limit',
      () async {
    final core = _FakeCore();
    final http2 = _RecordingAdapter([
      ResponseBody.fromString('ok', 200),
    ]);
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      http2Adapter: http2,
      maxBodyBytesForSigning: 3,
      bodySigningPolicy:
          ApproovBodySigningPolicy.failIfBodyDigestRequiredAndStreaming,
    );

    final response = await adapter.fetch(
      _options('POST', 'https://api.example.com/upload'),
      Stream<Uint8List>.fromIterable([
        Uint8List.fromList([1, 2]),
        Uint8List.fromList([3]),
      ]),
      null,
    );

    expect(response.statusCode, 200);
    expect(core.requests.single.bodyBytes, [1, 2, 3]);
    expect(core.requests.single.bodyIsStreaming, isFalse);
    expect(await http2.bodies.single!.toList(), [
      Uint8List.fromList([1, 2, 3]),
    ]);
  });

  test('fail streaming body digest policy rejects a body over the limit',
      () async {
    final core = _FakeCore();
    final http2 = _RecordingAdapter([
      ResponseBody.fromString('ok', 200),
    ]);
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      http2Adapter: http2,
      maxBodyBytesForSigning: 2,
      bodySigningPolicy:
          ApproovBodySigningPolicy.failIfBodyDigestRequiredAndStreaming,
    );
    var cancelled = false;
    final controller = StreamController<Uint8List>(
      onCancel: () => cancelled = true,
    );
    controller.add(Uint8List.fromList([1, 2]));
    controller.add(Uint8List.fromList([3]));

    await expectLater(
      adapter.fetch(
        _options('POST', 'https://api.example.com/upload'),
        controller.stream,
        null,
      ),
      throwsA(isA<DioException>()),
    );
    expect(cancelled, isTrue);
    expect(core.requests, isEmpty);
    expect(http2.requests, isEmpty);
  });

  test('force no connection pinning result fails before transport fetch',
      () async {
    final core = _FakeCore(forceNoConnection: true);
    final http2 = _RecordingAdapter([
      ResponseBody.fromString('ok', 200),
    ]);
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      http2Adapter: http2,
    );

    await expectLater(
      adapter.fetch(
        _options('GET', 'https://api.example.com/pinned'),
        null,
        null,
      ),
      throwsA(isA<DioException>()),
    );
    expect(core.pinningUris, [Uri.parse('https://api.example.com/pinned')]);
    expect(http2.requests, isEmpty);
  });

  test('requests that bypass pinning do not prepare pinning config', () async {
    final core = _FakeCore(
      prepare: (request) => ApproovPreparedRequest.fromRequest(
        request,
        shouldApplyPinning: false,
      ),
    );
    final http2 = _RecordingAdapter([
      ResponseBody.fromString('ok', 200),
    ]);
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      http2Adapter: http2,
    );

    await adapter.fetch(
      _options('GET', 'https://api.example.com/unpinned'),
      null,
      null,
    );

    expect(core.pinningUris, isEmpty);
    expect(http2.requests, hasLength(1));
  });

  test('a bypassed request keeps the pinning of its origin', () async {
    final core = _FakeCore();
    final cache = ApproovHttp2PinningCache(core);
    final uri = Uri.parse('https://api.example.com/resource');

    final pinned = await cache.prepare(uri, shouldApplyPinning: true);
    expect(pinned.pinningBypassed, isFalse);
    expect(cache.lookup(uri), same(pinned));

    final bypassed = await cache.prepare(
      Uri.parse('https://api.example.com/other'),
      shouldApplyPinning: false,
    );
    expect(bypassed.pinningBypassed, isTrue);
    expect(cache.lookup(uri), same(pinned));
    expect(core.pinningUris, [uri]);

    final repinned = await cache.prepare(uri, shouldApplyPinning: true);
    expect(repinned, same(pinned));
    expect(cache.lookup(uri), same(pinned));
    expect(core.pinningUris, [uri]);
  });

  test('pinning config is cached until config epoch changes', () async {
    final core = _FakeCore();
    final http2 = _RecordingAdapter([
      ResponseBody.fromString('one', 200),
      ResponseBody.fromString('two', 200),
      ResponseBody.fromString('three', 200),
    ]);
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      http2Adapter: http2,
    );

    await adapter.fetch(
      _options('GET', 'https://api.example.com/one'),
      null,
      null,
    );
    await adapter.fetch(
      _options('GET', 'https://api.example.com/two'),
      null,
      null,
    );
    core.currentConfigEpoch = 2;
    await adapter.fetch(
      _options('GET', 'https://api.example.com/three'),
      null,
      null,
    );

    expect(core.pinningUris, [
      Uri.parse('https://api.example.com/one'),
      Uri.parse('https://api.example.com/three'),
    ]);
  });

  test('bad certificate invalidates cached pinning and rejects connection',
      () async {
    final callbackCalls = <String>[];
    final core = _FakeCore(
      pinning: (uri, epoch, forceNoConnection) => ApproovPinningConfig(
        configEpoch: epoch,
        forceNoConnection: forceNoConnection,
        securityContext: SecurityContext(withTrustedRoots: false),
        badCertificateCallback: (certificate, host, port) {
          callbackCalls.add('$host:$port');
          return true;
        },
      ),
    );
    final cache = ApproovHttp2PinningCache(core);
    final uri = Uri.parse('https://api.example.com/resource');

    final first = await cache.prepare(uri, shouldApplyPinning: true);
    expect(cache.lookup(uri), same(first));

    final approved = cache.handleBadCertificate(
      _FakeCertificate(),
      'api.example.com',
      443,
    );

    expect(approved, isFalse);
    expect(callbackCalls, ['api.example.com:443']);
    expect(core.invalidatedHosts, ['api.example.com']);
    expect(cache.lookup(uri), isNull);

    final second = await cache.prepare(uri, shouldApplyPinning: true);
    expect(second, isNot(same(first)));
    expect(core.pinningUris, [uri, uri]);
  });

  test('pinning cache matches a host regardless of case', () async {
    final core = _FakeCore();
    final cache = ApproovHttp2PinningCache(core);
    final uri = Uri.parse('https://api.example.com/resource');

    final pinned = await cache.prepare(uri, shouldApplyPinning: true);
    expect(
        cache.lookup(Uri.parse('https://API.Example.com/other')), same(pinned));

    cache.invalidateHost('API.Example.COM');
    expect(cache.lookup(uri), isNull);
  });

  test('missing redirect location throws a Dio exception', () async {
    final adapter = ApproovDioHttp2Adapter(
      core: _FakeCore(),
      http2Adapter: _RecordingAdapter([
        ResponseBody.fromString('', 302),
      ]),
    );

    await expectLater(
      adapter.fetch(
        _options('GET', 'https://api.example.com/old'),
        null,
        null,
      ),
      throwsA(isA<DioException>()),
    );
  });

  test('redirect preserves response when max redirects is exhausted', () async {
    final adapter = ApproovDioHttp2Adapter(
      core: _FakeCore(),
      http2Adapter: _RecordingAdapter([
        ResponseBody.fromString(
          '',
          302,
          headers: {
            'location': ['/new'],
          },
        ),
      ]),
    );

    final response = await adapter.fetch(
      _options('GET', 'https://api.example.com/old', maxRedirects: 0),
      null,
      null,
    );

    expect(response.statusCode, 302);
  });

  test('non-buffered request body cannot be replayed for preserving redirect',
      () async {
    final adapter = ApproovDioHttp2Adapter(
      core: _FakeCore(),
      http2Adapter: _RecordingAdapter([
        ResponseBody.fromString(
          '',
          307,
          headers: {
            'location': ['/new'],
          },
        ),
      ]),
      bodySigningPolicy: ApproovBodySigningPolicy.skipDigestForStreamingBodies,
    );

    await expectLater(
      adapter.fetch(
        _options('POST', 'https://api.example.com/upload'),
        Stream<Uint8List>.value(Uint8List.fromList([1])),
        null,
      ),
      throwsA(isA<DioException>()),
    );
  });

  test('certificate pin mismatch fails only that connection', () async {
    final core = _FakeCore();
    final managers = <_FakeConnectionManager>[];
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      connectionManagerFactory: (onClientCreate) {
        final manager =
            _FakeConnectionManager(onClientCreate, core.pinnedContexts);
        managers.add(manager);
        return manager;
      },
    );
    void setMismatch(bool mismatch) {
      for (final manager in managers) {
        if (mismatch) {
          manager.mismatchHosts.add('a.example.com');
        } else {
          manager.mismatchHosts.clear();
        }
      }
    }

    List<Uri> reachedUris() =>
        managers.expand((manager) => manager.reachedUris).toList();
    setMismatch(true);

    await expectLater(
      adapter.fetch(_options('GET', 'https://a.example.com/one'), null, null),
      throwsA(anything),
    );
    expect(reachedUris(), isEmpty);
    expect(core.invalidatedHosts, ['a.example.com']);

    await expectLater(
      adapter.fetch(_options('GET', 'https://b.example.com/two'), null, null),
      throwsA(isA<DioException>()),
    );
    setMismatch(false);
    await expectLater(
      adapter.fetch(_options('GET', 'https://a.example.com/one'), null, null),
      throwsA(isA<DioException>()),
    );

    expect(managers.map((manager) => manager.closeCalls), everyElement(0));
    expect(reachedUris(), [
      Uri.parse('https://b.example.com/two'),
      Uri.parse('https://a.example.com/one'),
    ]);
    expect(core.pinningUris, [
      Uri.parse('https://a.example.com/one'),
      Uri.parse('https://b.example.com/two'),
      Uri.parse('https://a.example.com/one'),
    ]);
  });

  test('a new connection keeps its pinning when the config epoch changes',
      () async {
    final core = _FakeCore();
    final managers = <_FakeConnectionManager>[];
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      connectionManagerFactory: (onClientCreate) {
        final manager =
            _FakeConnectionManager(onClientCreate, core.pinnedContexts);
        // another request moves the config epoch on after this one has prepared its pinning
        manager.beforeConnect = () => core.currentConfigEpoch = 2;
        managers.add(manager);
        return manager;
      },
    );

    await expectLater(
      adapter.fetch(_options('GET', 'https://api.example.com/one'), null, null),
      throwsA(isA<DioException>()),
    );

    final settings = managers.expand((manager) => manager.settings).toList();
    expect(settings, hasLength(1));
    expect(settings.single.context, same(core.pinnedContexts.single));
  });

  test('a pinned connection is not reused after the pins change', () async {
    final core = _FakeCore();
    final managers = <_FakeConnectionManager>[];
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      connectionManagerFactory: (onClientCreate) {
        final manager =
            _FakeConnectionManager(onClientCreate, core.pinnedContexts);
        managers.add(manager);
        return manager;
      },
    );

    await expectLater(
      adapter.fetch(_options('GET', 'https://api.example.com/one'), null, null),
      throwsA(isA<DioException>()),
    );
    // a configuration update changes the pins
    core.currentConfigEpoch = 2;
    await expectLater(
      adapter.fetch(_options('GET', 'https://api.example.com/two'), null, null),
      throwsA(isA<DioException>()),
    );

    final used = managers.expand((manager) => manager.used).toList();
    expect(used, hasLength(2));
    expect(core.pinnedContexts, hasLength(2));
    expect(used.first.$2.context, same(core.pinnedContexts.first));
    expect(used.last.$2.context, same(core.pinnedContexts.last));
    // the connection manager of the old pins takes no new request
    expect(managers.where((manager) => manager.closeCalls > 0), isNotEmpty);
  });

  test('an older pinning prepared late does not replace newer pins', () async {
    final slowPrepare = Completer<void>();
    final core = _FakeCore(
      afterPrepare: (uri) async {
        if (uri.path == '/slow') await slowPrepare.future;
      },
    );
    final cache = ApproovHttp2PinningCache(core);

    // the slow request reads the pins of epoch 1, then waits
    final slow = cache.prepare(Uri.parse('https://api.example.com/slow'),
        shouldApplyPinning: true);
    await Future<void>.delayed(Duration.zero);
    // the pins change and a second request prepares the new pins first
    core.currentConfigEpoch = 2;
    await cache.prepare(Uri.parse('https://api.example.com/fast'),
        shouldApplyPinning: true);
    slowPrepare.complete();
    await slow;

    final active = cache.lookup(Uri.parse('https://api.example.com/'));
    expect(active?.configEpoch, 2);
    expect(active?.securityContext, same(core.pinnedContexts.last));
  });

  test('a request with pins older than the pinned pool prepares its pins again',
      () async {
    // the first pin preparation for host A is slow, so that a request to host B moves the pinned pool to newer pins
    // before A dispatches
    final slowPrepare = Completer<void>();
    var blocked = false;
    final core = _FakeCore(
      afterPrepare: (uri) async {
        if ((uri.host == 'a.example.com') && !blocked) {
          blocked = true;
          await slowPrepare.future;
        }
      },
    );
    final managers = <_FakeConnectionManager>[];
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      connectionManagerFactory: (onClientCreate) {
        final manager =
            _FakeConnectionManager(onClientCreate, core.pinnedContexts);
        managers.add(manager);
        return manager;
      },
    );

    final slowA =
        adapter.fetch(_options('GET', 'https://a.example.com/one'), null, null);
    while (!blocked) {
      await Future<void>.delayed(Duration.zero);
    }
    core.currentConfigEpoch = 2;
    await expectLater(
      adapter.fetch(_options('GET', 'https://b.example.com/one'), null, null),
      throwsA(isA<DioException>()),
    );
    slowPrepare.complete();
    await expectLater(slowA, throwsA(isA<DioException>()));

    // the connection to A takes the pins of the newer epoch, never the ones A read before the change
    final usedA = managers
        .expand((manager) => manager.used)
        .where((use) => use.$1.uri.host == 'a.example.com')
        .toList();
    expect(usedA, hasLength(1));
    expect(core.pinningUris.where((uri) => uri.host == 'a.example.com'),
        hasLength(2));
    expect(usedA.single.$2.context, same(core.pinnedContexts.last));
  });

  test('a new connection fails closed when its host was invalidated',
      () async {
    final core = _FakeCore();
    final managers = <_FakeConnectionManager>[];
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      connectionManagerFactory: (onClientCreate) {
        final manager =
            _FakeConnectionManager(onClientCreate, core.pinnedContexts);
        // another connection to the host is rejected for a pin mismatch after this request has prepared its pinning
        manager.beforeConnect = () {
          final other = ClientSetting();
          onClientCreate(Uri.parse('https://api.example.com/'), other);
          other.onBadCertificate?.call(_FakeCertificate());
        };
        managers.add(manager);
        return manager;
      },
    );

    await expectLater(
      adapter.fetch(_options('GET', 'https://api.example.com/one'), null, null),
      throwsA(anything),
    );

    final settings = managers.expand((manager) => manager.settings).toList();
    expect(settings, hasLength(1));
    final setting = settings.single;
    expect(setting.context, isNotNull);
    expect(core.pinnedContexts, isNot(contains(same(setting.context))));
    expect(setting.onBadCertificate?.call(_FakeCertificate()), isFalse);
    expect(managers.expand((manager) => manager.reachedUris), isEmpty);

    // the next request prepares the pinning again and gets a pinned connection
    for (final manager in managers) {
      manager.beforeConnect = null;
    }
    await expectLater(
      adapter.fetch(_options('GET', 'https://api.example.com/two'), null, null),
      throwsA(isA<DioException>()),
    );
    expect(core.pinningUris, hasLength(2));
    final used = managers.expand((manager) => manager.used).toList();
    expect(used, hasLength(1));
    expect(used.single.$2.context, same(core.pinnedContexts.last));
  });

  test('pinned and bypassed requests to one origin use separate connections',
      () async {
    final core = _FakeCore(
      prepare: (request) => ApproovPreparedRequest.fromRequest(
        request,
        shouldApplyPinning: request.uri.path != '/unpinned',
      ),
    );
    final managers = <_FakeConnectionManager>[];
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      connectionManagerFactory: (onClientCreate) {
        final manager =
            _FakeConnectionManager(onClientCreate, core.pinnedContexts);
        managers.add(manager);
        return manager;
      },
    );

    for (final path in ['/unpinned', '/pinned', '/unpinned', '/pinned']) {
      await expectLater(
        adapter.fetch(
            _options('GET', 'https://api.example.com$path'), null, null),
        throwsA(isA<DioException>()),
      );
    }

    final used = managers.expand((manager) => manager.used).toList();
    expect(used, hasLength(4));
    for (final (options, setting) in used) {
      if (options.uri.path == '/pinned') {
        expect(setting.context, same(core.pinnedContexts.single));
      } else {
        expect(setting.context, isNull);
      }
    }
    expect(core.pinningUris, [Uri.parse('https://api.example.com/pinned')]);
  });

  test('cancel future is passed to delegate transport', () async {
    final http2 = _RecordingAdapter([
      ResponseBody.fromString('ok', 200),
    ]);
    final adapter = ApproovDioHttp2Adapter(
      core: _FakeCore(),
      http2Adapter: http2,
    );
    final cancelFuture = Completer<void>().future;

    await adapter.fetch(
      _options('GET', 'https://api.example.com/cancel'),
      null,
      cancelFuture,
    );

    expect(http2.cancelFutures.single, same(cancelFuture));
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
  _FakeCore({
    ApproovPreparedRequest Function(ApproovTransportRequest)? prepare,
    ApproovPinningConfig Function(Uri uri, int epoch, bool forceNoConnection)?
        pinning,
    bool forceNoConnection = false,
    this.afterPrepare,
  })  : _prepare = prepare,
        _pinning = pinning,
        _forceNoConnection = forceNoConnection;

  // called after the pins are read and before the pinning is returned, to model a slow certificate probe
  final Future<void> Function(Uri uri)? afterPrepare;

  final ApproovPreparedRequest Function(ApproovTransportRequest)? _prepare;
  final ApproovPinningConfig Function(
      Uri uri, int epoch, bool forceNoConnection)? _pinning;
  final bool _forceNoConnection;
  final requests = <ApproovTransportRequest>[];
  final pinningUris = <Uri>[];
  final invalidatedHosts = <String>[];

  // the pinning contexts made by this core, which trust the test servers
  final pinnedContexts = <SecurityContext>[];

  @override
  int currentConfigEpoch = 1;

  @override
  void invalidatePinningForHost(String host) {
    invalidatedHosts.add(host);
  }

  @override
  Future<ApproovPinningConfig> preparePinningForUri(Uri uri) async {
    pinningUris.add(uri);
    final pinning = _pinning;
    if (pinning != null) {
      return pinning(uri, currentConfigEpoch, _forceNoConnection);
    }
    if (_forceNoConnection) {
      return ApproovPinningConfig(
        configEpoch: currentConfigEpoch,
        forceNoConnection: true,
      );
    }
    final context = SecurityContext(withTrustedRoots: false);
    pinnedContexts.add(context);
    final result = ApproovPinningConfig(
      configEpoch: currentConfigEpoch,
      securityContext: context,
    );
    await afterPrepare?.call(uri);
    return result;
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
  final cancelFutures = <Future<void>?>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    bodies.add(requestStream);
    cancelFutures.add(cancelFuture);
    return _responses.removeAt(0);
  }

  @override
  void close({bool force = false}) {}
}

// _FakeConnectionManager acts like the dio_http2_adapter connection manager over SecureSocket. Every test server has a
// certificate chain that the system trusts. A connection with no context uses the system roots and is accepted. A
// connection with a context is accepted only if the context is one of the trusted pinning contexts and the host is not
// in mismatchHosts; otherwise onBadCertificate decides, and a missing callback rejects. A connection that gets past
// the handshake is kept for its origin and reused, as dio does, and every request on it fails with a socket error.
class _FakeConnectionManager implements ConnectionManager {
  _FakeConnectionManager(this._onClientCreate, this._trustedContexts);

  final void Function(Uri uri, ClientSetting setting) _onClientCreate;
  final List<SecurityContext> _trustedContexts;
  final mismatchHosts = <String>{};
  final reachedUris = <Uri>[];

  // the setting of each new connection
  final settings = <ClientSetting>[];

  // each request that reached a connection, with the setting of that connection
  final used = <(RequestOptions, ClientSetting)>[];

  // called before each new connection is made
  void Function()? beforeConnect;

  final _connections = <String, ClientSetting>{};
  var closeCalls = 0;
  var _closed = false;

  @override
  Future<Never> getConnection(
    RequestOptions options,
    List<RedirectRecord> redirects,
  ) async {
    if (_closed) {
      throw Exception('connection manager closed');
    }
    final uri = options.uri;
    final origin = '${uri.scheme}://${uri.host}:${uri.port}';
    var setting = _connections[origin];
    if (setting == null) {
      beforeConnect?.call();
      setting = ClientSetting();
      _onClientCreate(uri, setting);
      settings.add(setting);
      final context = setting.context;
      final trusted = (context == null) ||
          (_trustedContexts.any((trusted) => identical(trusted, context)) &&
              !mismatchHosts.contains(uri.host));
      if (!trusted) {
        final approved =
            setting.onBadCertificate?.call(_FakeCertificate()) ?? false;
        if (!approved) {
          throw const HandshakeException('certificate rejected');
        }
      }
      _connections[origin] = setting;
    }
    reachedUris.add(uri);
    used.add((options, setting));
    throw const SocketException('no server in test');
  }

  @override
  void removeConnection(Object transport) {}

  @override
  void close({bool force = false}) {
    closeCalls += 1;
    _closed = true;
  }

  @override
  int get cachedConnectionsCount => _connections.length;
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

class _FakeCertificate implements X509Certificate {
  @override
  Uint8List get der => Uint8List(0);

  @override
  DateTime get endValidity => notAfter;

  @override
  String get issuer => 'CN=Test Issuer';

  DateTime get notAfter => DateTime.utc(2030);

  DateTime get notBefore => DateTime.utc(2020);

  @override
  String get pem => '';

  @override
  Uint8List get sha1 => Uint8List(20);

  @override
  DateTime get startValidity => notBefore;

  @override
  String get subject => 'CN=api.example.com';
}
