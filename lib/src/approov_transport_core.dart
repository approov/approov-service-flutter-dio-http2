import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'request_mutator.dart';

/// Policy used when Dio provides a streaming request body.
enum ApproovBodySigningPolicy {
  /// Never buffer a streaming body for signing. The core receives
  /// [ApproovTransportRequest.bodyBytes] as null.
  skipDigestForStreamingBodies,

  /// Buffer up to the adapter's configured signing limit. Bodies over the
  /// limit are replayed, but exposed to the core as streaming.
  bufferUpToLimit,

  /// Buffer the body up to the adapter's signing limit, as [bufferUpToLimit]
  /// does. A body over the limit is rejected before Approov request
  /// preparation.
  failIfBodyDigestRequiredAndStreaming,
}

/// HTTP/2 fallback policy.
enum ApproovHttp2FallbackPolicy {
  /// Fail the request if ALPN does not negotiate HTTP/2.
  failIfHttp2Unavailable,

  /// Retry the already prepared request through a protected HTTP/1.1 path.
  protectedHttp1,
}

/// Redirect policy for the adapter.
enum ApproovRedirectPolicy {
  /// Handle redirects in this adapter so Approov processing runs for each URI.
  manual,
}

/// Transport-neutral request representation consumed by the Approov core.
class ApproovTransportRequest {
  const ApproovTransportRequest({
    required this.method,
    required this.uri,
    required this.headers,
    required this.bodyBytes,
    required this.bodyIsStreaming,
    this.mutator,
    this.queryIsAppOwn,
  });

  final String method;
  final Uri uri;
  final Map<String, List<String>> headers;
  final Uint8List? bodyBytes;
  final bool bodyIsStreaming;

  /// The mutator that processed the first hop of this request, so that a redirect is protected with the same
  /// decisions. Null on the first hop, where the current service mutator is used.
  final ApproovServiceMutator? mutator;

  /// Whether the query of [uri] is the one the app wrote, so that its secure string placeholders are substituted.
  /// A redirect hop whose location is empty or only a fragment inherits the app's query, while a query the server
  /// sent is never substituted (spec 7.3). Null means true on the first hop and false on a redirect hop, which is
  /// known by a non-null [mutator].
  final bool? queryIsAppOwn;
}

/// Transport-neutral prepared request returned by the Approov core.
class ApproovPreparedRequest {
  const ApproovPreparedRequest({
    required this.method,
    required this.uri,
    required this.headers,
    required this.bodyBytes,
    required this.bodyIsStreaming,
    required this.shouldProcessApproov,
    required this.shouldApplyPinning,
    this.bodyStream,
    this.mutations,
    this.mutator,
  });

  factory ApproovPreparedRequest.fromRequest(
    ApproovTransportRequest request, {
    bool shouldProcessApproov = true,
    bool shouldApplyPinning = true,
    Stream<Uint8List>? bodyStream,
    Object? mutations,
    ApproovServiceMutator? mutator,
  }) {
    return ApproovPreparedRequest(
      method: request.method,
      uri: request.uri,
      headers: request.headers,
      bodyBytes: request.bodyBytes,
      bodyIsStreaming: request.bodyIsStreaming,
      shouldProcessApproov: shouldProcessApproov,
      shouldApplyPinning: shouldApplyPinning,
      bodyStream: bodyStream,
      mutations: mutations,
      mutator: mutator ?? request.mutator,
    );
  }

  final String method;
  final Uri uri;
  final Map<String, List<String>> headers;
  final Uint8List? bodyBytes;
  final bool bodyIsStreaming;
  final bool shouldProcessApproov;
  final bool shouldApplyPinning;
  final Stream<Uint8List>? bodyStream;
  final Object? mutations;

  /// The mutator that made the decisions for this request. Pass it in the [ApproovTransportRequest] of each
  /// redirect hop.
  final ApproovServiceMutator? mutator;
}

/// Pinning state prepared asynchronously before dio_http2_adapter creates a
/// synchronous socket client.
class ApproovPinningConfig {
  const ApproovPinningConfig({
    required this.configEpoch,
    this.securityContext,
    this.forceNoConnection = false,
    this.pinningBypassed = false,
    this.badCertificateCallback,
    this.validateCertificate,
  });

  factory ApproovPinningConfig.bypassed({required int configEpoch}) {
    return ApproovPinningConfig(
      configEpoch: configEpoch,
      pinningBypassed: true,
    );
  }

  final SecurityContext? securityContext;
  final bool forceNoConnection;
  final bool pinningBypassed;
  final int configEpoch;
  final bool Function(X509Certificate certificate, String host, int port)?
      badCertificateCallback;
  final bool Function(X509Certificate? certificate, String host, int port)?
      validateCertificate;
}

/// Minimal bridge required by [ApproovDioHttp2Adapter].
///
/// Bridge between the Dio transport adapter and the local Approov service
/// implementation. Tests can provide a fake core without initializing the
/// native Approov SDK.
abstract class ApproovTransportCore {
  const ApproovTransportCore();

  Future<ApproovPreparedRequest> prepareTransportRequest(
    ApproovTransportRequest request,
  );

  Future<ApproovPinningConfig> preparePinningForUri(Uri uri);

  void invalidatePinningForHost(String host);

  int get currentConfigEpoch;
}
