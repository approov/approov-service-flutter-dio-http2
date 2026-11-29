import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio_http2_adapter/dio_http2_adapter.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import 'approov_dio_http1_fallback_adapter.dart';
import 'approov_dio_request_mapper.dart';
import 'approov_dio_transport_core.dart';
import 'approov_http2_pinning_cache.dart';
import 'approov_transport_core.dart';
import 'request_mutator.dart';

class ApproovDioHttp2Adapter implements HttpClientAdapter {
  ApproovDioHttp2Adapter({
    ApproovTransportCore? core,
    ApproovHttp2FallbackPolicy fallbackPolicy =
        ApproovHttp2FallbackPolicy.protectedHttp1,
    ApproovRedirectPolicy redirectPolicy = ApproovRedirectPolicy.manual,
    ApproovBodySigningPolicy bodySigningPolicy =
        ApproovBodySigningPolicy.bufferUpToLimit,
    this.maxBodyBytesForSigning = 1024 * 1024,
    Duration idleTimeout = const Duration(seconds: 15),
    Duration handshakeTimeout = const Duration(seconds: 15),
    HttpClientAdapter? http2Adapter,
    HttpClientAdapter? http1FallbackAdapter,
    @visibleForTesting
    ConnectionManager Function(
      void Function(Uri uri, ClientSetting setting) onClientCreate,
    )? connectionManagerFactory,
  })  : _core = core ?? const ApproovDioTransportCore(),
        _fallbackPolicy = fallbackPolicy,
        _redirectPolicy = redirectPolicy,
        _bodySigningPolicy = bodySigningPolicy {
    _pinningCache = ApproovHttp2PinningCache(_core);
    _http1FallbackAdapter = ApproovDioHttp1FallbackAdapter(
      pinningCache: _pinningCache,
      delegate: http1FallbackAdapter,
    );
    if (http2Adapter != null) {
      _http2Adapter = http2Adapter;
    } else {
      _connectionManager = connectionManagerFactory?.call(_configureClient) ??
          ConnectionManager(
            idleTimeout: idleTimeout,
            handshakeTimout: handshakeTimeout,
            onClientCreate: _configureClient,
          );
      _http2Adapter = Http2Adapter(
        _connectionManager,
        onNotSupported: _handleHttp2NotSupported,
      );
    }
  }

  // the headers removed on a redirect to a different origin
  static const _crossOriginRedirectHeaders = {
    'authorization',
    'www-authenticate',
    'cookie',
    'cookie2',
    'proxy-authorization',
    'proxy-authenticate',
  };

  final ApproovTransportCore _core;
  final ApproovHttp2FallbackPolicy _fallbackPolicy;
  final ApproovRedirectPolicy _redirectPolicy;
  final ApproovBodySigningPolicy _bodySigningPolicy;

  /// Maximum bytes buffered for message signing.
  final int maxBodyBytesForSigning;

