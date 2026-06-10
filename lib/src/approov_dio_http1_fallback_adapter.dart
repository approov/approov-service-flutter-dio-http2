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
  })  : _pinningCache = pinningCache,
        _delegate = delegate;

  final ApproovHttp2PinningCache _pinningCache;
  final HttpClientAdapter? _delegate;
  final _createdAdapters = <HttpClientAdapter>[];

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

    final delegate = _delegate ?? _createPinnedAdapter(options.uri, pinning);
    if (_delegate == null) _createdAdapters.add(delegate);
    return delegate.fetch(options, requestStream, cancelFuture);
  }

  @override
  void close({bool force = false}) {
    _delegate?.close(force: force);
    for (final adapter in _createdAdapters) {
      adapter.close(force: force);
    }
    _createdAdapters.clear();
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
