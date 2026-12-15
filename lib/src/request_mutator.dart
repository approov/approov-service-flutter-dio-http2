import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:enum_to_string/enum_to_string.dart';

// the zone key holding the exceptions raised by the standard decisions during a mutator hook call
final Object _standardDecisionsKey = Object();

/// Gets the form of a URL that may be logged or put in an exception message: scheme, host, any non-default port
/// and path, without the user info, query or fragment, which may carry personal data or a secure string. This is
/// internal to the package.
///
/// @param url is the URL string
/// @return the URL without user info, query or fragment, or "(URL not shown)" if it is not an http or https URL
String loggableURL(String? url) {
  final parsed = (url == null) ? null : Uri.tryParse(url);
  if ((parsed == null) || ((parsed.scheme != "http") && (parsed.scheme != "https")) || !parsed.hasAuthority) {
    return "(URL not shown)";
  }
  return Uri(
    scheme: parsed.scheme,
    host: parsed.host,
    port: parsed.hasPort ? parsed.port : null,
    path: parsed.path,
  ).toString();
}

/// Marks an exception as raised by a standard decision of [ApproovServiceMutator], so that the service layer can
/// tell it apart from an exception raised by the app's own mutator code. This is internal to the package.
///
/// @param e is the exception the decision raises
/// @return the exception, to be thrown
E markStandardDecision<E extends ApproovException>(E e) {
  final made = Zone.current[_standardDecisionsKey];
  if (made is Set<Object>) made.add(e);
  return e;
}

/// Calls a mutator hook and reports whether an [ApproovException] it throws came from a standard decision. This is
/// internal to the package.
///
/// @param call is the call into the mutator
/// @param isStandard is called with true if the hook threw an exception raised by a standard decision
/// @return the result of the hook
Future<T> runMutatorHook<T>(FutureOr<T> Function() call, void Function(bool) isStandard) async {
  final made = Set<Object>.identity();
  try {
    return await runZoned(() => Future<T>.sync(call), zoneValues: {_standardDecisionsKey: made});
  } catch (e) {
    isStandard(made.contains(e));
    rethrow;
  }
}

/// Potential status values returned by an Approov fetch operation.
///
/// These values are shared across token fetch, secure string fetch and custom
/// JWT operations.
enum ApproovTokenFetchStatus {
  SUCCESS,
  NO_NETWORK,
  MITM_DETECTED,
  POOR_NETWORK,
  NO_APPROOV_SERVICE,
  BAD_URL,
  UNKNOWN_URL,
  UNPROTECTED_URL,
  NOT_INITIALIZED,
  NO_NETWORK_PERMISSION,
  MISSING_LIB_DEPENDENCY,
  INTERNAL_ERROR,
  REJECTED,
  DISABLED,
  UNKNOWN_KEY,
  BAD_KEY,
  BAD_PAYLOAD
}

/// Result payload returned from an Approov fetch operation.
///
/// This object carries both platform-provided result data and request-scoped
/// callback context (for example the request URL).
class ApproovTokenFetchResult {
  /// Creates a token fetch result value.
  ///
  /// @param tokenFetchStatus is the normalized status of the fetch operation
  /// @param token is the token/JWT value returned by the SDK when available
  /// @param secureString is the secure string value for secure string lookups
  /// @param arc is the attestation response code from the SDK
  /// @param rejectionReasons is the textual rejection reason details
  /// @param isConfigChanged is true if SDK config changed during fetch
  /// @param isForceApplyPins is true if pins must be refreshed before traffic
  /// @param measurementConfig is measurement configuration bytes from SDK
  /// @param loggableToken is a token-safe logging value
  /// @param traceID is the trace identifier associated with the fetch, or null if the SDK provided none
  /// @param requestURL is the request URL associated with the fetch, if known
  /// @param proceedOnNetworkFail is not used and is always false
  /// @param useApproovStatusIfNoToken indicates status fallback token semantics
  ApproovTokenFetchResult({
    required this.tokenFetchStatus,
    required this.token,
    required this.secureString,
    required this.arc,
    required this.rejectionReasons,
    required this.isConfigChanged,
    required this.isForceApplyPins,
    required this.measurementConfig,
    required this.loggableToken,
    required String? traceID,
    required this.requestURL,
    @Deprecated('Not used: setProceedOnNetworkFail is removed') this.proceedOnNetworkFail = false,
    required this.useApproovStatusIfNoToken,
  })  : traceID = traceID ?? "",
        hasTraceID = traceID != null;

