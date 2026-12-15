import 'dart:async';
import 'dart:io';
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
    // an inner adapter given here is used as it is and gets no pinning
    @visibleForTesting HttpClientAdapter? http2Adapter,
    @visibleForTesting HttpClientAdapter? http1FallbackAdapter,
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
      _unpinnedHttp2Adapter = http2Adapter;
    } else {
      // pinned and unpinned requests use separate connection managers, as dio reuses one connection for every
      // request to an origin and a pinned request must never use a connection made without pinning
      ConnectionManager createManager(
        void Function(Uri uri, ClientSetting setting) onClientCreate,
      ) {
        return connectionManagerFactory?.call(onClientCreate) ??
            ConnectionManager(
              idleTimeout: idleTimeout,
              handshakeTimout: handshakeTimeout,
              onClientCreate: onClientCreate,
            );
      }

      _createPinnedAdapter = () => Http2Adapter(
            createManager(_configureClient),
            onNotSupported: _handleHttp2NotSupported,
          );
      _http2Adapter = _createPinnedAdapter!();
      _unpinnedHttp2Adapter = Http2Adapter(
        createManager(_configureUnpinnedClient),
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

  // the HTTP/2 adapter for requests with a pinned host. dio keeps a connection open while requests use it, and its
  // pins are set only when it is made, so the adapter is replaced when the config epoch of the pins moves on: a
  // connection made with older pins then takes no new request
  late HttpClientAdapter _http2Adapter;

  // the config epoch of the pins that the pinned HTTP/2 adapter was made for
  int _pinnedAdapterEpoch = -1;

  // makes a new pinned HTTP/2 adapter, or null if an inner adapter was given
  HttpClientAdapter Function()? _createPinnedAdapter;

  // the HTTP/2 adapter for requests without pinning
  late final HttpClientAdapter _unpinnedHttp2Adapter;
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
    if (!identical(_unpinnedHttp2Adapter, _http2Adapter)) {
      _unpinnedHttp2Adapter.close(force: force);
    }
    _http1FallbackAdapter.close(force: force);
  }

  // sets the pinning for a new pinned HTTP/2 connection. A certificate that does not match the pins fails only that
  // connection: the host pinning is prepared again for the next request and other connections are not affected. If
  // the origin has no pinned config, for instance because its host was invalidated after the request prepared its
  // pinning, the connection trusts no certificate and fails, and the next request prepares the pinning again.
  void _configureClient(Uri uri, ClientSetting config) {
    final pinning = _pinningCache.lookup(uri);
    if ((pinning == null) || !ApproovHttp2PinningCache.isPinned(pinning)) {
      config.context = SecurityContext(withTrustedRoots: false);
      config.onBadCertificate = (certificate) {
        _pinningCache.invalidateHost(uri.host);
        return false;
      };
      return;
    }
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

  // gets the pinned HTTP/2 adapter for a request whose pins belong to a config epoch. If the epoch is newer than the
  // one of the current adapter, a new adapter is made and the old one is closed without force, so that requests
  // already on its connections finish but no new request uses a connection made with the older pins. A request
  // whose pins are older than the current adapter prepares its pins again first (_adapterForAttempt).
  HttpClientAdapter _pinnedAdapterFor(int epoch) {
    final create = _createPinnedAdapter;
    if ((create == null) || (epoch <= _pinnedAdapterEpoch)) return _http2Adapter;
    if (_pinnedAdapterEpoch >= 0) {
      _http2Adapter.close();
      _http2Adapter = create();
    }
    _pinnedAdapterEpoch = epoch;
    return _http2Adapter;
  }

  // gets the HTTP/2 adapter for a prepared attempt. A pinned attempt whose pins are older than the pinned adapter
  // prepares its pins again before it dispatches: a new connection takes the newest pins prepared for its origin, and
  // an origin whose newest pins are from before the change would otherwise open a connection in the newer adapter
  // with the older pins, which later requests with the newer pins then reuse.
  Future<HttpClientAdapter> _adapterForAttempt(_PreparedAttempt attempt) async {
    if (!attempt.isPinned) return _unpinnedHttp2Adapter;
    var epoch = attempt.pinningEpoch;
    while (epoch < _pinnedAdapterEpoch) {
      final pinning = await _pinningCache.prepare(
        attempt.options.uri,
        shouldApplyPinning: true,
      );
      if (pinning.forceNoConnection) {
        throw DioException.connectionError(
          requestOptions: attempt.options,
          reason:
              'Approov pinning forced no connection for ${attempt.options.uri.host}.',
        );
      }
      // the newer configuration has no pins for the host
      if (!ApproovHttp2PinningCache.isPinned(pinning)) {
        return _unpinnedHttp2Adapter;
      }
      epoch = pinning.configEpoch;
    }
    return _pinnedAdapterFor(epoch);
  }

  // leaves a new HTTP/2 connection for a request without pinning on the system trusted roots
  void _configureUnpinnedClient(Uri uri, ClientSetting config) {}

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

    // whether the query of this hop is the one the app wrote: a redirect hop keeps it only when its location
    // inherits the query, as an empty or fragment-only location does
    var queryIsAppOwn = true;

    while (true) {
      final attempt = await _prepareAttempt(
        options,
        requestStream,
        redirects.isEmpty ? null : firstHopMutator,
        queryIsAppOwn,
      );
      if (redirects.isEmpty) firstHopMutator = attempt.mutator;
      ResponseBody response;
      try {
        final http2Adapter = await _adapterForAttempt(attempt);
        response = await http2Adapter.fetch(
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
      queryIsAppOwn = queryIsAppOwn && _inheritsQuery(redirectUri);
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
    bool queryIsAppOwn,
  ) async {
    final mapped = await ApproovDioRequestMapper.fromDio(
      options,
      requestStream,
      maxBodyBytesForSigning: maxBodyBytesForSigning,
      bodySigningPolicy: _bodySigningPolicy,
      mutator: mutator,
      queryIsAppOwn: queryIsAppOwn,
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
      isPinned: ApproovHttp2PinningCache.isPinned(pinning),
      pinningEpoch: pinning.configEpoch,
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

  // determines if a redirect location inherits the query of the URI it is resolved against (RFC 3986 section
  // 5.2.2): a reference with no scheme, authority, path or query, which is an empty or fragment-only location
  static bool _inheritsQuery(Uri redirectUri) {
    return !redirectUri.hasScheme &&
        !redirectUri.hasAuthority &&
        redirectUri.path.isEmpty &&
        !redirectUri.hasQuery;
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
    required this.isPinned,
    required this.pinningEpoch,
  });

  final RequestOptions options;
  final Stream<Uint8List>? requestStream;
  final bool hasRequestBody;
  final Uint8List? replayableBodyBytes;
  final ApproovServiceMutator? mutator;

  // whether the request must use a pinned connection
  final bool isPinned;

  // the config epoch of the pins the request was prepared with
  final int pinningEpoch;
}

class _RedirectedRequest {
  const _RedirectedRequest({
    required this.options,
    required this.requestStream,
  });

  final RequestOptions options;
  final Stream<Uint8List>? requestStream;
}
