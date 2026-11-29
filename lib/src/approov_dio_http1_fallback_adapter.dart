import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import 'approov_http2_pinning_cache.dart';
import 'approov_transport_core.dart';

const approovShouldApplyPinningExtraKey =
    'approov_service_flutter_dio_http2.shouldApplyPinning';

class ApproovDioHttp1FallbackAdapter implements HttpClientAdapter {
  ApproovDioHttp1FallbackAdapter({
    required ApproovHttp2PinningCache pinningCache,
    HttpClientAdapter? delegate,
    HttpClientAdapter Function(Uri uri, ApproovPinningConfig pinning)?
        createAdapter,
  })  : _pinningCache = pinningCache,
        _delegate = delegate,
        _createAdapter = createAdapter;

  final ApproovHttp2PinningCache _pinningCache;
  final HttpClientAdapter? _delegate;
  final HttpClientAdapter Function(Uri uri, ApproovPinningConfig pinning)?
      _createAdapter;

  // the adapter for each origin and pinning mode, with the pinning it was created for
  final _adapters = <String, _PinnedAdapter>{};

  // the config epoch of the adapters in _adapters
  int? _adaptersConfigEpoch;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final shouldApplyPinning =
        options.extra[approovShouldApplyPinningExtraKey] as bool? ?? true;
    final pinning = shouldApplyPinning
        ? _pinningCache.lookup(options.uri) ??
            await _pinningCache.prepare(
              options.uri,
              shouldApplyPinning: shouldApplyPinning,
            )
        : await _pinningCache.prepare(
            options.uri,
            shouldApplyPinning: shouldApplyPinning,
          );
    _throwIfNoConnection(options, pinning);

    final delegate = _delegate ?? _adapterFor(options.uri, pinning);
    return delegate.fetch(options, requestStream, cancelFuture);
  }

  @override
  void close({bool force = false}) {
    _delegate?.close(force: force);
    _closeAdapters(force: force);
  }

  // gets the adapter for the origin of the uri, so that its connections are reused. An adapter is replaced when the
  // config epoch changes or when the pinning of its host has been prepared again, for instance after the host was
  // invalidated by a certificate that does not match its pins.
  HttpClientAdapter _adapterFor(Uri uri, ApproovPinningConfig pinning) {
    // drop every adapter made with an older config
    final epoch = _pinningCache.configEpoch;
    if (_adaptersConfigEpoch != epoch) {
      _closeAdapters();
      _adaptersConfigEpoch = epoch;
    }

    // reuse the adapter if it was made with the same pinning
    final key = '${_pinningCache.originKey(uri)}'
        '|p:${pinning.pinningBypassed ? 0 : 1}';
    final existing = _adapters[key];
    if ((existing != null) &&
        (pinning.pinningBypassed || identical(existing.pinning, pinning))) {
      return existing.adapter;
    }

    // replace any adapter made with older pinning
    existing?.adapter.close();
    final adapter = _createAdapter?.call(uri, pinning) ??
        _createPinnedAdapter(uri, pinning);
    _adapters[key] = _PinnedAdapter(pinning, adapter);
    return adapter;
  }

  void _closeAdapters({bool force = false}) {
    for (final entry in _adapters.values) {
      entry.adapter.close(force: force);
    }
    _adapters.clear();
  }

  HttpClientAdapter _createPinnedAdapter(
    Uri uri,
    ApproovPinningConfig pinning,
  ) {
    return IOHttpClientAdapter(
      validateCertificate: pinning.validateCertificate,
      createHttpClient: () {
        final client = HttpClient(context: pinning.securityContext);
        client.badCertificateCallback = (certificate, host, port) {
          final callback = pinning.badCertificateCallback;
          _pinningCache.invalidateHost(host);
          if (callback != null) {
            callback(certificate, host, port);
          }
          return false;
        };
        return client;
      },
    );
  }

  void _throwIfNoConnection(
    RequestOptions options,
    ApproovPinningConfig pinning,
  ) {
    if (!pinning.forceNoConnection) return;
    throw DioException.connectionError(
      requestOptions: options,
      reason: 'Approov pinning forced no connection for ${options.uri.host}.',
    );
  }
}

// _PinnedAdapter is an adapter with the pinning it was created for.
class _PinnedAdapter {
  const _PinnedAdapter(this.pinning, this.adapter);

  final ApproovPinningConfig pinning;
  final HttpClientAdapter adapter;
}