  /// Convenience constructor that parses a platform channel result map.
  ///
  /// @param tokenFetchResultMap is the raw map returned by the platform plugin
  /// @param requestURL is an optional request URL associated with the fetch
  /// @param proceedOnNetworkFail is not used
  /// @param useApproovStatusIfNoToken indicates status fallback token semantics
  /// @return a normalized [ApproovTokenFetchResult] instance
  factory ApproovTokenFetchResult.fromTokenFetchResultMap(
    Map tokenFetchResultMap, {
    String? requestURL,
    @Deprecated('Not used: setProceedOnNetworkFail is removed') bool proceedOnNetworkFail = false,
    bool useApproovStatusIfNoToken = false,
  }) {
    final parsedStatus = EnumToString.fromString(
      ApproovTokenFetchStatus.values,
      tokenFetchResultMap["TokenFetchStatus"],
    );
    return ApproovTokenFetchResult(
      tokenFetchStatus: parsedStatus ?? ApproovTokenFetchStatus.INTERNAL_ERROR,
      token: tokenFetchResultMap["Token"] ?? "",
      secureString: tokenFetchResultMap["SecureString"],
      arc: tokenFetchResultMap["ARC"] ?? "",
      rejectionReasons: tokenFetchResultMap["RejectionReasons"] ?? "",
      isConfigChanged: tokenFetchResultMap["IsConfigChanged"] ?? false,
      isForceApplyPins: tokenFetchResultMap["IsForceApplyPins"] ?? false,
      measurementConfig:
          tokenFetchResultMap["MeasurementConfig"] ?? Uint8List(0),
      loggableToken: tokenFetchResultMap["LoggableToken"] ?? "",
      traceID: tokenFetchResultMap["TraceID"],
      requestURL: requestURL,
      useApproovStatusIfNoToken: useApproovStatusIfNoToken,
    );
  }

  /// Normalized fetch status.
  final ApproovTokenFetchStatus tokenFetchStatus;

  /// Returned token value (or custom JWT value for custom JWT operations).
  final String token;

  /// Returned secure string value for secure string fetch operations.
  final String? secureString;

  /// Attestation response code returned by the SDK.
  final String arc;

  /// Additional rejection details returned by the SDK.
  final String rejectionReasons;

  /// True if SDK configuration changed during the operation.
  final bool isConfigChanged;

  /// True if pins must be force-applied before continuing traffic.
  final bool isForceApplyPins;

  /// Measurement configuration bytes returned by the SDK.
  final Uint8List measurementConfig;

  /// Logging-safe representation of the token fetch output.
  final String loggableToken;

  /// Trace identifier for the fetch operation, or an empty string if the SDK provided none.
  final String traceID;

  /// True if the SDK provided a trace identifier, even an empty one.
  final bool hasTraceID;

  /// Optional URL associated with the fetch operation.
  final String? requestURL;

  /// Not used and always false, since `setProceedOnNetworkFail` is removed.
  @Deprecated('Not used: setProceedOnNetworkFail is removed')
  final bool proceedOnNetworkFail;

  /// Snapshot of whether the status should be used as token value when empty.
  final bool useApproovStatusIfNoToken;

  /// Returns a copy of this result with optional callback-context overrides.
  ///
  /// @param requestURL overrides the request URL for callback consumers
  /// @param proceedOnNetworkFail is not used
  /// @param useApproovStatusIfNoToken overrides status fallback token behavior
  /// @return a copied [ApproovTokenFetchResult] with requested overrides
  ApproovTokenFetchResult copyWith({
    String? requestURL,
    @Deprecated('Not used: setProceedOnNetworkFail is removed') bool? proceedOnNetworkFail,
    bool? useApproovStatusIfNoToken,
  }) {
    return ApproovTokenFetchResult(
      tokenFetchStatus: tokenFetchStatus,
      token: token,
      secureString: secureString,
      arc: arc,
      rejectionReasons: rejectionReasons,
      isConfigChanged: isConfigChanged,
      isForceApplyPins: isForceApplyPins,
      measurementConfig: measurementConfig,
      loggableToken: loggableToken,
      traceID: hasTraceID ? traceID : null,
      requestURL: requestURL ?? this.requestURL,
      useApproovStatusIfNoToken:
          useApproovStatusIfNoToken ?? this.useApproovStatusIfNoToken,
    );
  }
}