  late final ApproovHttp2PinningCache _pinningCache;
  late final ConnectionManager _connectionManager;
  late final HttpClientAdapter _http2Adapter;
  late final ApproovDioHttp1FallbackAdapter _http1FallbackAdapter;
  var _closed = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (_closed) {
      throw StateError('ApproovDioHttp2Adapter is closed.');
    }
    switch (_redirectPolicy) {
      case ApproovRedirectPolicy.manual:
        return _fetchWithManualRedirects(options, requestStream, cancelFuture);
    }
  }

  @override
  void close({bool force = false}) {
    _closed = true;
    _http2Adapter.close(force: force);
    _http1FallbackAdapter.close(force: force);
  }

  // sets the pinning for a new HTTP/2 connection. A certificate that does not match the pins fails only that
  // connection: the host pinning is prepared again for the next request and other connections are not affected.
  void _configureClient(Uri uri, ClientSetting config) {
    final pinning = _pinningCache.lookup(uri);
    if (pinning == null || pinning.pinningBypassed) return;
    config.context = pinning.securityContext;
    config.onBadCertificate = (certificate) {
      return _pinningCache.handleBadCertificate(
        certificate,
        uri.host,
        uri.port,
      );
    };
    config.validateCertificate = (certificate, host, port) {
      final validator = pinning.validateCertificate;
      if (validator == null) return true;
      final approved = validator(certificate, host, port);
      if (!approved) {
        _pinningCache.invalidateHost(host);
      }
      return approved;
    };
  }

  Future<ResponseBody> _fetchWithManualRedirects(
    RequestOptions initialOptions,
    Stream<Uint8List>? initialStream,
    Future<void>? cancelFuture,
  ) async {
    var options = initialOptions;
    var requestStream = initialStream;
    var remainingRedirects = options.maxRedirects;
    final redirects = <RedirectRecord>[];

    // the mutator that processed the first hop also processes every redirect hop
    ApproovServiceMutator? firstHopMutator;

    while (true) {
      final attempt = await _prepareAttempt(
        options,
        requestStream,
        redirects.isEmpty ? null : firstHopMutator,
      );
      if (redirects.isEmpty) firstHopMutator = attempt.mutator;
      ResponseBody response;
      try {
        response = await _http2Adapter.fetch(
          attempt.options,
          attempt.requestStream,
          cancelFuture,
        );
      } on DioH2NotSupportedException catch (exception) {
        response = await _handleHttp2NotSupported(
          attempt.options,
          attempt.requestStream,
          cancelFuture,
          exception,
        );
      }

      if (!_shouldRedirect(options, response.statusCode, remainingRedirects)) {
        return _withRedirects(response, redirects);
      }

      final location = _locationHeader(response);
      if (location == null) {
        throw DioException.connectionError(
          requestOptions: options,
          reason: 'Received redirect without location header.',
        );
      }

      await response.stream.drain();
      // a relative location is resolved against the URI the app wrote for this hop, not the one prepared by Approov
      final redirectUri = Uri.parse(location);
      final resolvedUri = _resolveRedirectUri(options.uri, redirectUri);
      redirects.add(
        RedirectRecord(
            response.statusCode, attempt.options.method, redirectUri),
      );
      remainingRedirects -= 1;

      final redirected = _redirectOptions(
        options,
        resolvedUri,
        response.statusCode,
        remainingRedirects,
        attempt.hasRequestBody,
        attempt.replayableBodyBytes,
      );
      options = redirected.options;
      requestStream = redirected.requestStream;
    }
  }

  Future<_PreparedAttempt> _prepareAttempt(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    ApproovServiceMutator? mutator,
  ) async {
    final mapped = await ApproovDioRequestMapper.fromDio(
      options,
      requestStream,
      maxBodyBytesForSigning: maxBodyBytesForSigning,
      bodySigningPolicy: _bodySigningPolicy,
      mutator: mutator,
    );
    final prepared = await _core.prepareTransportRequest(mapped.request);
    final pinning = await _pinningCache.prepare(
      prepared.uri,
      shouldApplyPinning: prepared.shouldApplyPinning,
    );
    if (pinning.forceNoConnection) {
      throw DioException.connectionError(
        requestOptions: options,
        reason:
            'Approov pinning forced no connection for ${prepared.uri.host}.',
      );
    }

    final headers = ApproovDioRequestMapper.headersToDio(
      prepared.headers,
      lowercase: true,
    );
    final effectiveOptions = options.copyWith(
      method: prepared.method,
      path: prepared.uri.toString(),
      queryParameters: const {},
      extra: {
        ...options.extra,
        approovShouldApplyPinningExtraKey: prepared.shouldApplyPinning,
      },
      headers: headers,
      followRedirects: false,
    );
    final effectiveStream = ApproovDioRequestMapper.streamForPreparedRequest(
      prepared,
      mapped.requestStream,
    );
    return _PreparedAttempt(
      options: effectiveOptions,
      requestStream: effectiveStream,
      hasRequestBody: requestStream != null ||
          mapped.request.bodyBytes != null ||
          prepared.bodyBytes != null ||
          prepared.bodyStream != null,
      replayableBodyBytes: mapped.replayableBodyBytes ?? prepared.bodyBytes,
      mutator: prepared.mutator,
    );
  }

  Future<ResponseBody> _handleHttp2NotSupported(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
    DioH2NotSupportedException exception,
  ) {
    switch (_fallbackPolicy) {
      case ApproovHttp2FallbackPolicy.failIfHttp2Unavailable:
        throw DioException.connectionError(
          requestOptions: options,
          reason: exception.message,
          error: exception,
        );
      case ApproovHttp2FallbackPolicy.protectedHttp1:
        return _http1FallbackAdapter.fetch(
            options, requestStream, cancelFuture);
    }
  }

  bool _shouldRedirect(
    RequestOptions options,
    int statusCode,
    int remainingRedirects,
  ) {
    const redirectStatusCodes = {301, 302, 303, 307, 308};
    return options.followRedirects &&
        remainingRedirects > 0 &&
        redirectStatusCodes.contains(statusCode);
  }

  String? _locationHeader(ResponseBody response) {
    for (final entry in response.headers.entries) {
      if (entry.key.toLowerCase() == 'location' && entry.value.isNotEmpty) {
        return entry.value.first;
      }
    }
    return null;
  }

  Uri _resolveRedirectUri(Uri currentUri, Uri redirectUri) {
    if (redirectUri.hasScheme) return redirectUri;
    return currentUri.resolveUri(redirectUri);
  }

  _RedirectedRequest _redirectOptions(
    RequestOptions previous,
    Uri redirectUri,
    int statusCode,
    int remainingRedirects,
    bool hasRequestBody,
    Uint8List? replayableBodyBytes,
  ) {
    var method = previous.method;
    var requestStream = replayableBodyBytes == null
        ? null
        : Stream<Uint8List>.value(replayableBodyBytes);
    var headers = Map<String, dynamic>.of(previous.headers);

    // credential headers are not sent to a different origin, as the dio Http2Adapter does
    if (!_isSameOrigin(previous.uri, redirectUri)) {
      headers.removeWhere(
        (name, _) => _crossOriginRedirectHeaders.contains(name.toLowerCase()),
      );
    }

    final shouldRewriteToGet = statusCode == 303 ||
        ((statusCode == 301 || statusCode == 302) &&
            previous.method.toUpperCase() == 'POST');
    if (shouldRewriteToGet && previous.method.toUpperCase() != 'HEAD') {
      method = 'GET';
      requestStream = null;
      headers = _withoutBodyHeaders(headers);
    } else if (requestStream == null &&
        hasRequestBody &&
        previous.method.toUpperCase() != 'GET' &&
        previous.method.toUpperCase() != 'HEAD') {
      throw DioException(
        requestOptions: previous,
        type: DioExceptionType.unknown,
        message: 'Cannot replay a non-buffered request body for redirect to '
            '$redirectUri.',
      );
    }

    return _RedirectedRequest(
      options: previous.copyWith(
        method: method,
        path: redirectUri.toString(),
        queryParameters: const {},
        headers: headers,
        maxRedirects: remainingRedirects,
      ),
      requestStream: requestStream,
    );
  }

  bool _isSameOrigin(Uri currentUri, Uri redirectUri) {
    return currentUri.isScheme(redirectUri.scheme) &&
        (currentUri.host.toLowerCase() == redirectUri.host.toLowerCase()) &&
        (currentUri.port == redirectUri.port);
  }

  Map<String, dynamic> _withoutBodyHeaders(Map<String, dynamic> headers) {
    final result = <String, dynamic>{};
    for (final entry in headers.entries) {
      final lower = entry.key.toLowerCase();
      if (lower == 'content-length' || lower == 'content-type') continue;
      result[entry.key] = entry.value;
    }
    return result;
  }

  ResponseBody _withRedirects(
    ResponseBody response,
    List<RedirectRecord> redirects,
  ) {
    if (redirects.isEmpty) return response;
    final combinedRedirects = <RedirectRecord>[
      ...redirects,
      ...?response.redirects,
    ];
    final copied = ResponseBody(
      response.stream,
      response.statusCode,
      headers: response.headers,
      isRedirect: true,
      redirects: combinedRedirects,
      statusMessage: response.statusMessage,
    );
    copied.extra.addAll(response.extra);
    return copied;
  }
}

class _PreparedAttempt {
  const _PreparedAttempt({
    required this.options,
    required this.requestStream,
    required this.hasRequestBody,
    required this.replayableBodyBytes,
    required this.mutator,
  });

  final RequestOptions options;
  final Stream<Uint8List>? requestStream;
  final bool hasRequestBody;
  final Uint8List? replayableBodyBytes;
  final ApproovServiceMutator? mutator;
}

class _RedirectedRequest {
  const _RedirectedRequest({
    required this.options,
    required this.requestStream,
  });

  final RequestOptions options;
  final Stream<Uint8List>? requestStream;
}