/// Immutable snapshot of request metadata provided to mutator callbacks.
///
/// Header names are normalized to lowercase for case-insensitive lookup.
class ApproovRequestSnapshot {
  /// Creates a request snapshot.
  ///
  /// @param requestMethod is the HTTP method associated with the callback
  /// @param uri is the request URI at the callback point
  /// @param headers are the current request headers
  /// @param isURLExcluded is true when URL exclusion rules matched this request
  ApproovRequestSnapshot({
    required this.requestMethod,
    required this.uri,
    required Map<String, List<String>> headers,
    required this.isURLExcluded,
  }) : headers = LinkedHashMap<String, List<String>>.fromEntries(
          headers.entries.map((entry) => MapEntry(
              entry.key.toLowerCase(), List<String>.from(entry.value))),
        );

  /// HTTP method for the request.
  final String requestMethod;

  /// Request URI as seen at this callback point.
  final Uri uri;

  /// Snapshot of headers, keyed by lowercase header name.
  final LinkedHashMap<String, List<String>> headers;

  /// True when URL exclusion regex rules matched this request.
  final bool isURLExcluded;

  /// Checks if a header exists in this snapshot.
  ///
  /// @param headerName is the case-insensitive header name to test
  /// @return true if the header exists, otherwise false
  bool hasHeader(String headerName) =>
      headers.containsKey(headerName.toLowerCase());

  /// Returns the combined header value for a given header name.
  ///
  /// If a header has multiple values they are joined with `", "`.
  ///
  /// @param headerName is the case-insensitive header name to retrieve
  /// @return the combined header value, or null if header is absent
  String? headerValue(String headerName) {
    final values = headers[headerName.toLowerCase()];
    if (values == null || values.isEmpty) return null;
    return values.join(', ');
  }
}

/// Tracks request mutations applied during Approov request processing.
///
/// This payload is provided to `handleInterceptorProcessedRequest` so custom
/// mutators can inspect what was changed.
class ApproovRequestMutations {
  String? _tokenHeaderKey;
  String? _traceIDHeaderKey;
  final LinkedHashSet<String> _substitutionHeaderKeys = LinkedHashSet<String>();
  String? _originalURL;
  final LinkedHashSet<String> _substitutionQueryParamKeys =
      LinkedHashSet<String>();

  /// Gets the header name where an Approov token was written, if any.
  String? get tokenHeaderKey => _tokenHeaderKey;

  /// Records the header name where an Approov token was written.
  ///
  /// @param tokenHeaderKey is the token header name that was set
  void setTokenHeaderKey(String tokenHeaderKey) {
    _tokenHeaderKey = tokenHeaderKey;
  }

  /// Gets the header name where an Approov trace ID was written, if any.
  String? get traceIDHeaderKey => _traceIDHeaderKey;

  /// Records the header name where an Approov trace ID was written.
  ///
  /// @param traceIDHeaderKey is the trace ID header name that was set
  void setTraceIDHeaderKey(String traceIDHeaderKey) {
    _traceIDHeaderKey = traceIDHeaderKey;
  }

  /// Gets header names that were substituted using secure strings.
  List<String> get substitutionHeaderKeys =>
      List<String>.unmodifiable(_substitutionHeaderKeys);

  /// Replaces the tracked substituted header key set.
  ///
  /// @param substitutionHeaderKeys is the complete substituted header key list
  void setSubstitutionHeaderKeys(List<String> substitutionHeaderKeys) {
    _substitutionHeaderKeys
      ..clear()
      ..addAll(substitutionHeaderKeys);
  }

  /// Adds one substituted header key to the tracked mutation set.
  ///
  /// @param headerName is the substituted header name
  void addSubstitutionHeaderKey(String headerName) {
    _substitutionHeaderKeys.add(headerName);
  }

  /// Gets the original URL before any automatic query substitutions.
  String? get originalURL => _originalURL;

  /// Gets query parameter keys that were substituted using secure strings.
  List<String> get substitutionQueryParamKeys =>
      List<String>.unmodifiable(_substitutionQueryParamKeys);

  /// Replaces tracked query substitution results.
  ///
  /// @param originalURL is the URL before query substitutions were applied
  /// @param substitutionQueryParamKeys are substituted query parameter keys
  void setSubstitutionQueryParamResults(
      String originalURL, List<String> substitutionQueryParamKeys) {
    _originalURL = originalURL;
    _substitutionQueryParamKeys
      ..clear()
      ..addAll(substitutionQueryParamKeys);
  }

  /// Adds one substituted query parameter key.
  ///
  /// The first provided [originalURL] is retained for callback inspection.
  ///
  /// @param queryKey is the substituted query parameter key
  /// @param originalURL is the pre-substitution URL
  void addSubstitutionQueryParamKey(String queryKey, String originalURL) {
    _originalURL ??= originalURL;
    _substitutionQueryParamKeys.add(queryKey);
  }
}

/// Allows customization of Approov lifecycle and request processing behavior.
///
/// Extend this class and override the hooks to change a decision, then install it with
/// `ApproovService.setServiceMutator`. An app that wants a request aborted throws an exception from the relevant
/// hook. On the request path, the app receives an [ApproovException] that names the hook, with the thrown exception,
/// an [ApproovException] included, as its error. Only the exceptions of the standard CLOSE_FAILURE decisions and an
/// [ApproovException] thrown by a direct method hook (handlePrecheckResult, handleFetchTokenResult,
/// handleFetchSecureStringResult, handleFetchCustomJWTResult) reach the app unchanged.
class ApproovServiceMutator {
  /// Decisions that abort a request on a token fetch failure, which are also the defaults of this class. A request
  /// proceeds on `SUCCESS` and `NO_APPROOV_SERVICE`, `UNKNOWN_URL` and `UNPROTECTED_URL` get no Approov header, and
  /// every other token fetch status throws an [ApproovException]. A secure string is substituted on `SUCCESS`,
  /// while any other secure string status is written in place of the placeholder and the request proceeds.
  static final ApproovServiceMutator CLOSE_FAILURE = _CloseFailureMutator();

  /// Decisions that never abort a request. Every token fetch status except `UNKNOWN_URL` and `UNPROTECTED_URL`
  /// proceeds with the token header (holding the token on `SUCCESS`, otherwise an empty token or the status) and
  /// any trace header to an Approov API domain. A request that is not https, such as one with `BAD_URL`, gets no
  /// secure string. A secure string is only substituted on `SUCCESS`, any other status being written in place of
  /// the placeholder.
  static final ApproovServiceMutator ALWAYS_PROCEED = _AlwaysProceedMutator();

  /// The decisions in force until the app installs its own mutator, which are reinstated by
  /// `ApproovService.setServiceMutator(null)`. This is the same object as [CLOSE_FAILURE].
  static final ApproovServiceMutator DEFAULT = CLOSE_FAILURE;

  /// Determines if a status is a network failure: `NO_NETWORK`, `POOR_NETWORK` or `MITM_DETECTED`.
  ///
  /// @param status is the status to classify
  /// @return true if the status is a network failure, false otherwise
  static bool isNetworkFailure(ApproovTokenFetchStatus status) {
    switch (status) {
      case ApproovTokenFetchStatus.NO_NETWORK:
      case ApproovTokenFetchStatus.POOR_NETWORK:
      case ApproovTokenFetchStatus.MITM_DETECTED:
        return true;
      default:
        return false;
    }
  }

  /// Handles precheck results.
  ///
  /// Default behavior:
  /// - accepts `SUCCESS` and `UNKNOWN_KEY`
  /// - throws [ApproovRejectionException] for `REJECTED`
  /// - throws [ApproovNetworkException] for network-related failures
  /// - throws [ApproovException] for all other statuses
  ///
  /// @param approovResults is the precheck fetch result
  /// @throws ApproovException for any disallowed status
  FutureOr<void> handlePrecheckResult(ApproovTokenFetchResult approovResults) {
    final status = approovResults.tokenFetchStatus;
    switch (status) {
      case ApproovTokenFetchStatus.REJECTED:
        throw ApproovRejectionException(
            "precheck: ${status.name}: ${approovResults.arc} ${approovResults.rejectionReasons}",
            approovResults.arc,
            approovResults.rejectionReasons);
      case ApproovTokenFetchStatus.NO_NETWORK:
      case ApproovTokenFetchStatus.POOR_NETWORK:
      case ApproovTokenFetchStatus.MITM_DETECTED:
        throw ApproovNetworkException("precheck: ${status.name}");
      case ApproovTokenFetchStatus.SUCCESS:
      case ApproovTokenFetchStatus.UNKNOWN_KEY:
        break;
      default:
        throw ApproovException("precheck: ${status.name}");
    }
  }

  /// Handles direct `fetchToken` API results.
  ///
  /// Default behavior:
  /// - accepts `SUCCESS` only
  /// - throws [ApproovNetworkException] for network-related failures
  /// - throws [ApproovException] for all other statuses, `NO_APPROOV_SERVICE` included
  ///
  /// @param approovResults is the fetch result
  /// @throws ApproovException for any disallowed status
  FutureOr<void> handleFetchTokenResult(
      ApproovTokenFetchResult approovResults) {
    final status = approovResults.tokenFetchStatus;
    if (status == ApproovTokenFetchStatus.SUCCESS) return null;
    final message = "fetchToken for ${loggableURL(approovResults.requestURL)}: ${status.name}";
    if (isNetworkFailure(status)) throw ApproovNetworkException(message);
    throw ApproovException(message);
  }

  /// Handles direct `fetchSecureString` API results.
  ///
  /// Default behavior:
  /// - accepts `SUCCESS` and `UNKNOWN_KEY`
  /// - throws [ApproovRejectionException] for `REJECTED`
  /// - throws [ApproovNetworkException] for network-related failures
  /// - throws [ApproovException] for all other statuses
  ///
  /// @param approovResults is the secure string fetch result
  /// @param operation is a human-readable operation label (`lookup/definition`)
  /// @param key is the secure string key associated with the request
  /// @throws ApproovException for any disallowed status
  FutureOr<void> handleFetchSecureStringResult(
    ApproovTokenFetchResult approovResults,
    String operation,
    String key,
  ) {
    final status = approovResults.tokenFetchStatus;
    switch (status) {
      case ApproovTokenFetchStatus.REJECTED:
        throw ApproovRejectionException(
            "fetchSecureString $operation for $key: ${status.name}: ${approovResults.arc} ${approovResults.rejectionReasons}",
            approovResults.arc,
            approovResults.rejectionReasons);
      case ApproovTokenFetchStatus.NO_NETWORK:
      case ApproovTokenFetchStatus.POOR_NETWORK:
      case ApproovTokenFetchStatus.MITM_DETECTED:
        throw ApproovNetworkException(
            "fetchSecureString $operation for $key: ${status.name}");
      case ApproovTokenFetchStatus.SUCCESS:
      case ApproovTokenFetchStatus.UNKNOWN_KEY:
        break;
      default:
        throw ApproovException(
            "fetchSecureString $operation for $key: ${status.name}");
    }
  }

  /// Handles direct `fetchCustomJWT` API results.
  ///
  /// Default behavior:
  /// - accepts `SUCCESS`
  /// - throws [ApproovRejectionException] for `REJECTED`
  /// - throws [ApproovNetworkException] for network-related failures
  /// - throws [ApproovException] for all other statuses
  ///
  /// @param approovResults is the custom JWT fetch result
  /// @throws ApproovException for any disallowed status
  FutureOr<void> handleFetchCustomJWTResult(
      ApproovTokenFetchResult approovResults) {
    final status = approovResults.tokenFetchStatus;
    switch (status) {
      case ApproovTokenFetchStatus.REJECTED:
        throw ApproovRejectionException(
            "fetchCustomJWT: ${status.name}: ${approovResults.arc} ${approovResults.rejectionReasons}",
            approovResults.arc,
            approovResults.rejectionReasons);
      case ApproovTokenFetchStatus.NO_NETWORK:
      case ApproovTokenFetchStatus.POOR_NETWORK:
      case ApproovTokenFetchStatus.MITM_DETECTED:
        throw ApproovNetworkException("fetchCustomJWT: ${status.name}");
      case ApproovTokenFetchStatus.SUCCESS:
        break;
      default:
        throw ApproovException("fetchCustomJWT: ${status.name}");
    }
  }

  /// Decides whether interceptor processing should run for a request.
  ///
  /// Default behavior skips processing for URLs matched by exclusion rules.
  ///
  /// @param request is the request snapshot at interceptor entry
  /// @return true to continue interceptor processing, otherwise false
  FutureOr<bool> handleInterceptorShouldProcessRequest(
      ApproovRequestSnapshot request) {
    return !request.isURLExcluded;
  }

  /// Handles token fetch result during interceptor request processing.
  ///
  /// The result decides the Approov headers, never the secure strings, which are only substituted for `SUCCESS`
  /// and `UNPROTECTED_URL` over https. True on `SUCCESS` adds the token and trace headers, true on a failure status
  /// adds the token header with an empty token or the status and any trace header, and `UNKNOWN_URL` or
  /// `UNPROTECTED_URL` add nothing whatever this returns. True on `BAD_URL`, or for any request that is not https,
  /// adds the token header with an empty token or the status and any trace header, and no secure string. Note that
  /// for a failure on a host that is not an Approov API domain (not in the
  /// SDK pin set) the request is sent untouched whatever this returns, unless an overriding implementation throws
  /// its own exception.
  ///
  /// Default behavior:
  /// - returns true for `SUCCESS` and `NO_APPROOV_SERVICE`
  /// - returns false for `UNKNOWN_URL` and `UNPROTECTED_URL`
  /// - on `NO_NETWORK` / `POOR_NETWORK` / `MITM_DETECTED`, returns true when
  ///   `approovResults.useApproovStatusIfNoToken` is enabled, otherwise throws [ApproovNetworkException]
  /// - throws [ApproovException] for all other statuses
  ///
  /// @param approovResults is the interceptor token fetch result
  /// @param url is the request URL being processed
  /// @return true to proceed with the Approov headers the status allows, false to proceed without them
  /// @throws ApproovException if the request is to be aborted
  FutureOr<bool> handleInterceptorFetchTokenResult(
      ApproovTokenFetchResult approovResults, String url) {
    final status = approovResults.tokenFetchStatus;
    switch (status) {
      case ApproovTokenFetchStatus.SUCCESS:
      case ApproovTokenFetchStatus.NO_APPROOV_SERVICE:
        // NO_APPROOV_SERVICE proceeds with an empty token header (or the status) and any trace ID
        return true;
      case ApproovTokenFetchStatus.UNKNOWN_URL:
      case ApproovTokenFetchStatus.UNPROTECTED_URL:
        return false;
      default:
        final message = "Approov token fetch for ${loggableURL(url)}: ${status.name}";
        if (isNetworkFailure(status)) {
          // a network failure proceeds if the status is to be sent in the token header instead
          if (approovResults.useApproovStatusIfNoToken) return true;
          throw markStandardDecision(ApproovNetworkException(message));
        }
        throw markStandardDecision(ApproovException(message));
    }
  }

  /// Handles secure string substitution result for a header. This is only called for a request to a
  /// token-protected or secrets-only API over https. If the request proceeds without a secure string then the
  /// fetch status name replaces the placeholder after any required prefix, except for `UNKNOWN_KEY` where the
  /// value is left as the app wrote it.
  ///
  /// Default behavior returns true only for `SUCCESS` and never throws.
  ///
  /// @param approovResults is the secure string fetch result
  /// @param header is the header name being substituted
  /// @return true to apply substitution, false to skip it
  /// @throws ApproovException if an overriding implementation aborts the request
  FutureOr<bool> handleInterceptorHeaderSubstitutionResult(
      ApproovTokenFetchResult approovResults, String header) {
    return approovResults.tokenFetchStatus == ApproovTokenFetchStatus.SUCCESS;
  }

  /// Handles secure string substitution result for a query parameter. This is only called for a request to a
  /// token-protected or secrets-only API over https, and never for the query of a redirect target. If the request
  /// proceeds without a secure string then the fetch status name replaces the placeholder, except for
  /// `UNKNOWN_KEY` where the value is left as the app wrote it.
  ///
  /// Default behavior returns true only for `SUCCESS` and never throws.
  ///
  /// @param approovResults is the secure string fetch result
  /// @param queryKey is the query parameter key being substituted
  /// @return true to apply substitution, false to skip it
  /// @throws ApproovException if an overriding implementation aborts the request
  FutureOr<bool> handleInterceptorQueryParamSubstitutionResult(
      ApproovTokenFetchResult approovResults, String queryKey) {
    return approovResults.tokenFetchStatus == ApproovTokenFetchStatus.SUCCESS;
  }

  /// Called after interceptor processing finishes for a request.
  ///
  /// Default behavior is a no-op.
  ///
  /// @param request is the processed request object (typically `HttpClientRequest`)
  /// @param changes describes all mutations applied during processing
  FutureOr<void> handleInterceptorProcessedRequest(
      dynamic request, ApproovRequestMutations changes) {}

  /// Decides whether pinning setup should run for a request.
  ///
  /// Default behavior always enables pinning processing.
  ///
  /// @param request is the request snapshot at pinning decision point
  /// @return true to apply pinning behavior, false to bypass pinning setup
  FutureOr<bool> handlePinningShouldProcessRequest(
      ApproovRequestSnapshot request) {
    return true;
  }
}

// _CloseFailureMutator makes the decisions of the base class, which abort a request on a token fetch failure.
class _CloseFailureMutator extends ApproovServiceMutator {
  @override
  String toString() => "ApproovServiceMutator.CLOSE_FAILURE";
}

// _AlwaysProceedMutator makes decisions that never abort a request.
class _AlwaysProceedMutator extends ApproovServiceMutator {
  @override
  String toString() => "ApproovServiceMutator.ALWAYS_PROCEED";

  @override
  FutureOr<bool> handleInterceptorFetchTokenResult(ApproovTokenFetchResult approovResults, String url) {
    switch (approovResults.tokenFetchStatus) {
      case ApproovTokenFetchStatus.UNKNOWN_URL:
      case ApproovTokenFetchStatus.UNPROTECTED_URL:
        // continue without any headers for unprotected URLs
        return false;
      default:
        // SUCCESS adds the token, while any failure proceeds with an empty token header or the status in it
        return true;
    }
  }
}

/// Base exception for Approov SDK and mutator related failures.
class ApproovException implements Exception {
  /// Root failure reason.
  String? cause;

  /// The error that caused this exception, such as a RequiredBodyDigestException that fails message signing, or
  /// null if there is none.
  final Object? error;

  /// Creates a new exception with a message.
  ///
  /// @param cause is the underlying error reason
  /// @param error is the error that caused this exception, or null if there is none
  ApproovException(String cause, {this.error}) {
    this.cause = cause;
  }

  @override
  String toString() {
    return "ApproovException: $cause";
  }
}

/// Exception indicating temporary network-related failures.
class ApproovNetworkException extends ApproovException {
  /// Creates a new network exception.
  ///
  /// @param cause is the underlying error reason
  ApproovNetworkException(String cause) : super(cause);

  @override
  String toString() {
    return "ApproovNetworkException: $cause";
  }
}

/// Exception carrying explicit rejection metadata from Approov.
class ApproovRejectionException extends ApproovException {
  /// Attestation response code associated with the rejection.
  String? arc;

  /// Detailed rejection reasons associated with the rejection.
  String? rejectionReasons;

  /// Creates a rejection exception with ARC and rejection reason details.
  ///
  /// @param cause is the underlying error reason
  /// @param arc is the attestation response code
  /// @param rejectionReasons is the detailed rejection reason text
  ApproovRejectionException(String cause, String arc, String rejectionReasons)
      : super(cause) {
    this.arc = arc;
    this.rejectionReasons = rejectionReasons;
  }

  @override
  String toString() {
    return "ApproovRejectionException: $cause ARC:$arc reasons:$rejectionReasons";
  }
}
