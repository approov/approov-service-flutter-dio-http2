/*
 * Copyright (c) 2022-2025 Approov Ltd.
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
 * documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
 * rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to
 * permit persons to whom the Software is furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
 * Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
 * WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
 * COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
 * OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
 */

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:core';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:asn1lib/asn1lib.dart';
import 'package:crypto/crypto.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart' as httpio;
import 'package:logger/logger.dart';
import 'package:pem/pem.dart';
import 'package:mutex/mutex.dart';
import 'message_signing.dart';
import 'approov_transport_core.dart';
import 'request_mutator.dart';
export 'message_signing.dart'
    show
        ApproovMessageSigning,
        ApproovSigningContext,
        RequiredBodyDigestException,
        SignatureBaseBuilder,
        SignatureDigest,
        SignatureParameters,
        SignatureParametersFactory,
        UnsupportedSignatureAlgorithmException;
export 'request_mutator.dart'
    show
        ApproovException,
        ApproovNetworkException,
        ApproovRejectionException,
        ApproovRequestMutations,
        ApproovRequestSnapshot,
        ApproovServiceMutator,
        ApproovTokenFetchResult,
        ApproovTokenFetchStatus;

/// Service-layer logging levels for the Approov Flutter integration.
///
/// - [OFF]: disables all package logging output.
/// - [ERROR]: logs only errors.
/// - [WARNING]: logs warnings and errors.
/// - [INFO]: adds information lines.
/// - [DEBUG]: adds the debug lines, including the loggable token of each request.
/// - [TRACE]: the same as [DEBUG].
enum ApproovLogLevel {
  OFF,
  ERROR,
  WARNING,
  INFO,
  DEBUG,
  @Deprecated('Use DEBUG')
  TRACE
}

ApproovLogLevel _approovLoggingLevel = ApproovLogLevel.WARNING;

class _ApproovLogFilter extends LogFilter {
  @override
  bool shouldLog(LogEvent event) {
    switch (_approovLoggingLevel) {
      case ApproovLogLevel.OFF:
        return false;
      case ApproovLogLevel.ERROR:
        return event.level.index >= Level.error.index;
      case ApproovLogLevel.WARNING:
        return event.level.index >= Level.warning.index;
      case ApproovLogLevel.INFO:
        return event.level.index >= Level.info.index;
      default:
        // DEBUG and TRACE write every line
        return true;
    }
  }
}

// Logger
final Logger Log = Logger(
  filter: _ApproovLogFilter(),
  printer: PrettyPrinter(
    methodCount: 0,
    errorMethodCount: 8,
    lineLength: 120,
    colors: false,
    printEmojis: false,
    dateTimeFormat: DateTimeFormat.onlyTimeAndSinceStart,
  ),
);

// ApproovService is a singleton for managing the underlying Approov SDK itself. It provides a number of user accessible
// methods and management for its configuration.
class ApproovService {
  // logging tag
  static const String TAG = "ApproovService";

  /// Version of this service layer, reported to the Approov SDK as a user property at initialization. Keep this the
  /// same as the version in pubspec.yaml.
  static const String serviceLayerVersion = "3.7.0";

  // the user property reported to the Approov SDK at initialization
  static const String _userProperty = "approov-service-flutter-dio-http2/$serviceLayerVersion";

  // foreground channel for communicating with the platform specific layers (used by the root isolate) - this is
  // used in all cases where the operation is not expected to block for an extended period and also from the root
  // isolate where a callback may be received
  static const MethodChannel _fgChannel =
      const MethodChannel('approov_service_flutter_dio_http2_fg');

  // background channel for communicating with the platform specific layers  - this is
  // used by background isolates & in cases where the operation may block for an extended period and to ensure potentially blocking calls,
  // such as initialize or getPins, do not tie up the caller's thread
  static const MethodChannel _bgChannel =
      const MethodChannel('approov_service_flutter_dio_http2_bg');

  // header that will be added to Approov enabled requests
  static const String APPROOV_HEADER = "Approov-Token";

  // header that will carry the Approov TraceID associated with a token fetch
  static const String APPROOV_TRACE_ID_HEADER = "Approov-TraceID";

  // any prefix to be added before the Approov token, such as "Bearer "
  static const String APPROOV_TOKEN_PREFIX = "";

  // mutex to control access to the initialization process
  static final _initMutex = Mutex();

  // future for the SDK initialization that should be awaited on before performing any other SDK operations
  static Future<void>? _futureInitialization = null;

  // header used when adding the Approov Token to network requests
  static String _approovTokenHeader = APPROOV_HEADER;

  // header used when adding the Approov TraceID to network requests, null disables the header
  static String? _approovTraceIDHeader = APPROOV_TRACE_ID_HEADER;

  // prefix for the above header (like Bearer)
  static String _approovTokenPrefix = APPROOV_TOKEN_PREFIX;

  // indicates whether the Approov SDK has been initialized
  static bool _isInitialized = false;

  // indicates whether the Approov SDK is active and protecting traffic
  static bool _isApproovEnabled = false;

  // initial configuration string provided
  static String? _initialConfig = null;

  // configuration epoch used to determine if the configuration has changed to allow caches at
  // higher levels to be invalidated. This is actually obtained from the platform layer since
  // only it can provide common state between all isolates and we want a dynamic configuration
  // upddate in one isolate to impact the caching of all of them.
  static int _configEpoch = 0;

  // shows if this is the root or a background isolate
  static bool _isRootIsolate = false;

  // true if network-related token fetch failures should be injected in the configured
  // token header as status enum values when no token is available.
  static bool _useApproovStatusIfNoToken = false;

  // any header to be used for binding in Approov tokens or null if not set
  static String? _bindingHeader = null;

  // map of headers that should have their values substituted for secure strings, mapped to their
  // required prefixes
  static Map<String, String> _substitutionHeaders = {};

  // map of query parameter keys that should have their values substituted for secure strings,
  // mapped to compiled regular expressions that capture the value.
  static Map<String, RegExp> _substitutionQueryParams = {};

  // map of URL regexs that should be excluded from any Approov protection, mapped to the regular expressions
  static Map<String, RegExp> _exclusionURLRegexs = {};

  // mutator used to customize Approov behavior.
  static ApproovServiceMutator _serviceMutator = ApproovServiceMutator.DEFAULT;

  // configuration for automatically signing outbound requests using Approov
  static ApproovMessageSigning? _messageSigning;

  // the ARC of the most recent token, secure string or custom JWT fetch
  static String _lastARC = "";

  // true once the warning that requests are sent before initialization has been logged
  static bool _notInitializedWarned = false;

  // lock held while a request sets its token binding value and fetches its token
  static final _bindingMutex = Mutex();

  // true once the deprecation warning of getMessageSignature has been logged
  static bool _messageSignatureDeprecationLogged = false;

  // cached host certificates obtaining from probing the relevant host domains
  static Map<String, List<Uint8List>?> _hostCertificates =
      Map<String, List<Uint8List>?>();

  // next transaction ID to be used for the next asynchronous transaction - we choose this randomly for
  // each isolate to avoid collisions between transactions in isolates since they share a common native plugin
  static int transactionID = Random().nextInt(1000000);

  // map of transactions that are being performed asynchronously in the platform layer
  static Map<String, Completer<dynamic>> _platformTransactions =
      Map<String, Completer<dynamic>>();

  static const int _maxTraceLogValueLength = 1200;
  static const int _maxTraceLogStringLength = 256;

  static bool _isSensitiveLogField(String? key) {
    if (key == null) return false;
    final lowerKey = key.toLowerCase();
    const sensitiveFields = <String>[
      "token",
      "securestring",
      "signature",
      "authorization",
      "devkey",
      "initialconfig",
      "payload",
      "newdef",
      "message",
      "data",
      "measurementconfig",
      "loggabletoken",
      "traceid",
    ];
    for (final field in sensitiveFields) {
      if (lowerKey.contains(field)) return true;
    }
    return false;
  }

  static dynamic _sanitizeForTraceLog(dynamic value,
      {String? fieldName, int depth = 0}) {
    if (depth > 4) return "<depth-limit>";
    if (value == null) return "null";
    if (value is Uint8List) return "<Uint8List len=${value.length}>";
    if (value is ByteData) return "<ByteData len=${value.lengthInBytes}>";
    if (value is Map) {
      final sanitized = <String, dynamic>{};
      value.forEach((key, mapValue) {
        final mapKey = key.toString();
        sanitized[mapKey] =
            _sanitizeForTraceLog(mapValue, fieldName: mapKey, depth: depth + 1);
      });
      return sanitized;
    }
    if (value is Iterable) {
      return value
          .map((entry) => _sanitizeForTraceLog(entry, depth: depth + 1))
          .toList(growable: false);
    }
    if (value is String) {
      if (_isSensitiveLogField(fieldName)) {
        return "<redacted len=${value.length}>";
      }
      if (fieldName?.toLowerCase() == "url") return loggableURL(value);
      if (value.length > _maxTraceLogStringLength) {
        return "${value.substring(0, _maxTraceLogStringLength)}...(${value.length} chars)";
      }
      return value;
    }
    if (value is num || value is bool) return value;
    return value.toString();
  }

  static String _traceLogValue(dynamic value, {String? fieldName}) {
    final sanitized = _sanitizeForTraceLog(value, fieldName: fieldName);
    final asString = sanitized.toString();
    if (asString.length <= _maxTraceLogValueLength) return asString;
    final overflow = asString.length - _maxTraceLogValueLength;
    return "${asString.substring(0, _maxTraceLogValueLength)}...(+$overflow chars)";
  }

  static Future<T?> _invokeMethodChannel<T>(
    MethodChannel channel,
    String channelName,
    String method, [
    dynamic arguments,
  ]) async {
    final stopWatch = Stopwatch()..start();
    Log.d(
        "$TAG: -> [$channelName] $method args=${_traceLogValue(arguments, fieldName: method)}");
    try {
      final result = await channel.invokeMethod<T>(method, arguments);
      Log.d(
          "$TAG: <- [$channelName] $method ${stopWatch.elapsedMilliseconds}ms result=${_traceLogValue(result, fieldName: method)}");
      return result;
    } on PlatformException catch (err) {
      Log.e(
          "$TAG: [$channelName] $method failed after ${stopWatch.elapsedMilliseconds}ms: ${err.code} ${err.message}");
      Log.d(
          "$TAG: [$channelName] $method details=${_traceLogValue(err.details, fieldName: method)}");
      rethrow;
    } catch (err, stack) {
      Log.e(
          "$TAG: [$channelName] $method failed after ${stopWatch.elapsedMilliseconds}ms: $err");
      Log.d("$TAG: [$channelName] $method stack: $stack");
      rethrow;
    }
  }

  static Future<T?> _invokeFgMethod<T>(String method,
      [dynamic arguments]) async {
    return await _invokeMethodChannel<T>(_fgChannel, "fg", method, arguments);
  }

  static Future<T?> _invokeBgMethod<T>(String method,
      [dynamic arguments]) async {
    return await _invokeMethodChannel<T>(_bgChannel, "bg", method, arguments);
  }

  /**
   * Handles a response from the platform layer for an asynchronous transaction. This
   * provides arguments including a unique transaction ID which is used to match up
   * with the request. Each transaction is associated with a Completer which is used
   * to mark when the request is complete.
   * 
   * @param arguments are the arguments provided by the platform layer
   */
  static void _handleResponse(dynamic arguments) {
    final String transactionID = arguments["TransactionID"] as String;
    final Completer<dynamic>? transaction =
        _platformTransactions[transactionID];
    if (transaction != null) {
      transaction.complete(arguments);
      _platformTransactions.remove(transactionID);
    }
  }

  /// Creates a detached snapshot of headers for callback-safe mutation logic.
  ///
  /// @param headers are the live request headers to snapshot
  /// @return map copy of header names to value lists
  static Map<String, List<String>> _snapshotHeaders(HttpHeaders headers) {
    final snapshot = <String, List<String>>{};
    headers.forEach((name, values) {
      snapshot[name] = List<String>.from(values);
    });
    return snapshot;
  }

  /// Checks whether a URL matches any configured exclusion regex.
  ///
  /// @param url is the URL string to test
  /// @return true if request protection should be excluded, otherwise false
  static bool _isExcludedUrl(String url) {
    for (final regExp in _exclusionURLRegexs.values) {
      if (regExp.hasMatch(url)) return true;
    }
    return false;
  }

  /// Builds a request snapshot for mutator callbacks.
  ///
  /// @param method is the request HTTP method
  /// @param uri is the request URI
  /// @param headers are request headers at snapshot time
  /// @return immutable snapshot for mutator decision callbacks
  static ApproovRequestSnapshot _requestSnapshotFromUri(
      String method, Uri uri, Map<String, List<String>> headers) {
    return ApproovRequestSnapshot(
      requestMethod: method,
      uri: uri,
      headers: headers,
      isURLExcluded: _isExcludedUrl(uri.toString()),
    );
  }

  /// Calls a hook of a service mutator. An ApproovException the hook throws passes through unchanged, while any
  /// other exception is logged and converted to an ApproovException naming the hook.
  ///
  /// @param hook is the name of the hook, for the log and the exception message
  /// @param mutator is the mutator to call
  /// @param call is the call into the mutator
  /// @return the result of the hook
  /// @throws ApproovException if the hook throws
  static Future<T> _callMutator<T>(String hook, ApproovServiceMutator mutator,
      FutureOr<T> Function(ApproovServiceMutator mutator) call) async {
    try {
      return await Future<T>.sync(() => call(mutator));
    } on ApproovException {
      rethrow;
    } catch (err) {
      throw _mutatorFailure(hook, err);
    }
  }

  /// Calls a hook of a service mutator as _callMutator does, except that an exception raised by a standard
  /// decision of ApproovServiceMutator is ignored, in which case null is returned. This is used where the standard
  /// decisions never abort a request but an app's own hook may.
  ///
  /// @param hook is the name of the hook
  /// @param mutator is the mutator to call
  /// @param call is the call into the mutator
  /// @return the result of the hook, or null if an exception raised by a standard decision was ignored
  /// @throws ApproovException if the app's own hook code throws
  static Future<T?> _callMutatorIgnoringStandard<T>(String hook, ApproovServiceMutator mutator,
      FutureOr<T> Function(ApproovServiceMutator mutator) call) async {
    var isStandard = false;
    try {
      return await runMutatorHook<T>(() => call(mutator), (standard) => isStandard = standard);
    } on ApproovException {
      if (isStandard) return null;
      rethrow;
    } catch (err) {
      throw _mutatorFailure(hook, err);
    }
  }

  /// Converts an exception thrown by a hook of a service mutator into an ApproovException naming the hook, logged
  /// at error level.
  ///
  /// @param hook is the name of the hook
  /// @param err is the exception the hook threw
  /// @return the exception to throw
  static ApproovException _mutatorFailure(String hook, Object err) {
    final message = "ApproovServiceMutator.$hook failed: $err";
    Log.e("$TAG: $message");
    return ApproovException(message);
  }

  /// Waits for any initialization and determines if Approov protection is enabled for a request. Before any
  /// initialization a request is sent without Approov protection, which is logged once as a warning.
  ///
  /// @return true if Approov protection is enabled, false otherwise
  static Future<bool> _isProtectionReady() async {
    final futureInitialization = _futureInitialization;
    if (futureInitialization != null) {
      try {
        await futureInitialization;
      } catch (_) {
        // a failed initialization leaves the state of any earlier successful one unchanged
      }
    }
    if (_isInitialized) return _isApproovEnabled;
    if (!_notInitializedWarned) {
      _notInitializedWarned = true;
      Log.w("$TAG: not initialized, requests are sent without Approov protection");
    }
    return false;
  }

  /// Sets the Approov user property to the name and version of this service layer. The property is diagnostic
  /// only, so a failure is logged as an error and does not fail the initialization.
  static Future<void> _setUserProperty() async {
    try {
      await _invokeFgMethod('setUserProperty', <String, dynamic>{"property": _userProperty});
    } catch (err) {
      Log.e("$TAG: initialize: Approov user property not set: $err");
    }
  }

  /// Initialize the Approov SDK. This must be called prior to any other methods on the ApproovService. This does not
  /// actually initialize the SDK at this point, but sets up the intialization which can then be awaited on by other
  /// methods which need it to be initialized.
  ///
  /// @param config is the configuration string
  /// @param comment is an optional comment used during initialization or null if not required
  static Future<void> initialize(String config, [String? comment]) async {
    if (_futureInitialization != null) {
      // ensure we wait in case initialize has been called previously
      try {
        await _futureInitialization;
      } catch (_) {
        // If the previous initialization failed, we clean it up so a new initialization can be attempted.
        _futureInitialization = null;
      }
    }
    final futureInitialization = _initializeAsync(config, comment);
    _futureInitialization = futureInitialization;
    try {
      await futureInitialization;
    } catch (err) {
      // a failed initialization keeps any earlier successful one, otherwise the next initialize call can retry
      if (identical(_futureInitialization, futureInitialization)) {
        _futureInitialization = _isInitialized ? Future<void>.value() : null;
      }
      rethrow;
    }
  }

  /// Internal method to ensure that the Approov SDK has been initialized before any other methods are called.
  ///
  /// @throws ApproovException if the SDK has not been initialized
  static Future<void> _requireInitialized() async {
    if (_futureInitialization == null)
      throw ApproovException("ApproovService has not been initialized");
    else
      await _futureInitialization;
  }

  /// Provide the initialization config for the Approov SDK. This is done asynchronously and other methods called in the SDK may
  /// wait upon this. If an initial configuration has been provided previously and this one is different then an error is thrown.
  ///
  /// @param config is the configuration string
  /// @param comment is the comment used during initialization or null if not required
  /// @throws ApproovException if the provided configuration is not valid
  static Future<void> _initializeAsync(String config, String? comment) async {
    // protect the initialization in a critical section to avoid multiple
    // concurrent initializations
    await _initMutex.protect(() async {
      bool isRootIsolate = (RootIsolateToken.instance != null);
      String isolate = isRootIsolate ? "root" : "background";

      // 1. Handle empty configuration (bypass mode)
      if (config.isEmpty) {
        if (_isInitialized) {
          // subsequent initialization with empty config is ignored if we are active
          if (_isApproovEnabled) {
            Log.d("$TAG: $isolate initialization ignoring attempt with empty config after valid config");
            return;
          }
          Log.d("$TAG: $isolate initialization ignoring attempt with empty config (already in bypass mode)");
          return;
        }

        // first initialization with empty config -> bypass mode
        try {
          Map<String, dynamic> arguments = <String, dynamic>{
            "initialConfig": "",
            "updateConfig": "auto",
            "comment": comment,
          };
          await _invokeBgMethod('initialize', arguments);
        } catch (err) {
          throw ApproovException('$err');
        }

        _isInitialized = true;
        _isApproovEnabled = false;
        _initialConfig = config;
        _isRootIsolate = isRootIsolate;
        _serviceMutator = ApproovServiceMutator.DEFAULT; // Reset mutator
        Log.d("$TAG: $isolate initialization complete in bypass mode");
        return;
      }

      // 2. Handle non-empty configuration
      if (_isInitialized) {
        if (_isApproovEnabled) {
          // Already initialized and enabled. If config is different, forward it to native SDK (which throws).
          try {
            Map<String, dynamic> arguments = <String, dynamic>{
              "initialConfig": config,
              "updateConfig": "auto",
              "comment": comment,
            };
            await _invokeBgMethod('initialize', arguments);
          } catch (err) {
            throw ApproovException('$err');
          }
          _initialConfig = config;
          _isRootIsolate = isRootIsolate;
          _serviceMutator = ApproovServiceMutator.DEFAULT; // Reset mutator
          Log.d("$TAG: $isolate re-initialization complete");
        } else {
          // Upgrade from bypass mode to protected mode
          try {
            Map<String, dynamic> arguments = <String, dynamic>{
              "initialConfig": config,
              "updateConfig": "auto",
              "comment": comment,
            };
            await _invokeBgMethod('initialize', arguments);
            await _setUserProperty();

            if (isRootIsolate) {
              _fgChannel.setMethodCallHandler((call) async {
                switch (call.method) {
                  case "response":
                    _handleResponse(call.arguments);
                }
                return null;
              });
            }
          } catch (err) {
            throw ApproovException('$err');
          }

          _isApproovEnabled = true;
          _initialConfig = config;
          _isRootIsolate = isRootIsolate;
          _serviceMutator = ApproovServiceMutator.DEFAULT; // Reset mutator
          Log.d("$TAG: $isolate upgrade initialization complete");
        }
      } else {
        // First initialization with non-empty config
        try {
          Map<String, dynamic> arguments = <String, dynamic>{
            "initialConfig": config,
            "updateConfig": "auto",
            "comment": comment,
          };
          await _invokeBgMethod('initialize', arguments);
          await _setUserProperty();

          if (isRootIsolate) {
            _fgChannel.setMethodCallHandler((call) async {
              switch (call.method) {
                case "response":
                  _handleResponse(call.arguments);
              }
              return null;
            });
          }

          _isInitialized = true;
          _isApproovEnabled = true;
          _initialConfig = config;
          _isRootIsolate = isRootIsolate;
          _serviceMutator = ApproovServiceMutator.DEFAULT; // Reset mutator
          Log.d("$TAG: $isolate initialization complete");
        } catch (err, stack) {
          Log.e("$TAG: $isolate initialization exception $err: $stack");
          throw ApproovException('$err');
        }
      }
    });
  }

  /// Sets a flag indicating if the token fetch status is used as the value of the token header when no token is
  /// available. When the token fetch fails and the service mutator lets the request proceed, the token header is
  /// sent with an empty token after any prefix by default. With this flag the status name, such as "NO_NETWORK" or
  /// "REJECTED", is sent instead. It also lets the default mutator proceed on a network failure.
  ///
  /// @param shouldUse is true to enable status fallback, false to disable
  static void setUseApproovStatusIfNoToken(bool shouldUse) {
    Log.d("$TAG: setUseApproovStatusIfNoToken $shouldUse");
    _useApproovStatusIfNoToken = shouldUse;
  }

  /// Gets whether status fallback in the configured token header is enabled.
  ///
  /// @return true if status fallback is enabled, otherwise false
  static bool getUseApproovStatusIfNoToken() {
    return _useApproovStatusIfNoToken;
  }

  /// Sets service-layer logging level.
  ///
  /// This controls all logging emitted by this package. The default is [ApproovLogLevel.WARNING]. Set
  /// [ApproovLogLevel.DEBUG] when collecting diagnostics, which also logs the loggable token of each request.
  /// Note that the logging of the Approov SDK itself is not affected.
  ///
  /// @param level is the desired service-layer logging level
  static void setLoggingLevel(ApproovLogLevel level) {
    _approovLoggingLevel = level;
    Log.d("$TAG: logging level set to ${level.name}");
  }

  /// Gets the currently configured service-layer logging level.
  ///
  /// @return current service-layer logging level
  static ApproovLogLevel getLoggingLevel() {
    return _approovLoggingLevel;
  }

  /// Sets a development key indicating that the app is a development version and it should
  /// pass attestation even if the app is not registered or it is running on an emulator. The
  /// development key value can be rotated at any point in the account if a version of the app
  /// containing the development key is accidentally released. This is primarily
  /// used for situations where the app package must be modified or resigned in
  /// some way as part of the testing process.
  ///
  /// @param devKey is the development key to be used
  /// @throws ApproovException if there was a problem
  static Future<void> setDevKey(String devKey) async {
    Log.d("$TAG: setDevKey");
    await _requireInitialized();
    if (!_isApproovEnabled) {
      throw ApproovException("setDevKey: Approov is not enabled");
    }
    final Map<String, dynamic> arguments = <String, dynamic>{
      "devKey": devKey,
    };
    try {
      await _invokeFgMethod('setDevKey', arguments);
    } catch (err) {
      throw ApproovException('$err');
    }
  }

  /// Sets the header that the Approov token is added on, as well as an optional prefix String (such as
  /// "Bearer "). By default the token is provided on "Approov-Token" with no prefix. Note that if no token
  /// could be obtained and the service mutator lets the request proceed, then the header is sent with an empty
  /// token after the prefix, or with the token fetch status if setUseApproovStatusIfNoToken is enabled.
  ///
  /// @param header is the header to place the Approov token on
  /// @param prefix is any prefix String for the Approov token header, or null for none
  static void setTokenHeader(String header, String? prefix) {
    Log.d("$TAG: setTokenHeader $header, $prefix");
    _approovTokenHeader = header;
    _approovTokenPrefix = prefix ?? APPROOV_TOKEN_PREFIX;
  }

  /// Gets the header that is used to add the Approov token.
  ///
  /// @return the header used for the Approov token
  static String getTokenHeader() {
    return _approovTokenHeader;
  }

  /// Gets the prefix that is added before the Approov token in the header.
  ///
  /// @return the prefix added before the Approov token
  static String getTokenPrefix() {
    return _approovTokenPrefix;
  }

  /// Sets the header that any Approov TraceID value provided by the SDK is added on. By default the TraceID is
  /// provided on "Approov-TraceID" if one is available.
  ///
  /// @param header is the header to carry the Approov TraceID, or null to disable the header
  static void setTraceIDHeader(String? header) {
    Log.d("$TAG: setTraceIDHeader $header");
    _approovTraceIDHeader = header;
  }

  /// Gets the header that is used to add the Approov TraceID.
  ///
  /// @return the header used for the Approov TraceID, or null if disabled
  static String? getTraceIDHeader() {
    return _approovTraceIDHeader;
  }

  /// Sets the header that the Approov token is added on, as well as an optional prefix String.
  ///
  /// @param header is the header to place the Approov token on
  /// @param prefix is any prefix String for the Approov token header
  @Deprecated('Use setTokenHeader')
  static void setApproovHeader(String header, String prefix) {
    setTokenHeader(header, prefix);
  }

  /// Sets the header that receives any Approov TraceID value provided by the SDK.
  ///
  /// @param header is the header to carry the Approov TraceID, or null to disable
  @Deprecated('Use setTraceIDHeader')
  static void setApproovTraceIDHeader(String? header) {
    setTraceIDHeader(header);
  }

  /// Gets the header used to carry the Approov TraceID, or null if disabled.
  ///
  /// @return the header used for the Approov TraceID, or null if disabled
  @Deprecated('Use getTraceIDHeader')
  static String? getApproovTraceIDHeader() {
    return getTraceIDHeader();
  }

  /// Gets the header that is used to add the Approov token.
  ///
  /// @return the header used for the Approov token
  @Deprecated('Use getTokenHeader')
  static String getApproovTokenHeader() {
    return getTokenHeader();
  }

  /// Gets the prefix that is added before the Approov token in the header.
  ///
  /// @return the prefix added before the Approov token
  @Deprecated('Use getTokenPrefix')
  static String getApproovTokenPrefix() {
    return getTokenPrefix();
  }

  /// Determines if the ApproovService is enabled, which is true once any initialize has succeeded, including bypass
  /// mode with an empty config. Before that, requests are sent without Approov processing.
  ///
  /// @return true if the service has been enabled by a successful initialize, false otherwise
  static bool isApproovServiceEnabled() {
    return _isInitialized;
  }

  /// Determines if Approov protection is enabled, which is true once the Approov SDK has been initialized by a
  /// successful initialize with a non-empty config. It is false before initialization and in bypass mode, where
  /// requests are sent without Approov processing.
  ///
  /// @return true if the Approov SDK is initialized and requests are protected, false otherwise
  static bool isApproovProtectionEnabled() {
    return _isApproovEnabled;
  }

  /// Returns whether the Approov service has been initialized, bypass mode included. This is the same as
  /// isApproovServiceEnabled().
  static bool isInitialized() {
    return _isInitialized;
  }

  /// Returns whether Approov protection is enabled. This is the same as isApproovProtectionEnabled().
  static bool isApproovEnabled() {
    return _isApproovEnabled;
  }

  /// Enables automatic message signing for outgoing requests. The Approov SDK provides the signing key after a
  /// successful attestation and the resulting signature is attached to each request carrying a valid Approov
  /// token via the standard `Signature` and `Signature-Input` headers as defined by the HTTP Message Signatures
  /// specification. Provide a [defaultFactory] to control which components are included in the canonical
  /// representation, or optionally override the configuration for specific hosts via [hostFactories].
  static void enableMessageSigning({
    SignatureParametersFactory? defaultFactory,
    Map<String, SignatureParametersFactory>? hostFactories,
  }) {
    final effectiveDefaultFactory =
        defaultFactory ?? SignatureParametersFactory.generateDefaultFactory();
    if (hostFactories != null) {
      for (final entry in hostFactories.entries) {
        if (entry.key.isEmpty) {
          throw ArgumentError('Each host key must be a non-empty string');
        }
      }
    }
    final messageSigning = ApproovMessageSigning()
      ..setDefaultFactory(effectiveDefaultFactory);
    hostFactories?.forEach(messageSigning.putHostFactory);
    _messageSigning = messageSigning;
    Log.d("$TAG: enableMessageSigning configured");
  }

  /// Disables automatic Approov message signing for subsequent requests.
  static void disableMessageSigning() {
    if (_messageSigning != null) Log.d("$TAG: disableMessageSigning");
    _messageSigning = null;
  }

  @visibleForTesting
  static ApproovMessageSigning? messageSigningForTesting() => _messageSigning;

  /// Sets a binding header that must be present on all requests using the Approov service. A
  /// header should be chosen whose value is unchanging for most requests (such as an
  /// Authorization header). A hash of the header value is included in the issued Approov tokens
  /// to bind them to the value. This may then be verified by the backend API integration. This
  /// method should typically only be called once.
  ///
  /// @param header is the header to use for Approov token binding
  /// @throws ArgumentError if the header is already used for secure string substitution
  static void setBindingHeader(String header) {
    Log.d("$TAG: setBindingHeader $header");
    if (_findSubstitutionHeaderKey(header) != null) {
      throw ArgumentError("Header $header cannot be used for both token binding and secure string substitution");
    }
    _bindingHeader = header;
  }

  /// Sets the service mutator callbacks that customize Approov behavior.
  ///
  /// Passing null restores [ApproovServiceMutator.DEFAULT].
  ///
  /// @param mutator is the mutator implementation, or null to reset to default
  static void setServiceMutator(ApproovServiceMutator? mutator) {
    _serviceMutator = mutator ?? ApproovServiceMutator.DEFAULT;
    Log.d(
        "$TAG: Applied ApproovServiceMutator: ${_serviceMutator.runtimeType}");
  }

  /// Gets the currently configured service mutator.
  ///
  /// @return the active mutator implementation
  static ApproovServiceMutator getServiceMutator() {
    return _serviceMutator;
  }

  /// Adds the name of a header which should be subject to secure strings substitution. This
  /// means that if the header is present then the value will be used as a key to look up a
  /// secure string value which will be substituted into the header value instead. This allows
  /// easy migration to the use of secure strings. Note that this should be done on initialization
  /// rather than for every request as it will require a new OkHttpClient to be built. A required
  /// prefix may be specified to deal with cases such as the use of "Bearer " prefixed before values
  /// in an authorization header.
  ///
  /// @param header is the header to be marked for substitution
  /// @param requiredPrefix is any required prefix to the value being substituted or null if not required
  /// @throws ArgumentError if the header is already used for token binding
  static void addSubstitutionHeader(String header, String? requiredPrefix) {
    Log.d("$TAG: addSubstitutionHeader $header");
    final bindingHeader = _bindingHeader;
    if ((bindingHeader != null) && (header.toLowerCase() == bindingHeader.toLowerCase())) {
      throw ArgumentError("Header $header cannot be used for both token binding and secure string substitution");
    }

    // header names are case-insensitive so remove any equivalent entry first, keeping the casing of the latest call
    final existingKey = _findSubstitutionHeaderKey(header);
    if (existingKey != null) _substitutionHeaders.remove(existingKey);
    _substitutionHeaders[header] = requiredPrefix ?? "";
  }

  /// Removes a header previously added using addSubstitutionHeader.
  ///
  /// @param header is the header to be removed for substitution
  static void removeSubstitutionHeader(String header) {
    Log.d("$TAG: removeSubstitutionHeader $header");
    final existingKey = _findSubstitutionHeaderKey(header);
    if (existingKey != null) _substitutionHeaders.remove(existingKey);
  }

  /// Finds the stored substitution header key matching a header name without regard to case.
  ///
  /// @param header is the header name to find
  /// @return the stored key, or null if there is none
  static String? _findSubstitutionHeaderKey(String header) {
    final wanted = header.toLowerCase();
    for (final key in _substitutionHeaders.keys) {
      if (key.toLowerCase() == wanted) return key;
    }
    return null;
  }

  /// Adds a query parameter key for automatic secure string substitution.
  ///
  /// When this key is present in an outgoing URL, the existing value is treated
  /// as a secure string key and replaced using [substituteQueryParam] before the
  /// request is opened.
  ///
  /// @param key is the query parameter key to register for substitution
  static void addSubstitutionQueryParam(String key) {
    Log.d("$TAG: addSubstitutionQueryParam $key");
    try {
      final pattern = RegExp("[\\?&]${RegExp.escape(key)}=([^&;]+)");
      _substitutionQueryParams[key] = pattern;
    } on FormatException catch (e) {
      Log.d("$TAG: addSubstitutionQueryParam $key: ${e.message}");
    }
  }

  /// Removes a query parameter key previously registered for substitution.
  ///
  /// @param key is the query parameter key to unregister
  static void removeSubstitutionQueryParam(String key) {
    Log.d("$TAG: removeSubstitutionQueryParam $key");
    _substitutionQueryParams.remove(key);
  }

  /// Adds an exclusion URL regular expression. If a URL for a request matches this regular expression
  /// then it will not be subject to any Approov protection. Note that this facility must be used with
  /// EXTREME CAUTION due to the impact of dynamic pinning. Pinning may be applied to all domains added
  /// using Approov, and updates to the pins are received when an Approov fetch is performed. If you
  /// exclude some URLs on domains that are protected with Approov, then these will be protected with
  /// Approov pins but without a path to update the pins until a URL is used that is not excluded. Thus
  /// you are responsible for ensuring that there is always a possibility of calling a non-excluded
  /// URL, or you should make an explicit call to fetchToken if there are persistent pinning failures.
  /// Conversely, use of those option may allow a connection to be established before any dynamic pins
  /// have been received via Approov, thus potentially opening the channel to a MitM.
  ///
  /// @param urlRegex is the regular expression that will be compared against URLs to exclude them
  static void addExclusionURLRegex(String urlRegex) {
    try {
      RegExp regExp = RegExp(urlRegex);
      _exclusionURLRegexs[urlRegex] = regExp;
      Log.d("$TAG: addExclusionURLRegex $urlRegex");
    } on FormatException catch (e) {
      Log.d("$TAG: addExclusionURLRegex $urlRegex: ${e.message}");
    }
  }

  /// Removes an exclusion URL regular expression previously added using addExclusionURLRegex.
  ///
  /// @param urlRegex is the regular expression that will be compared against URLs to exclude them
  static void removeExclusionURLRegex(String urlRegex) {
    Log.d("$TAG: removeExclusionURLRegex $urlRegex");
    _exclusionURLRegexs.remove(urlRegex);
  }

  /// Performs a precheck to determine if the app will pass attestation. This requires secure
  /// strings to be enabled for the account, although no strings need to be set up. This will
  /// likely require network access so may take some time to complete. It should always be called
  /// with await to allow capture of any ApproovException thrown, if the precheck fails or if there
  /// is some other problem. ApproovRejectionException is thrown if the app has failed Approov checks
  /// or ApproovNetworkException for networking issues where a user initiated retry of the operation
  /// should be allowed. An ApproovRejectionException may provide additional information about the
  /// cause of the rejection.
  ///
  /// @throws ApproovException if there was a problem
  static Future<void> precheck() async {
    // try and fetch a non-existent secure string in order to check for a rejection
    // setup a Completer for the transaction ID we are going to use
    await _requireInitialized();
    if (!_isApproovEnabled) {
      throw ApproovException("precheck: Approov is not enabled");
    }
    Completer<dynamic> completer = new Completer<dynamic>();
    String transactionID = ApproovService.transactionID.toString();
    ApproovService.transactionID++;
    _platformTransactions[transactionID] = completer;

    // setup the arguments for the fetch
    final Map<String, dynamic> arguments = <String, dynamic>{
      "transactionID": transactionID,
      "key": "precheck-dummy-key",
      "newDef": null,
      "performCallBack": _isRootIsolate ? "YES" : "NO",
    };

    // initiate the fetch at the platform layer
    try {
      await _invokeFgMethod('fetchSecureString', arguments);
    } catch (err) {
      throw ApproovException('$err');
    }

    // if we are running in a background isolate then we cannot receive callbacks
    // so we must wait on the result, but we do this in the background channel which
    // uses a background thread so that we don't block the main thread
    if (!_isRootIsolate) {
      final Map<String, dynamic> waitArgs = <String, dynamic>{
        "transactionID": transactionID,
      };
      final results = await _invokeBgMethod('waitForFetchValue', waitArgs);
      completer.complete(results);
      _platformTransactions.remove(transactionID);
    }

    // wait for the secure string fetch to complete
    ApproovTokenFetchResult fetchResult;
    try {
      Map fetchResultMap = await completer.future;
      fetchResult = ApproovTokenFetchResult.fromTokenFetchResultMap(
        fetchResultMap,
        useApproovStatusIfNoToken: _useApproovStatusIfNoToken,
      );
      _recordLastARC(fetchResult);
      String isolate = _isRootIsolate ? "root" : "background";
      Log.d("$TAG: $isolate precheck: ${fetchResult.tokenFetchStatus.name}");
    } catch (err) {
      throw ApproovException('$err');
    }

    await _callMutator("handlePrecheckResult", _serviceMutator,
        (mutator) => mutator.handlePrecheckResult(fetchResult));
  }

  /// Gets the device ID used by Approov to identify the particular device that the SDK is running on. Note that
  /// different Approov apps on the same device will return a different ID. Moreover, the ID may be changed by an
  /// uninstall and reinstall of the app.
  ///
  /// @return String representation of the device ID
  static Future<String> getDeviceID() async {
    await _requireInitialized();
    if (!_isApproovEnabled) {
      throw ApproovException("getDeviceID: Approov is not enabled");
    }
    try {
      String deviceID = await _invokeFgMethod('getDeviceID');
      Log.d("$TAG: getDeviceID: $deviceID");
      return deviceID;
    } catch (err) {
      throw ApproovException('$err');
    }
  }

  /// Gets the Attestation Response Code (ARC) from the most recent token, secure string or custom JWT fetch made by
  /// this layer, either for a request or by a direct method. It performs no fetch of its own, so it can be read after
  /// a rejected request to correlate with your backend API. An empty string is returned if no fetch has been made,
  /// if the last fetch carried no ARC or failed without a result, or if ARC is not enabled for the account.
  ///
  /// @return the ARC of the most recent fetch, or an empty string
  static Future<String> getLastARC() async {
    return _lastARC;
  }

  /// Records the ARC of a fetch result as the most recent one. A null result clears the previous value, as the ARC
  /// belongs to the last fetch.
  ///
  /// @param fetchResult is the fetch result, or null if the fetch failed without a result
  static void _recordLastARC(ApproovTokenFetchResult? fetchResult) {
    _lastARC = fetchResult?.arc ?? "";
  }

  /// Sets a hash of the given data value into any future Approov tokens obtained in the 'pay' claim. If the data values
  /// are transmitted to the API backend along with the Approov token then this allows the backend to check that the
  /// data value was indeed known to the app at the time of the token fetch and hasn't been spoofed. If the data is the
  /// same as any previous one set then the token does not need to be updated. Otherwise the next token fetch causes a
  /// new attestation to fetch a new token. Note that this should not be done frequently due to the additional latency on
  /// token fetching that will be caused. The hash appears in the 'pay' claim of the Approov token as a base64 encoded
  /// string of the SHA256 hash of the data. Note that the data is hashed locally and never sent to the Approov cloud service.
  ///
  /// @param data is the data whose SHA256 hash is to be included in future Approov tokens
  /// @throws ApproovException if there was a problem
  static Future<void> setDataHashInToken(String data) async {
    Log.d("$TAG: setDataHashInToken");
    await _requireInitialized();
    if (!_isApproovEnabled) {
      throw ApproovException("setDataHashInToken: Approov is not enabled");
    }
    final Map<String, dynamic> arguments = <String, dynamic>{
      "data": data,
    };
    try {
      await _invokeFgMethod('setDataHashInToken', arguments);
    } catch (err) {
      throw ApproovException('$err');
    }
  }

  /// Initiates a request to obtain an Approov token and other results. If an Approov token fetch has been completed
  /// previously and the tokens are unexpired then this may return the same one without a need to perform a network
  /// transaction. Note though that the caller should never cache the Approov token as it may become invalidated at any point.
  ///
  /// If a new Approov token is required then a more extensive app measurement is performed that involves communicating
  /// with the Approov cloud service. Thus this method may take up to several seconds to complete. Note that if the
  /// attestation is rejected by the Approov cloud service then a token is still returned, it just won't be signed
  /// with the correct signature so the failure is detected when any API, to which the token is presented, verifies it.
  ///
  /// All calls must provide the full request URL (including path) of the API to which the Approov token is going
  /// to be sent. Different API domains will have different Approov tokens associated with them so it is important that
  /// the Approov token is only sent to requests for that URL. If the domain has not been configured using the Approov
  /// CLI then an ApproovException is thrown. Note that there are various other reasons that an ApproovException might also
  /// be thrown. If the fetch fails due to a networking issue, and should be retried at some later point, then an
  /// ApproovNetworkException is thrown.
  ///
  /// @param url provides the full request URL (including path) for which a token is being fetched
  /// @return results of fetching a token
  /// @throws ApproovException if there was a problem
  static Future<String> fetchToken(String url) async {
    await _requireInitialized();
    if (!_isApproovEnabled) {
      throw ApproovException("fetchToken: Approov is not enabled");
    }
    // fetch the Approov token
    ApproovTokenFetchResult fetchResult = await _fetchApproovToken(url);
    String isolate = _isRootIsolate ? "root" : "background";
    Log.d("$TAG: $isolate fetchToken for ${loggableURL(url)}: ${fetchResult.loggableToken}");

    await _callMutator("handleFetchTokenResult", _serviceMutator,
        (mutator) => mutator.handleFetchTokenResult(fetchResult));
    return fetchResult.token;
  }

  /// Gets the signature for the given message. This uses an account specific message signing key that is
  /// transmitted to the SDK after a successful token fetch if the facility is enabled for the account and
  /// the token is received from the primary (rather than failover) Approov cloud. Note
  /// that if the attestation failed then the signing key provided is actually random so that the
  /// signature will be incorrect. An Approov token should always be included in the message
  /// being signed and sent alongside this signature to prevent replay attacks.
  ///
  /// Deprecated: use getAccountMessageSignature instead. The first call logs a deprecation warning.
  ///
  /// @param message is the message for which to get the signature
  /// @return base64 encoded signature of the message
  /// @throws ApproovException if there was a problem
  @Deprecated('Use getAccountMessageSignature')
  static Future<String> getMessageSignature(String message) async {
    if (!_messageSignatureDeprecationLogged) {
      _messageSignatureDeprecationLogged = true;
      Log.w("$TAG: getMessageSignature is deprecated: use getAccountMessageSignature");
    }
    Log.d("$TAG: getMessageSignature");
    await _requireInitialized();
    if (!_isApproovEnabled) {
      throw ApproovException("getMessageSignature: Approov is not enabled");
    }
    final Map<String, dynamic> arguments = <String, dynamic>{
      "message": message,
    };
    try {
      String messageSignature =
          await _invokeFgMethod('getMessageSignature', arguments);
      return messageSignature;
    } catch (err) {
      throw ApproovException('$err');
    }
  }

  /// Gets the signature for the given message using the account message signing key. This is a
  /// convenience alias for [getMessageSignature] that mirrors the native SDK naming and may provide
  /// clearer intent when working alongside install message signing.
  static Future<String> getAccountMessageSignature(String message) async {
    Log.d("$TAG: getAccountMessageSignature");
    await _requireInitialized();
    if (!_isApproovEnabled) {
      throw ApproovException("getAccountMessageSignature: Approov is not enabled");
    }
    final Map<String, dynamic> arguments = <String, dynamic>{
      "message": message,
    };
    try {
      return await _invokeFgMethod('getAccountMessageSignature', arguments);
    } on MissingPluginException {
      return await getMessageSignature(message);
    } catch (err) {
      throw ApproovException('$err');
    }
  }

  /// Gets the install message signature for the given message. This uses the install message signing key, an
  /// ECDSA P-256 key held by the device for the app installation. The signature is the raw 64 byte r||s value that
  /// ecdsa-p256-sha256 requires, base64 encoded.
  ///
  /// @param message is the message for which to get the signature
  /// @return base64 encoded raw r||s signature of the message
  /// @throws ApproovException if there was a problem, including a signature that is not canonical ASN.1 DER
  static Future<String> getInstallMessageSignature(String message) async {
    Log.d("$TAG: getInstallMessageSignature");
    await _requireInitialized();
    if (!_isApproovEnabled) {
      throw ApproovException("getInstallMessageSignature: Approov is not enabled");
    }
    String? signature;
    try {
      signature = await _fgChannel.invokeMethod<String>('getInstallMessageSignature', {"message": message});
    } catch (err) {
      throw ApproovException("getInstallMessageSignature: $err");
    }
    if ((signature == null) || signature.isEmpty) {
      throw ApproovException("getInstallMessageSignature: no signature");
    }

    // convert the ASN.1 DER signature from the SDK to the raw r||s form
    Uint8List? raw;
    try {
      raw = es256DerToRaw(base64Decode(signature));
    } catch (err) {
      throw ApproovException("getInstallMessageSignature: not base64: $err");
    }
    if (raw == null) {
      throw ApproovException("getInstallMessageSignature: not an ASN.1 DER ES256 signature");
    }
    return base64Encode(raw);
  }

  /// Sets an install attributes token to be sent to the server and associated with this particular app
  /// installation for future Approov token fetches. The token must be signed, within its expiry time and bound to
  /// the correct device ID for it to be accepted by the server. Calling this method ensures that the next call to
  /// fetch an Approov token will not use a cached version, so that this information can be transmitted to the server.
  ///
  /// @param attrs is the signed JWT holding the new install attributes
  /// @throws ApproovException if the attrs parameter is invalid, or if Approov protection is not enabled
  static Future<void> setInstallAttributes(String attrs) async {
    Log.d("$TAG: setInstallAttributes");
    await _requireInitialized();
    if (!_isApproovEnabled) {
      throw ApproovException("setInstallAttributes: Approov is not enabled");
    }
    final Map<String, dynamic> arguments = <String, dynamic>{
      "attrs": attrs,
    };
    try {
      await _invokeFgMethod('setInstallAttrsInToken', arguments);
    } catch (err) {
      throw ApproovException('setInstallAttributes: $err');
    }
  }

  /// Gets the current time in milliseconds since the epoch, adjusted to the Approov servers' clock. Before the
  /// first attestation it is the device clock. Use it for timestamps of your own that your backend compares with
  /// its clock. Before initialization, in bypass mode or if the server time is not available, it is the device
  /// clock. This never throws.
  ///
  /// @return the current time in milliseconds since the epoch
  // true once a fall back to the device clock in getServerAdjustedCurrentTimeMS has been logged as a warning
  static bool _serverTimeFallbackLogged = false;

  static Future<int> getServerAdjustedCurrentTimeMS() async {
    // the device clock is used without a native call unless Approov protection is enabled
    final futureInitialization = _futureInitialization;
    if (futureInitialization == null) return DateTime.now().millisecondsSinceEpoch;
    try {
      await futureInitialization;
    } catch (_) {
      // a failed initialization leaves the state of any earlier successful one unchanged
    }
    if (!_isApproovEnabled) return DateTime.now().millisecondsSinceEpoch;

    // any SDK failure or a time that is not positive falls back to the device clock. The channel is called
    // directly, as each signed request calls this and a failure is logged as a warning once only.
    String reason;
    try {
      final time = await _fgChannel.invokeMethod<dynamic>('getServerAdjustedCurrentTimeMS');
      if ((time is int) && (time > 0)) return time;
      reason = "no server time";
    } catch (err) {
      reason = "$err";
    }
    final message = "$TAG: getServerAdjustedCurrentTimeMS: $reason, using the device clock";
    if (_serverTimeFallbackLogged) {
      Log.d(message);
    } else {
      _serverTimeFallbackLogged = true;
      Log.w(message);
    }
    return DateTime.now().millisecondsSinceEpoch;
  }

  /// Fetches a secure string with the given key. If newDef is not null then a
  /// secure string for the particular app instance may be defined. In this case the
  /// new value is returned as the secure string. Use of an empty string for newDef removes
  /// the string entry. Note that this call may require network transaction and thus may take some
  /// time. You should always call with await. If the attestation fails for any reason then an
  /// ApproovException is thrown. This will be ApproovRejectionException if the app has failed
  /// Approov checks or ApproovNetworkException for networking issues where a user initiated retry
  /// of the operation should be allowed. Note that the returned string should NEVER be cached by
  /// your app, you should call this function when it is needed.
  ///
  /// @param key is the secure string key to be looked up
  /// @param newDef is any new definition for the secure string, or null for lookup only
  /// @return secure string (should not be cached by your app) or null if it was not defined
  /// @throws ApproovException if there was a problem
  static Future<String?> fetchSecureString(String key, String? newDef) async {
    // ensure the SDK is initialized
    await _requireInitialized();
    if (!_isApproovEnabled) {
      throw ApproovException("fetchSecureString: Approov is not enabled");
    }

    // determine the type of operation as the values themselves cannot be logged
    String type = "lookup";
    if (newDef != null) type = "definition";

    // setup a Completer for the transaction ID we are going to use
    Completer<dynamic> completer = new Completer<dynamic>();
    String transactionID = ApproovService.transactionID.toString();
    ApproovService.transactionID++;
    _platformTransactions[transactionID] = completer;

    // setup the arguments for the fetch
    final Map<String, dynamic> arguments = <String, dynamic>{
      "transactionID": transactionID,
      "key": key,
      "newDef": newDef,
      "performCallBack": _isRootIsolate ? "YES" : "NO",
    };

    // start the secure string fetch in the platform layer
    try {
      await _invokeFgMethod('fetchSecureString', arguments);
    } catch (err) {
      throw ApproovException('$err');
    }

    // if we are running in a background isolate then we cannot receive callbacks
    // so we must wait on the result, but we do this in the background channel which
    // uses a background thread so that we don't block the main thread
    if (!_isRootIsolate) {
      final Map<String, dynamic> waitArgs = <String, dynamic>{
        "transactionID": transactionID,
      };
      final results = await _invokeBgMethod('waitForFetchValue', waitArgs);
      completer.complete(results);
      _platformTransactions.remove(transactionID);
    }

    // wait for the secure string fetch to complete
    ApproovTokenFetchResult fetchResult;
    try {
      Map fetchResultMap = await completer.future;
      fetchResult = ApproovTokenFetchResult.fromTokenFetchResultMap(
        fetchResultMap,
        useApproovStatusIfNoToken: _useApproovStatusIfNoToken,
      );
      _recordLastARC(fetchResult);
      String isolate = _isRootIsolate ? "root" : "background";
      Log.d(
          "$TAG: $isolate fetchSecureString $type: $key, ${fetchResult.tokenFetchStatus.name}");
    } catch (err) {
      throw ApproovException('$err');
    }

    await _callMutator("handleFetchSecureStringResult", _serviceMutator,
        (mutator) => mutator.handleFetchSecureStringResult(fetchResult, type, key));
    return fetchResult.secureString;
  }

  /// Fetches a custom JWT with the given payload. Note that this call will require network
  /// transaction and thus will take some time. It should always be called with await.
  /// If the attestation fails for any reason then an ApproovException is thrown. This will be
  /// ApproovRejectionException if the app has failed Approov checks or ApproovNetworkException
  /// for networking issues where a user initiated retry of the operation should be allowed.
  ///
  /// @param payload is the marshaled JSON object for the claims to be included
  /// @return custom JWT string
  /// @throws ApproovException if there was a problem
  static Future<String> fetchCustomJWT(String payload) async {
    // wait on any pending initialization
    await _requireInitialized();
    if (!_isApproovEnabled) {
      throw ApproovException("fetchCustomJWT: Approov is not enabled");
    }

    // start the custom JWT creation in the platform layer
    // setup a Completer for the transaction ID we are going to use
    Completer<dynamic> completer = new Completer<dynamic>();
    String transactionID = ApproovService.transactionID.toString();
    ApproovService.transactionID++;
    _platformTransactions[transactionID] = completer;

    // setup the arguments for the fetch
    final Map<String, dynamic> arguments = <String, dynamic>{
      "transactionID": transactionID,
      "payload": payload,
      "performCallBack": _isRootIsolate ? "YES" : "NO",
    };

    // start the custom JWT creation in the platform layer
    try {
      await _invokeFgMethod('fetchCustomJWT', arguments);
    } catch (err) {
      throw ApproovException('$err');
    }

    // if we are running in a background isolate then we cannot receive callbacks
    // so we must wait on the result, but we do this in the background channel which
    // uses a background thread so that we don't block the main thread
    if (!_isRootIsolate) {
      final Map<String, dynamic> waitArgs = <String, dynamic>{
        "transactionID": transactionID,
      };
      final results = await _invokeBgMethod('waitForFetchValue', waitArgs);
      completer.complete(results);
      _platformTransactions.remove(transactionID);
    }

    // wait until the custom JWT creation is completed
    ApproovTokenFetchResult fetchResult;
    try {
      Map fetchResultMap = await completer.future;
      fetchResult = ApproovTokenFetchResult.fromTokenFetchResultMap(
        fetchResultMap,
        useApproovStatusIfNoToken: _useApproovStatusIfNoToken,
      );
      _recordLastARC(fetchResult);
      String isolate = _isRootIsolate ? "root" : "background";
      Log.d(
          "$TAG: $isolate fetchCustomJWT: ${fetchResult.tokenFetchStatus.name}");
    } catch (err) {
      throw ApproovException('$err');
    }

    await _callMutator("handleFetchCustomJWTResult", _serviceMutator,
        (mutator) => mutator.handleFetchCustomJWTResult(fetchResult));

    // provide the custom JWT
    return fetchResult.token;
  }

  /// Fetches the current configuration for the SDK. Normally this method returns the latest configuration that is
  /// available and is cached in the SDK. Thus the method will return quickly. However, if this method is called when
  /// there has been no prior call to fetch an Approov token then a network request to the Approov cloud service will be
  /// made to obtain any latest configuration update. The maximum timeout period is set to be quite short but the caller
  /// must be aware that this delay may occur. This also updates the current configuration epoch which is stored at
  /// the platform layer and used to determine if the configuration has changed across isolates.
  ///
  /// @return String representation of the configuration
  /// @throws ApproovException if there was a problem
  static Future<String> _fetchConfig() async {
    await _requireInitialized();
    try {
      String config = await _invokeFgMethod('fetchConfig');
      _configEpoch = await _invokeFgMethod('getConfigEpoch');
      return config;
    } catch (err) {
      throw ApproovException('$err');
    }
  }

  /// Fetches the pins from the current configuration of the SDK. This is returned as a map from URL domain (hostname
  /// only) to the possible pins for that domain. If there is no map entry for a domain then that indicates that the
  /// connection is not specifically pinned, or managed trust roots should be used if they are present (keyed from the
  /// "*" domain). The type of pin requested determines the data in each of the pins. This is typically the base64 encoding
  /// of the hash of some aspect of the certificate. A connection is considered to be valid if any certificate in the chain
  /// presented is one with the same hash as one in the array of hashes.
  ///
  /// @param pinType is the type of pinning information that is required
  /// @return Map from domain to the list of strings providing the pins
  /// @throws ApproovException if there was a problem
  static Future<Map> getPins(String pinType) async {
    await _requireInitialized();
    final Map<String, dynamic> arguments = <String, dynamic>{
      "pinType": pinType,
    };
    try {
      Map pins = await _invokeBgMethod('getPins', arguments);
      return pins;
    } catch (err) {
      throw ApproovException('$err');
    }
  }

  /// Internal method for fetching an Approov token from the SDK.
  ///
  /// @param url provides the full request URL (including path) for which a token is being fetched
  /// @return results of fetching a token
  /// @throws ApproovException if there was a problem
  static Future<ApproovTokenFetchResult> _fetchApproovToken(String url) async {
    await _requireInitialized();
    try {
      // setup a Completer for the transaction ID we are going to use
      Completer<dynamic> completer = new Completer<dynamic>();
      String transactionID = ApproovService.transactionID.toString();
      ApproovService.transactionID++;
      _platformTransactions[transactionID] = completer;

      // create the arguments for the transaction
      final Map<String, dynamic> arguments = <String, dynamic>{
        "transactionID": transactionID,
        "url": url,
        "performCallBack": _isRootIsolate ? "YES" : "NO",
      };

      // start the Approov token fetching process
      await _invokeFgMethod('fetchApproovToken', arguments);

      // if we are running in a background isolate then we cannot receive callbacks
      // so we must wait on the result, but we do this in the background channel which
      // uses a background thread so that we don't block the main thread
      if (!_isRootIsolate) {
        final Map<String, dynamic> waitArgs = <String, dynamic>{
          "transactionID": transactionID,
        };
        final results = await _invokeBgMethod('waitForFetchValue', waitArgs);
        completer.complete(results);
        _platformTransactions.remove(transactionID);
      }

      // wait for the transaction to complete
      final results = await completer.future;
      _configEpoch = results['ConfigEpoch'];
      ApproovTokenFetchResult tokenFetchResult =
          ApproovTokenFetchResult.fromTokenFetchResultMap(
        results,
        requestURL: url,
        useApproovStatusIfNoToken: _useApproovStatusIfNoToken,
      );
      _recordLastARC(tokenFetchResult);
      return tokenFetchResult;
    } catch (err) {
      _recordLastARC(null);
      throw ApproovException('$err');
    }
  }

  /// Substitutes the given query parameter in the Uri. If no substitution is made then the
  /// original Uri is returned, otherwise a new one is constructed with the revised query
  /// parameter value. Since this modifies the Uri itself this must be done before making the
  /// request. If it is not currently possible to fetch secure strings token due to
  /// networking issues then ApproovNetworkException is thrown and a user initiated retry of the
  /// operation should be allowed. ApproovRejectionException may be thrown if the attestation
  /// fails and secure strings cannot be obtained. Other ApproovExecptions represent a more
  /// permanent error condition.
  ///
  /// @param uri is the Uri being analyzed for substitution
  /// @param queryParameter is the parameter to be potentially substituted
  /// @return Uri passed in, or modified with a new Uri if required
  /// @throws ApproovException if it is not possible to obtain secure strings for substitution
  static Future<Uri> substituteQueryParam(
      Uri uri, String queryParameter) async {
    await _requireInitialized();
    String? queryValue = uri.queryParameters[queryParameter];
    if (queryValue != null) {
      // check if the URL matches one of the exclusion regexs and just return the provided Uri if so
      String url = uri.toString();
      if (_isExcludedUrl(url)) return uri;

      // setup a Completer for the transaction ID we are going to use
      Completer<dynamic> completer = new Completer<dynamic>();
      String transactionID = ApproovService.transactionID.toString();
      ApproovService.transactionID++;
      _platformTransactions[transactionID] = completer;

      // we have found an occurrence of the query parameter to be replaced so we look up the existing
      // value as a key for a secure string
      final Map<String, dynamic> arguments = <String, dynamic>{
        "transactionID": transactionID,
        "key": queryValue,
        "newDef": null,
        "performCallBack": _isRootIsolate ? "YES" : "NO",
      };

      // initiate the secure string fetch in the platform layer
      try {
        await _invokeFgMethod('fetchSecureString', arguments);
      } catch (err) {
        throw ApproovException('$err');
      }

      // if we are running in a background isolate then we cannot receive callbacks
      // so we must wait on the result, but we do this in the background channel which
      // uses a background thread so that we don't block the main thread
      if (!_isRootIsolate) {
        final Map<String, dynamic> waitArgs = <String, dynamic>{
          "transactionID": transactionID,
        };
        final results = await _invokeBgMethod('waitForFetchValue', waitArgs);
        completer.complete(results);
        _platformTransactions.remove(transactionID);
      }

      // wait for the secure string fetch to complete
      ApproovTokenFetchResult fetchResult;
      try {
        Map fetchResultMap = await completer.future;
        fetchResult = ApproovTokenFetchResult.fromTokenFetchResultMap(
          fetchResultMap,
          requestURL: url,
          useApproovStatusIfNoToken: _useApproovStatusIfNoToken,
        );
        _recordLastARC(fetchResult);
        String isolate = _isRootIsolate ? "root" : "background";
        Log.d(
            "$TAG: $isolate substituting query parameter $queryParameter: ${fetchResult.tokenFetchStatus.name}");
      } catch (err) {
        throw ApproovException('$err');
      }

      final shouldSubstitute = await _callMutator(
          "handleInterceptorQueryParamSubstitutionResult",
          _serviceMutator,
          (mutator) => mutator.handleInterceptorQueryParamSubstitutionResult(
              fetchResult, queryParameter));
      if (shouldSubstitute &&
          fetchResult.tokenFetchStatus == ApproovTokenFetchStatus.SUCCESS &&
          fetchResult.secureString != null) {
        // perform a query substitution
        Map<String, String> updatedParams =
            Map<String, String>.from(uri.queryParameters);
        updatedParams[queryParameter] = fetchResult.secureString!;
        return uri.replace(queryParameters: updatedParams);
      }
    }
    return uri;
  }

  /// Prepares the mutator and pinning decisions for a request before it is opened. Before initialization and in
  /// bypass mode the request is not processed and not pinned.
  ///
  /// @param method is the HTTP request method
  /// @param uri is the request URI
  /// @param headers are the request headers
  /// @param requestMutator is the mutator that processed the first hop of the request, or null for the current one
  /// @return preparation payload with the processing decisions
  /// @throws ApproovException if a mutator hook fails
  static Future<_ApproovRequestPreparation> _prepareRequestForApproov(
      String method, Uri uri, Map<String, List<String>> headers, ApproovServiceMutator? requestMutator) async {
    if (!await _isProtectionReady()) {
      return _ApproovRequestPreparation(
        uri: uri,
        shouldProcessApproov: false,
        shouldApplyPinning: false,
        requestMutations: ApproovRequestMutations(),
        mutator: requestMutator,
      );
    }

    // the mutator in force now governs every hop of the request
    final mutator = requestMutator ?? _serviceMutator;
    final snapshot = _requestSnapshotFromUri(method, uri, headers);
    final shouldProcessApproov = await _callMutator("handleInterceptorShouldProcessRequest", mutator,
        (mutator) => mutator.handleInterceptorShouldProcessRequest(snapshot));
    final shouldApplyPinning = await _callMutator("handlePinningShouldProcessRequest", mutator,
        (mutator) => mutator.handlePinningShouldProcessRequest(snapshot));
    return _ApproovRequestPreparation(
      uri: uri,
      shouldProcessApproov: shouldProcessApproov,
      shouldApplyPinning: shouldApplyPinning,
      requestMutations: ApproovRequestMutations(),
      mutator: mutator,
    );
  }

  /// Determines if a host is an Approov API domain, that is a key of the SDK public-key-sha256 pin set other than
  /// the "*" managed trust roots key, compared without regard to case and ignoring one trailing dot. A pin set the
  /// SDK fails to provide lists no host.
  ///
  /// @param host is the request host
  /// @return true if the host is a key of the pin set, false otherwise
  static Future<bool> _isApproovApiHost(String host) async {
    Map pins;
    try {
      pins = await getPins("public-key-sha256");
    } catch (err) {
      Log.e("$TAG: getPins failed: $err");
      return false;
    }
    final wanted = _normalizeHost(host);
    for (final domain in pins.keys) {
      if ((domain is String) && (domain != "*") && (_normalizeHost(domain) == wanted)) return true;
    }
    return false;
  }

  /// Normalizes a host as the pins are looked up, in lowercase with one trailing dot removed.
  ///
  /// @param host is the host to normalize
  /// @return the normalized host
  static String _normalizeHost(String host) {
    final lower = host.toLowerCase();
    return lower.endsWith(".") ? lower.substring(0, lower.length - 1) : lower;
  }

  /// Determines if a header value can be carried, which allows horizontal tab and printable ASCII only.
  ///
  /// @param value is the header value
  /// @return true if the value can be set, false otherwise
  static bool _isSafeHeaderValue(String value) {
    for (final c in value.codeUnits) {
      if ((c != 0x09) && ((c < 0x20) || (c > 0x7e))) return false;
    }
    return true;
  }

  /// Gets the value written in place of a placeholder whose secure string fetch failed while the request continues,
  /// which is the status name. SUCCESS has none, as it substitutes the secure string, and UNKNOWN_KEY has none
  /// either, as the value is not a secure string key and is left as the app wrote it.
  ///
  /// @param fetchResult is the secure string fetch result
  /// @return the status to write in place of the placeholder, or null for SUCCESS and UNKNOWN_KEY
  static String? _failureStatusValue(ApproovTokenFetchResult fetchResult) {
    final status = fetchResult.tokenFetchStatus;
    if ((status == ApproovTokenFetchStatus.SUCCESS) || (status == ApproovTokenFetchStatus.UNKNOWN_KEY)) return null;
    return status.name;
  }

  /// Fetches the token for a request, bound to the value of the token binding header if the request carries it.
  /// The SDK holds one binding value, so setting the value and fetching the token are done under a lock, as
  /// otherwise two requests binding different values could each get a token bound to the value of the other.
  ///
  /// @param request is the request that may carry the binding header
  /// @param url is the URL to fetch the token for
  /// @return the fetch result
  /// @throws ApproovException if the SDK fails
  static Future<ApproovTokenFetchResult> _bindAndFetchToken(HttpClientRequest request, String url) async {
    final bindingHeader = _bindingHeader;
    final bindingValue = (bindingHeader != null) ? request.headers.value(bindingHeader) : null;
    if (bindingValue == null) return _fetchApproovToken(url);
    return _bindingMutex.protect(() async {
      try {
        await _invokeFgMethod('setDataHashInToken', <String, dynamic>{"data": bindingValue});
      } catch (err) {
        throw ApproovException('setDataHashInToken: $err');
      }
      return _fetchApproovToken(url);
    });
  }

  /// Fetches a secure string for request processing, waiting for the result.
  ///
  /// @param key is the secure string key
  /// @param url is the request URL, for the result
  /// @return the fetch result
  /// @throws ApproovException if the SDK fails
  static Future<ApproovTokenFetchResult> _fetchSecureStringForRequest(String key, String url) async {
    // setup a Completer for the transaction ID we are going to use
    Completer<dynamic> completer = new Completer<dynamic>();
    String transactionID = ApproovService.transactionID.toString();
    ApproovService.transactionID++;
    _platformTransactions[transactionID] = completer;

    // setup the arguments to perform a request to get the secure string for the key
    final Map<String, dynamic> arguments = <String, dynamic>{
      "transactionID": transactionID,
      "key": key,
      "newDef": null,
      "performCallBack": _isRootIsolate ? "YES" : "NO",
    };
    try {
      // initiate the secure string fetch in the platform layer
      await _invokeFgMethod('fetchSecureString', arguments);

      // if we are running in a background isolate then we cannot receive callbacks so we must wait on the result,
      // but we do this in the background channel which uses a background thread so that we don't block the main
      // thread
      if (!_isRootIsolate) {
        final Map<String, dynamic> waitArgs = <String, dynamic>{
          "transactionID": transactionID,
        };
        final results = await _invokeBgMethod('waitForFetchValue', waitArgs);
        completer.complete(results);
        _platformTransactions.remove(transactionID);
      }

      // wait for the secure string fetch to complete
      Map fetchResultMap = await completer.future;
      final fetchResult = ApproovTokenFetchResult.fromTokenFetchResultMap(
        fetchResultMap,
        requestURL: url,
        useApproovStatusIfNoToken: _useApproovStatusIfNoToken,
      );
      _recordLastARC(fetchResult);
      return fetchResult;
    } catch (err) {
      _platformTransactions.remove(transactionID);
      _recordLastARC(null);
      throw ApproovException('$err');
    }
  }

  /// Logs a placeholder left in place, as a warning for a configuration problem or at debug level otherwise.
  ///
  /// @param warn is true to log a warning
  /// @param message is the message to log
  static void _logPlaceholderLeft(bool warn, String message) {
    if (warn) {
      Log.w("$TAG: $message");
    } else {
      Log.d("$TAG: $message");
    }
  }

  /// Substitutes secure strings into the values of the query parameters registered for substitution. Every
  /// occurrence of a parameter is looked up as its own key and only its value changes, so the rest of the query is
  /// kept exactly as it is. A failed fetch writes the status name in place of the value, except for UNKNOWN_KEY
  /// which leaves the value.
  ///
  /// @param uri is the request URI
  /// @param mutator is the mutator making the substitution decisions
  /// @param noSecureStrings is the reason the request may not receive secure strings, or null if it may
  /// @param warn is true if a placeholder left for that reason is logged as a warning
  /// @param requestMutations records the substituted query parameters
  /// @return the URI with the substitutions made
  /// @throws ApproovException if the SDK or a mutator hook fails
  static Future<Uri> _substituteQueryParams(Uri uri, ApproovServiceMutator mutator, String? noSecureStrings,
      bool warn, ApproovRequestMutations requestMutations) async {
    if (!uri.hasQuery || _substitutionQueryParams.isEmpty) return uri;
    final requestUrl = uri.toString();

    // the patterns start with "?" or "&" so the search runs over the query with a leading "?"
    var query = "?${uri.query}";
    final queryKeys = <String>[];
    for (final entry in Map<String, RegExp>.from(_substitutionQueryParams).entries) {
      final queryKey = entry.key;
      final pattern = entry.value;
      var from = 0;
      while (true) {
        final match = pattern.allMatches(query, from).firstOrNull;
        if (match == null) break;
        if (noSecureStrings != null) {
          _logPlaceholderLeft(warn,
              "Secure string not substituted in query parameter $queryKey: $noSecureStrings, placeholder left");
          break;
        }

        // we have found an occurrence of the query parameter to be replaced so we look up the existing value as a
        // key for a secure string
        final rawValue = match.group(1)!;
        final start = match.end - rawValue.length;
        String key;
        try {
          key = Uri.decodeQueryComponent(rawValue);
        } catch (_) {
          key = rawValue;
        }
        final fetchResult = await _fetchSecureStringForRequest(key, requestUrl);
        Log.d("$TAG: substituting query parameter $queryKey: ${fetchResult.tokenFetchStatus.name}");
        final substitute = await _callMutator("handleInterceptorQueryParamSubstitutionResult", mutator,
            (mutator) => mutator.handleInterceptorQueryParamSubstitutionResult(fetchResult, queryKey));
        final secureString = fetchResult.secureString;
        final failureStatus = _failureStatusValue(fetchResult);
        String? replacement;
        if (substitute && (secureString != null)) {
          replacement = Uri.encodeComponent(secureString);
          if (!queryKeys.contains(queryKey)) queryKeys.add(queryKey);
        } else if (failureStatus != null) {
          Log.d("$TAG: secure string not substituted in query parameter $queryKey: status $failureStatus sent in its place");
          replacement = failureStatus;
        } else {
          Log.d("$TAG: secure string not substituted in query parameter $queryKey: placeholder left");
        }
        if (replacement == null) {
          from = match.end;
        } else {
          query = query.replaceRange(start, match.end, replacement);
          from = start + replacement.length;
        }
      }
    }
    if (query.substring(1) == uri.query) return uri;
    if (queryKeys.isNotEmpty) requestMutations.setSubstitutionQueryParamResults(requestUrl, queryKeys);
    return uri.replace(query: query.substring(1));
  }

  /// Adds Approov protection to a request, as its token fetch status allows: on a token-protected API (SUCCESS) the
  /// token and trace headers, the secure strings and any message signature; on a secrets-only API (UNPROTECTED_URL)
  /// the secure strings only; and on a failure status that the service mutator lets proceed, the token header with
  /// an empty token or the status and any trace header. A failure for a host that is not an Approov API domain sends
  /// the request untouched. Secure strings are only substituted over https.
  ///
  /// @param request is the HttpClientRequest to which Approov is being added
  /// @param pendingBodyBytes holds any buffered body bytes available before the request is sent, or null for streaming
  /// @param shouldProcessApproov is true if the request is to be processed
  /// @param requestMutations records the changes made to the request
  /// @param mutator is the mutator making the decisions, or null for the current one
  /// @param replaceUri sets a new URI on the request, or null if its query is not the app's own and must be kept
  /// @throws ApproovException if the request is to be aborted
  static Future<void> _updateRequest(HttpClientRequest request, Uint8List? pendingBodyBytes,
      {required bool shouldProcessApproov,
      required ApproovRequestMutations requestMutations,
      ApproovServiceMutator? mutator,
      void Function(Uri uri)? replaceUri}) async {
    if (!shouldProcessApproov) return;
    await _requireInitialized();
    final decisions = mutator ?? _serviceMutator;

    // request an Approov token for the request URL the app wrote, bound to any token binding header value
    final stopWatch = Stopwatch()..start();
    final Uri requestUri = request.uri;
    final String host = requestUri.host;
    final String requestUrl = requestUri.toString();
    final fetchResult = await _bindAndFetchToken(request, requestUrl);

    // provide information about the obtained token or error (note "approov token -check" can be used to check the
    // validity of the token), only at debug level as the loggable token carries the device ID
    String isolate = _isRootIsolate ? "root" : "background";
    Log.d("$TAG: $isolate updateRequest for ${loggableURL(requestUrl)}: ${fetchResult.loggableToken}, "
        "${stopWatch.elapsedMilliseconds}ms");

    // if there was a configuration change we fetch a new configuration, which will update the configuration epoch
    // across all isolates and cause pinning caches to be cleared since the pins may have changed
    if (fetchResult.isConfigChanged) {
      await _fetchConfig();
      Log.d("$TAG: $isolate updateRequest, dynamic configuration update");
    }

    // the token fetch status decides the channel: SUCCESS is a token-protected API, UNPROTECTED_URL a secrets-only
    // API, UNKNOWN_URL a host not added to Approov and every other status a failure
    final status = fetchResult.tokenFetchStatus;
    final tokenProtected = (status == ApproovTokenFetchStatus.SUCCESS);
    final secretsOnly = (status == ApproovTokenFetchStatus.UNPROTECTED_URL);
    final failure = !tokenProtected && !secretsOnly && (status != ApproovTokenFetchStatus.UNKNOWN_URL);
    if (failure && !await _isApproovApiHost(host)) {
      // a host that is not an Approov API domain is sent untouched, but the hook is still called so that an app's
      // own mutator may abort the request, while the standard decisions never do
      final decision = await _callMutatorIgnoringStandard("handleInterceptorFetchTokenResult", decisions,
          (mutator) => mutator.handleInterceptorFetchTokenResult(fetchResult, requestUrl));
      if (decision == null) {
        Log.d("$TAG: handleInterceptorFetchTokenResult: abort ignored for $host, not an Approov API domain");
      }
      Log.d("$TAG: Approov token fetch for $host: ${status.name}, not an Approov API domain, proceeding untouched");
      return;
    }
    final proceedWithHeaders = await _callMutator("handleInterceptorFetchTokenResult", decisions,
        (mutator) => mutator.handleInterceptorFetchTokenResult(fetchResult, requestUrl));
    if (status == ApproovTokenFetchStatus.UNKNOWN_URL) {
      // a host not added to Approov has nothing added or substituted, whatever the mutator decided
      return;
    }
    if (failure && !proceedWithHeaders) {
      Log.d("$TAG: Approov token fetch for $host: ${status.name}, proceeding with no Approov header");
      return;
    }

    // add the token and trace headers on any request the mutator lets proceed with them, where after a failed fetch
    // the token header holds an empty token or the status, and none on a secrets-only request
    if (proceedWithHeaders && !secretsOnly) {
      final tokenHeader = _approovTokenHeader;
      final tokenPrefix = _approovTokenPrefix;
      final token = (fetchResult.token.isEmpty && fetchResult.useApproovStatusIfNoToken)
          ? status.name
          : fetchResult.token;
      request.headers.set(tokenHeader, tokenPrefix + token, preserveHeaderCase: true);
      requestMutations.setTokenHeaderKey(tokenHeader);
      if (failure) Log.d("$TAG: Approov token fetch for $host: ${status.name}, proceeding with the token header");

      // the trace header is sent whenever the SDK provides a value, even an empty one
      final traceIDHeader = _approovTraceIDHeader;
      if ((traceIDHeader != null) && fetchResult.hasTraceID) {
        request.headers.set(traceIDHeader, fetchResult.traceID, preserveHeaderCase: true);
        requestMutations.setTraceIDHeaderKey(traceIDHeader);
      }
    }

    // a secure string is only substituted on a token-protected or secrets-only API over https
    String? noSecureStrings;
    if (requestUri.scheme != "https") {
      noSecureStrings = "request is not https";
    } else if (!tokenProtected && !secretsOnly) {
      noSecureStrings = "token fetch status ${status.name}";
    }
    final warn = (requestUri.scheme != "https") || (status == ApproovTokenFetchStatus.BAD_URL);

    // we now deal with any header substitutions, which may require further fetches but these should be using cached
    // results; a failed fetch puts its status in place of the placeholder
    for (final entry in Map<String, String>.from(_substitutionHeaders).entries) {
      String header = entry.key;
      String prefix = entry.value;
      String? value = request.headers.value(header);
      if ((value == null) || !value.startsWith(prefix) || (value.length <= prefix.length)) continue;
      if (noSecureStrings != null) {
        _logPlaceholderLeft(warn, "Secure string not substituted in header $header: $noSecureStrings, placeholder left");
        continue;
      }
      final secureStringFetchResult = await _fetchSecureStringForRequest(value.substring(prefix.length), requestUrl);
      Log.d("$TAG: $isolate updateRequest substituting header $header: "
          "${secureStringFetchResult.tokenFetchStatus.name}");
      final substitute = await _callMutator("handleInterceptorHeaderSubstitutionResult", decisions,
          (mutator) => mutator.handleInterceptorHeaderSubstitutionResult(secureStringFetchResult, header));
      final secureString = secureStringFetchResult.secureString;
      final failureStatus = _failureStatusValue(secureStringFetchResult);
      if (substitute && (secureString != null)) {
        if (_isSafeHeaderValue(secureString)) {
          request.headers.set(header, prefix + secureString, preserveHeaderCase: true);
          requestMutations.addSubstitutionHeaderKey(header);
        } else {
          // a value a header cannot carry leaves the placeholder and is never logged
          Log.w("$TAG: Secure string not substituted in header $header: invalid character in value, placeholder left");
        }
      } else if (failureStatus != null) {
        Log.d("$TAG: secure string not substituted in header $header: status $failureStatus sent in its place");
        request.headers.set(header, prefix + failureStatus, preserveHeaderCase: true);
      } else {
        Log.d("$TAG: secure string not substituted in header $header: placeholder left");
      }
    }

    // we now deal with any query parameter substitutions, except for a redirect target whose query is the server's
    if (replaceUri != null) {
      final substitutedUri =
          await _substituteQueryParams(requestUri, decisions, noSecureStrings, warn, requestMutations);
      if (!identical(substitutedUri, requestUri)) replaceUri(substitutedUri);
    }

    // the mutator's processed request hook is called first, so that the signature covers any change it makes
    await _callMutator("handleInterceptorProcessedRequest", decisions,
        (mutator) => mutator.handleInterceptorProcessedRequest(request, requestMutations));

    // the request is then signed if it carries a valid token, by a signer installed as the mutator or otherwise by
    // any set with enableMessageSigning; a token header that holds an empty token or a status is not signed, as
    // both signatures depend on the token
    final signing = (decisions is ApproovDefaultMessageSigning) ? decisions._signing : _messageSigning;
    if ((signing != null) && (requestMutations.tokenHeaderKey != null)) {
      if (tokenProtected && fetchResult.token.isNotEmpty) {
        await _signRequest(request, pendingBodyBytes, requestMutations, signing);
      } else {
        Log.d("$TAG: Message signing: token fetch for $host: ${status.name} with no token, not signed");
      }
    }
  }

  /// Signs a request that carries a valid Approov token with the signatures configured for its host. Only a
  /// required body digest that cannot be made and an unsupported signature algorithm fail the request. Any other
  /// failure is logged and the request is sent unsigned, without any header that signing adds.
  ///
  /// @param request is the request as Approov and the service mutator left it
  /// @param pendingBodyBytes holds the body bytes to be sent, or null if they are not available
  /// @param changes is the protection applied to the request
  /// @param signing is the factories to sign with
  /// @throws ApproovException if a required body digest cannot be made or a signature algorithm is unsupported,
  /// with the RequiredBodyDigestException or UnsupportedSignatureAlgorithmException as its error
  static Future<void> _signRequest(HttpClientRequest request, Uint8List? pendingBodyBytes,
      ApproovRequestMutations changes, ApproovMessageSigning signing) async {
    try {
      await _signOrFail(request, pendingBodyBytes, changes, signing);
    } on RequiredBodyDigestException catch (err) {
      throw ApproovException(err.message, error: err);
    } on UnsupportedSignatureAlgorithmException catch (err) {
      throw ApproovException(err.message, error: err);
    } catch (err) {
      Log.e("$TAG: Message signing: failed to add the signatures, proceeding unsigned: $err");
    }
  }

  /// Signs a request as _signRequest does, throwing any failure. The headers that signing adds are staged and only
  /// set on the request once at least one signature is produced.
  ///
  /// @param request is the request to sign
  /// @param pendingBodyBytes holds the body bytes to be sent, or null if they are not available
  /// @param changes is the protection applied to the request
  /// @param signing is the factories to sign with
  /// @throws RequiredBodyDigestException if a body digest configured as required cannot be made
  /// @throws UnsupportedSignatureAlgorithmException if a signature algorithm is unsupported
  static Future<void> _signOrFail(HttpClientRequest request, Uint8List? pendingBodyBytes,
      ApproovRequestMutations changes, ApproovMessageSigning signing) async {
    final uri = request.uri;
    final factory = signing.factoryFor(uri);
    if (factory == null) {
      Log.d("$TAG: Message signing: no factory for ${uri.host}, not signed");
      return;
    }

    // the header changes signing makes are replayed on the request only when it is signed
    final staged = <void Function()>[];
    final context = ApproovSigningContext(
      requestMethod: request.method,
      uri: uri,
      headers: _snapshotHeaders(request.headers),
      bodyBytes: pendingBodyBytes,
      tokenHeaderName: changes.tokenHeaderKey,
      traceIDHeaderName: changes.traceIDHeaderKey,
      signatureTimeMs: await getServerAdjustedCurrentTimeMS(),
      onSetHeader: (name, value) => staged.add(() => request.headers.set(name, value, preserveHeaderCase: true)),
      onAddHeader: (name, value) => staged.add(() => request.headers.add(name, value, preserveHeaderCase: true)),
    );
    final params = factory.build(context);

    // a single algorithm set on the parameters gives one signature, otherwise the factory gives the algorithms, and
    // each must be supported before anything is signed
    final algs = signing.algsFor(uri, params);
    final sigIds = algs.map(ApproovMessageSigning.signatureIdForAlg).toList();

    // make a signature per algorithm over the same covered components, each with its own signature base since the
    // base includes the algorithm; WARNING never log a signature base as it contains the Approov token
    final entries = <ApproovSignatureEntry>[];
    final missing = <String, String>{};
    for (var i = 0; i < algs.length; i++) {
      final algParams = SignatureParameters.copy(params)..setAlg(algs[i]);
      final signatureBase = SignatureBaseBuilder(algParams, context).createSignatureBase();
      final signature = (sigIds[i] == ApproovMessageSigning.sigIdInstall)
          ? await _installSignature(signatureBase, missing)
          : await _accountSignature(signatureBase, missing);
      if (signature == null) continue;
      entries.add(ApproovSignatureEntry(sigIds[i], algParams, signature,
          signatureBase: params.debugMode ? signatureBase : null));
    }

    // log any signature that could not be produced, once at a visible level and then at debug level
    for (final line in ApproovMissingSignatureLog.linesFor(missing, signed: entries.isNotEmpty)) {
      switch (line.level) {
        case ApproovMissingSignatureLogLevel.error:
          Log.e("$TAG: ${line.message}");
        case ApproovMissingSignatureLogLevel.warning:
          Log.w("$TAG: ${line.message}");
        case ApproovMissingSignatureLogLevel.debug:
          Log.d("$TAG: ${line.message}");
      }
    }
    if (entries.isEmpty) return;

    // build the headers before anything is set, so that a failure leaves the request as it was
    final headers = ApproovSignatureHeaders.build(entries);
    for (final apply in staged) {
      apply();
    }
    request.headers.set("Signature", headers.signature, preserveHeaderCase: true);
    request.headers.set("Signature-Input", headers.signatureInput, preserveHeaderCase: true);
    final signatureBaseDigest = headers.signatureBaseDigest;
    if (signatureBaseDigest != null) {
      request.headers.set("Signature-Base-Digest", signatureBaseDigest, preserveHeaderCase: true);
    }
  }

  /// Gets the install message signature over a signature base, as the raw 64 byte r||s value that
  /// ecdsa-p256-sha256 requires.
  ///
  /// @param message is the signature base
  /// @param missing receives the reason if the signature is not available
  /// @return the signature bytes, or null if not available
  static Future<Uint8List?> _installSignature(String message, Map<String, String> missing) async {
    final sigId = ApproovMessageSigning.sigIdInstall;
    String? signature;
    try {
      signature = await _fgChannel.invokeMethod<String>('getInstallMessageSignature', {"message": message});
    } catch (err) {
      missing[sigId] = "unavailable: $err";
      return null;
    }
    if ((signature == null) || signature.isEmpty) {
      missing[sigId] = "unavailable";
      return null;
    }
    Uint8List der;
    try {
      der = base64Decode(signature);
    } catch (err) {
      missing[sigId] = "not base64: $err";
      return null;
    }

    // decode the signature from ASN.1 DER format, where only the canonical encoding is accepted
    final raw = es256DerToRaw(der);
    if (raw == null) missing[sigId] = "not ASN.1 DER ES256";
    return raw;
  }

  /// Gets the account message signature over a signature base, which may not be available as the account key is only
  /// delivered on a successful attestation.
  ///
  /// @param message is the signature base
  /// @param missing receives the reason if the signature is not available
  /// @return the signature bytes, or null if not available
  static Future<Uint8List?> _accountSignature(String message, Map<String, String> missing) async {
    final sigId = ApproovMessageSigning.sigIdAccount;
    String? signature;
    try {
      signature = await _fgChannel.invokeMethod<String>('getAccountMessageSignature', {"message": message});
    } catch (err) {
      missing[sigId] = "unavailable: $err";
      return null;
    }
    if ((signature == null) || signature.isEmpty) {
      missing[sigId] = "unavailable";
      return null;
    }
    try {
      return base64Decode(signature);
    } catch (err) {
      missing[sigId] = "not base64: $err";
      return null;
    }
  }

  /// Retrieves the certificates in the chain for the specified URL. These may be cached based on the host
  /// used in the URL (since the certificates are host rather than URL specific). If the certificates are
  /// not cached then they are obtained at the platform level and we cache them so subsequent requests don't
  /// require another probe.
  ///
  /// @param url for where to retrieve the certificates with a GET request
  /// @return a list of certificates (each as a Uint8list) for the host specified in the URL or null if an error occurred
  static Future<List<Uint8List>?> _fetchHostCertificates(Uri url) async {
    final cacheKey = _hostCertificatesKey(url);
    List<Uint8List>? hostCertificates = _hostCertificates[cacheKey];
    if (hostCertificates == null) {
      // certificates are not cached so we need to fetch them
      await _requireInitialized();
      String isolate = _isRootIsolate ? "root" : "background";
      Log.d("$TAG: $isolate fetching host certificates for ${loggableURL(url.toString())}");
      try {
        // setup a Completer for the transaction ID we are going to use
        Completer<dynamic> completer = new Completer<dynamic>();
        String transactionID = ApproovService.transactionID.toString();
        ApproovService.transactionID++;
        _platformTransactions[transactionID] = completer;

        // determine the channel to be used depending on if it is the root or
        // a background isolate
        MethodChannel channel = _isRootIsolate ? _fgChannel : _bgChannel;
        String channelName = _isRootIsolate ? "fg" : "bg";

        // create the arguments for the transaction
        final Map<String, dynamic> arguments = <String, dynamic>{
          "transactionID": transactionID,
          "url": url.toString(),
          "performCallBack": _isRootIsolate ? "YES" : "NO",
        };

        // start the certificate fetching process
        await _invokeMethodChannel(
            channel, channelName, 'fetchHostCertificates', arguments);

        // if we are running in a background isolate then we cannot receive callbacks
        // so we must wait on the result, but we do this in the background channel which
        // uses a background thread so that we don't block the main thread
        if (!_isRootIsolate) {
          final Map<String, dynamic> waitArgs = <String, dynamic>{
            "transactionID": transactionID,
          };
          final results = await _invokeMethodChannel(
              channel, channelName, 'waitForHostCertificates', waitArgs);
          completer.complete(results);
          _platformTransactions.remove(transactionID);
        }

        // wait on the transaction to complete and process the results
        final results = await completer.future;
        if (results is Map<Object?, Object?>) {
          if (results.containsKey("Certificates")) {
            // certificate were fetched so we cache them
            List fetchedHostCertificates =
                results["Certificates"] as List<dynamic>;
            hostCertificates = [];
            for (final cert in fetchedHostCertificates) {
              hostCertificates.add(cert as Uint8List);
            }
            _hostCertificates[cacheKey] = hostCertificates;
            Log.d(
                "$TAG: $isolate fetchHostCertificates ${url.host} obtained ${hostCertificates.length} certificates");
          } else if (results.containsKey("Error")) {
            // there was a specific error fetching the certificates
            String error = results["Error"] as String;
            Log.d("$TAG: $isolate fetchHostCertificates ${url.host}: $error");
            return null;
          } else {
            // there was an unknown error fetching the certificates
            Log.d("$TAG: $isolate fetchHostCertificates ${url.host} error");
            return null;
          }
        } else {
          // there was an unknown return format fetching the certificates
          Log.d(
              "$TAG: $isolate fetchHostCertificates ${url.host} bad response");
          return null;
        }
      } catch (err) {
        throw ApproovException('$err');
      }
    }
    return hostCertificates;
  }

  /// Removes the certificates for the specified host from the cache. This causes them to be retrieved over the
  /// network the next time _fetchHostCertificates() is called.
  ///
  /// @param host is the host for which to remove the certificates (e.g. "www.example.com")
  static Future<void> _removeCertificates(String host) async {
    final prefix = "${_normalizeHost(host)}:";
    _hostCertificates.removeWhere((key, _) => key.startsWith(prefix));
  }

  /// Gets the key of the host certificates cache for a URL, which is the normalized host and the port.
  ///
  /// @param url is the URL
  /// @return the cache key
  static String _hostCertificatesKey(Uri url) {
    return "${_normalizeHost(url.host)}:${url.port}";
  }

  /// Computes the SHA256 digest of the Subject Public Key Info (SPKI) of an ASN1.DER encoded certificate.
  ///
  /// @param certificate for which to compute the SPKI digest
  /// @return the SHA256 digest of the certificate's SPKI
  static Digest _spkiSha256Digest(Uint8List certificate) {
    ASN1Parser asn1Parser = ASN1Parser(certificate);
    ASN1Sequence signedCert = asn1Parser.nextObject() as ASN1Sequence;
    ASN1Sequence cert = signedCert.elements[0] as ASN1Sequence;
    ASN1Sequence spki = cert.elements[6] as ASN1Sequence;
    Digest spkiDigest = sha256.convert(spki.encodedBytes);
    return spkiDigest;
  }

  /// Gets all certificates of a host that match the Approov pins for that host. A match is determined by comparing
  /// the certificate's SPKI's SHA256 digest with the Approov pins. We firstly get the certificate chain for the
  /// host (which may have been previously cached) and then we restrict it to those corresponding to pinned
  /// certificates).
  ///
  /// @param host is the hostname being pinned
  /// @param approovPins is the set of pins for the host as configured in Approov
  /// @param hostCerts are the certificates obtained for the host
  /// @return a list of host certificates that match the Approov pins
  static Future<List<Uint8List>> _hostPinCertificates(
      String host, Set<String> approovPins, List<Uint8List> hostCerts) async {
    String info = "certificate chain for $host: ";
    bool isFirst = true;
    List<Uint8List> hostPinCerts = [];
    for (final cert in hostCerts) {
      Uint8List serverSpkiSha256Digest =
          Uint8List.fromList(_spkiSha256Digest(cert).bytes);
      if (!isFirst) info += ", ";
      isFirst = false;
      info += base64.encode(serverSpkiSha256Digest);
      for (final pin in approovPins) {
        if (ListEquality().equals(base64.decode(pin), serverSpkiSha256Digest)) {
          hostPinCerts.add(cert);
          info += " pinned";
        }
      }
    }
    Log.d("$TAG: $info");
    return hostPinCerts;
  }

  /// Create a security context that enforces pinning to host certificates whose SPKI SHA256 digest match an Approov
  /// pin. If no certificates match, the security context does not contain any host certificates and creating a TLS
  /// connection to the host will fail. These certificates that match a pin are set to the trusted certificates for the
  /// security context so that connections are restricted to ensure one of those certificates is present.
  ///
  /// @param host that is being pinned
  /// @param approovPins is the set of pins for the host as configured in Approov
  /// @param hostCerts are the fetech certificates for the host
  /// @return a security context that enforces pinning by using the host certificates that match the pins set in Approov
  static Future<SecurityContext> _pinnedSecurityContext(
    String host,
    Set<String> approovPins,
    List<Uint8List> hostCerts,
  ) async {
    // determine the list of X.509 ASN.1 DER host certificates that match any Approov pins for the host - if this
    // returns an empty list then nothing will be trusted
    List<Uint8List> pinCerts =
        await ApproovService._hostPinCertificates(host, approovPins, hostCerts);

    // add the certificates to create the security context of trusted certs
    SecurityContext securityContext = SecurityContext(withTrustedRoots: false);
    for (final pinCert in pinCerts) {
      String pemCertificate = PemCodec(PemLabel.certificate).encode(pinCert);
      Uint8List pemCertificatesBytes = AsciiEncoder().convert(pemCertificate);
      securityContext.setTrustedCertificatesBytes(pemCertificatesBytes);
    }
    String isolate = _isRootIsolate ? "root" : "background";
    Log.d(
        "$TAG: $isolate pinned security context with ${pinCerts.length} trusted certs, from ${approovPins.length} possible pins");
    return securityContext;
  }

  /// Current dynamic configuration epoch used by transport caches.
  static int get currentConfigEpoch => _configEpoch;

  /// Invalidates cached host certificates for transport pinning.
  ///
  /// @param host is the host whose pinning state should be refreshed
  static void invalidatePinningForHost(String host) {
    _removeCertificates(host);
  }

  /// Prepares an arbitrary transport request with Approov mutation semantics.
  ///
  /// This is the Dio/HTTP2 equivalent of the private HttpClient request path: it runs mutator gates, token
  /// injection, header and query parameter substitution, message signing, and processed-request callbacks. Every
  /// hook is called on the mutator of the request, or the current one for a first hop. The query of a redirect hop
  /// is the server's and is never substituted. Before initialization and in bypass mode the request is returned
  /// without Approov protection.
  ///
  /// @param request is the request to prepare
  /// @return the prepared request
  /// @throws ApproovException if the request is to be aborted
  static Future<ApproovPreparedRequest> prepareTransportRequest(
    ApproovTransportRequest request,
  ) async {
    // an empty query is dropped as the dio adapters do not send its "?", so that the URI signed is the one sent
    final uri = _withoutEmptyQuery(request.uri);
    final preparation = await _prepareRequestForApproov(
        request.method, uri, request.headers, request.mutator);
    final mutableRequest = _ApproovTransportRequestAdapter(
      method: request.method,
      uri: preparation.uri,
      headers: request.headers,
    );

    await _updateRequest(
      mutableRequest,
      request.bodyBytes,
      shouldProcessApproov: preparation.shouldProcessApproov,
      requestMutations: preparation.requestMutations,
      mutator: preparation.mutator,
      replaceUri: (request.mutator == null) ? (uri) => mutableRequest.uri = uri : null,
    );

    return ApproovPreparedRequest(
      method: mutableRequest.method,
      uri: mutableRequest.uri,
      headers: mutableRequest.headers.toApproovHeaders(),
      bodyBytes: request.bodyBytes,
      bodyIsStreaming: request.bodyIsStreaming,
      shouldProcessApproov: preparation.shouldProcessApproov,
      shouldApplyPinning: preparation.shouldApplyPinning,
      mutations: preparation.requestMutations,
      mutator: preparation.mutator,
    );
  }

  /// Removes the "?" of an empty query from a URI, keeping any fragment.
  ///
  /// @param uri is the URI of the request
  /// @return the URI without an empty query
  static Uri _withoutEmptyQuery(Uri uri) {
    if (!uri.hasQuery || uri.query.isNotEmpty) return uri;
    final text = uri.removeFragment().toString();
    final withoutQuery = Uri.parse(text.substring(0, text.length - 1));
    return uri.hasFragment ? withoutQuery.replace(fragment: uri.fragment) : withoutQuery;
  }

  /// Prepares pinning state for a URI without creating an HttpClient delegate. Before initialization, in bypass
  /// mode and for a cleartext URI no pinning is applied. A host that has no pins is not probed for its certificates,
  /// so a probe failure only blocks a host that is pinned.
  ///
  /// @param uri is the URI to prepare the pinning for
  /// @return the pinning configuration
  /// @throws ApproovException if the SDK fails
  static Future<ApproovPinningConfig> preparePinningForUri(Uri uri) async {
    if (!await _isProtectionReady()) {
      return ApproovPinningConfig.bypassed(configEpoch: _configEpoch);
    }

    // there is no TLS handshake on a cleartext connection, so there is nothing to pin
    final isolate = _isRootIsolate ? "root" : "background";
    if (uri.scheme != "https") {
      Log.d("$TAG: $isolate Dio transport ready for ${uri.host}, cleartext is not pinned");
      return ApproovPinningConfig.bypassed(configEpoch: _configEpoch);
    }

    final stopWatch = Stopwatch()..start();
    var isExcluded = false;
    final urlString = uri.toString();
    for (final regExp in _exclusionURLRegexs.values) {
      if (regExp.hasMatch(urlString)) isExcluded = true;
    }

    var tokenFinishTime = 0;
    Map<dynamic, dynamic> allPins = {};
    if (isExcluded) {
      allPins = await getPins("public-key-sha256");
    } else {
      var fetchResult = await _fetchApproovToken(urlString);
      tokenFinishTime = stopWatch.elapsedMilliseconds;
      Log.d(
          "$TAG: $isolate pinning setup fetch token for ${uri.host}: ${fetchResult.tokenFetchStatus.name}, tokenFinish ${tokenFinishTime}ms");

      if (fetchResult.isConfigChanged) {
        await _fetchConfig();
        Log.d("$TAG: $isolate Dio pinning setup, dynamic configuration update");
      }

      allPins = await getPins("public-key-sha256");

      if ((fetchResult.tokenFetchStatus != ApproovTokenFetchStatus.SUCCESS) &&
          (fetchResult.tokenFetchStatus !=
              ApproovTokenFetchStatus.UNKNOWN_URL)) {
        fetchResult = await _fetchApproovToken(urlString);
        Log.d(
            "$TAG: $isolate pinning setup retry fetch token for ${uri.host}: ${fetchResult.tokenFetchStatus.name}");
        if (fetchResult.isForceApplyPins) {
          Log.d(
              "$TAG: $isolate force apply pins asserted so forcing no connection");
          return ApproovPinningConfig(
            configEpoch: _configEpoch,
            forceNoConnection: true,
          );
        }
      }
    }

    // the pins are looked up for the normalized host, so that neither a pin key nor a request spelled with a
    // different case or a trailing dot escapes the pins
    final host = _normalizeHost(uri.host);
    var pins = const <dynamic>[];
    for (final entry in allPins.entries) {
      final domain = entry.key;
      if ((domain is String) && (domain != "*") && (_normalizeHost(domain) == host) && (entry.value != null)) {
        pins = entry.value as List;
        if (pins.isEmpty && (allPins["*"] != null)) {
          pins = allPins["*"] as List;
        }
        break;
      }
    }

    if (pins.isEmpty) {
      Log.d(
          "$TAG: $isolate Dio transport ready for ${uri.host}, without pinning restriction");
      return ApproovPinningConfig(configEpoch: _configEpoch);
    }

    // the host is pinned so its certificates are needed, and a connection is forced to fail if they cannot be
    // obtained
    final hostCerts = await _fetchHostCertificates(uri);
    if (hostCerts == null) {
      Log.d("$TAG: $isolate cannot get certificates by probing ${uri.host}");
      return ApproovPinningConfig(
        configEpoch: _configEpoch,
        forceNoConnection: true,
      );
    }

    final approovPins = <String>{};
    for (final pin in pins) {
      approovPins.add(pin as String);
    }
    final securityContext =
        await _pinnedSecurityContext(uri.host, approovPins, hostCerts);
    Log.d(
        "$TAG: $isolate Dio transport ready for ${uri.host}, pinningFinish ${stopWatch.elapsedMilliseconds - tokenFinishTime}ms");
    return ApproovPinningConfig(
      configEpoch: _configEpoch,
      securityContext: securityContext,
    );
  }

  @visibleForTesting
  static void resetForTesting() {
    _serverTimeFallbackLogged = false;
    _isInitialized = false;
    _isApproovEnabled = false;
    _initialConfig = null;
    _futureInitialization = null;
    _isRootIsolate = false;
    _configEpoch = 0;
    _platformTransactions = Map<String, Completer<dynamic>>();
    _approovTokenHeader = APPROOV_HEADER;
    _approovTokenPrefix = APPROOV_TOKEN_PREFIX;
    _approovTraceIDHeader = APPROOV_TRACE_ID_HEADER;
    _serviceMutator = ApproovServiceMutator.DEFAULT;
    _useApproovStatusIfNoToken = false;
    _bindingHeader = null;
    _substitutionHeaders = {};
    _substitutionQueryParams = {};
    _exclusionURLRegexs = {};
    _messageSigning = null;
    ApproovMissingSignatureLog.resetForTesting();
    _messageSignatureDeprecationLogged = false;
    _notInitializedWarned = false;
    _lastARC = "";
    _hostCertificates = Map<String, List<Uint8List>?>();
    _approovLoggingLevel = ApproovLogLevel.WARNING;
  }
}

// ApproovDefaultMessageSigning is a service mutator that adds HTTP message signatures to the requests that carry a
// valid Approov token. Install it with ApproovService.setServiceMutator.
class ApproovDefaultMessageSigning extends ApproovServiceMutator {
  /// Constructs a message signing service mutator with no factory, so that nothing is signed until a default factory
  /// or a host factory is set. It makes the ApproovServiceMutator.CLOSE_FAILURE decisions.
  ApproovDefaultMessageSigning() : _decisions = null;

  // constructs a signer with no factory that makes the decisions of another mutator
  ApproovDefaultMessageSigning._withDecisions(ApproovServiceMutator decisions) : _decisions = decisions;

  /// Gets a new message signing service mutator that adds both the install and the account signature to every
  /// request carrying a valid Approov token, and makes the decisions of the given mutator, such as
  /// ApproovServiceMutator.CLOSE_FAILURE, ApproovServiceMutator.ALWAYS_PROCEED or your own. Every decision hook calls
  /// the hook of that mutator. The processed request hook of that mutator is called before the request is signed,
  /// so that the signature covers any change it makes. A request whose token header holds an empty token or a
  /// status, after a token fetch that did not give a token, is sent unsigned. A signature that cannot be produced is left out and the
  /// request goes ahead with the other one, or unsigned. Install it with ApproovService.setServiceMutator.
  ///
  /// @param decisions is the mutator whose decisions are to be made, or null for ApproovServiceMutator.CLOSE_FAILURE
  /// @return a new signer with the default factory set to sign with both signatures
  static ApproovDefaultMessageSigning combined([ApproovServiceMutator? decisions]) {
    return ApproovDefaultMessageSigning._withDecisions(decisions ?? ApproovServiceMutator.CLOSE_FAILURE)
        .setDefaultFactory(SignatureParametersFactory.generateCombinedFactory());
  }

  // the mutator whose decisions the signer makes, or null for the CLOSE_FAILURE decisions
  final ApproovServiceMutator? _decisions;

  // the factories used to sign requests, for the default and for individual hosts
  final ApproovMessageSigning _signing = ApproovMessageSigning();

  // gets the mutator whose decisions the signer makes
  ApproovServiceMutator get _decider => _decisions ?? ApproovServiceMutator.CLOSE_FAILURE;

  /// Gets the factories used to sign requests. This is for tests only.
  @visibleForTesting
  ApproovMessageSigning get messageSigningForTesting => _signing;

  /// Sets the factory used for every host without a factory of its own.
  ///
  /// @param factory is the factory to be used, or null to sign nothing for such hosts
  /// @return this signer
  ApproovDefaultMessageSigning setDefaultFactory(SignatureParametersFactory? factory) {
    _signing.setDefaultFactory(factory);
    return this;
  }

  /// Sets the factory used for requests to one host instead of the default factory.
  ///
  /// @param host is the host name, matched without regard to case and without any port
  /// @param factory is the factory for the host, or null to use the default factory again
  /// @return this signer
  ApproovDefaultMessageSigning putHostFactory(String host, SignatureParametersFactory? factory) {
    _signing.putHostFactory(host, factory);
    return this;
  }

  @override
  String toString() {
    final decisions = _decisions;
    if (decisions == null) return "ApproovDefaultMessageSigning";
    return "ApproovDefaultMessageSigning($decisions)";
  }

  @override
  FutureOr<void> handlePrecheckResult(ApproovTokenFetchResult approovResults) {
    return _decider.handlePrecheckResult(approovResults);
  }

  @override
  FutureOr<void> handleFetchTokenResult(ApproovTokenFetchResult approovResults) {
    return _decider.handleFetchTokenResult(approovResults);
  }

  @override
  FutureOr<void> handleFetchSecureStringResult(
      ApproovTokenFetchResult approovResults, String operation, String key) {
    return _decider.handleFetchSecureStringResult(approovResults, operation, key);
  }

  @override
  FutureOr<void> handleFetchCustomJWTResult(ApproovTokenFetchResult approovResults) {
    return _decider.handleFetchCustomJWTResult(approovResults);
  }

  @override
  FutureOr<bool> handleInterceptorShouldProcessRequest(ApproovRequestSnapshot request) {
    return _decider.handleInterceptorShouldProcessRequest(request);
  }

  @override
  FutureOr<bool> handleInterceptorFetchTokenResult(ApproovTokenFetchResult approovResults, String url) {
    return _decider.handleInterceptorFetchTokenResult(approovResults, url);
  }

  @override
  FutureOr<bool> handleInterceptorHeaderSubstitutionResult(ApproovTokenFetchResult approovResults, String header) {
    return _decider.handleInterceptorHeaderSubstitutionResult(approovResults, header);
  }

  @override
  FutureOr<bool> handleInterceptorQueryParamSubstitutionResult(
      ApproovTokenFetchResult approovResults, String queryKey) {
    return _decider.handleInterceptorQueryParamSubstitutionResult(approovResults, queryKey);
  }

  /// Calls the processed request hook of the mutator whose decisions the signer makes. The service layer signs the
  /// request after this hook returns, so that the signature covers any change that mutator makes.
  ///
  /// @param request is the processed request object
  /// @param changes describes all mutations applied during processing
  @override
  FutureOr<void> handleInterceptorProcessedRequest(dynamic request, ApproovRequestMutations changes) {
    return _decider.handleInterceptorProcessedRequest(request, changes);
  }

  @override
  FutureOr<bool> handlePinningShouldProcessRequest(ApproovRequestSnapshot request) {
    return _decider.handlePinningShouldProcessRequest(request);
  }
}

class _ApproovRequestPreparation {
  /// Creates a request-preparation payload for open/openUrl processing.
  ///
  /// @param uri is the URI to use when opening the request
  /// @param shouldProcessApproov indicates if request mutation should execute
  /// @param shouldApplyPinning indicates if pinning setup should execute
  /// @param requestMutations tracks pre-request mutations already applied
  _ApproovRequestPreparation({
    required this.uri,
    required this.shouldProcessApproov,
    required this.shouldApplyPinning,
    required this.requestMutations,
    required this.mutator,
  });

  /// Effective URI after any pre-open substitutions.
  final Uri uri;

  /// True when interceptor mutation should execute on the request.
  final bool shouldProcessApproov;

  /// True when pinning setup should be used for the request.
  final bool shouldApplyPinning;

  /// Mutation tracker passed into later processing callbacks.
  final ApproovRequestMutations requestMutations;

  /// Mutator making the decisions for the request, or null if it is not processed.
  final ApproovServiceMutator? mutator;
}

class _ApproovTransportRequestAdapter implements HttpClientRequest {
  _ApproovTransportRequestAdapter({
    required this.method,
    required this.uri,
    required Map<String, List<String>> headers,
  }) : headers = _ApproovTransportHeaders(headers);

  @override
  final String method;

  @override
  Uri uri;

  @override
  final _ApproovTransportHeaders headers;

  Encoding _encoding = utf8;

  @override
  Encoding get encoding => _encoding;

  @override
  set encoding(Encoding value) {
    _encoding = value;
  }

  @override
  Future<HttpClientResponse> get done =>
      Future<HttpClientResponse>.error(StateError('Transport request only'));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ApproovTransportHeaders implements HttpHeaders {
  _ApproovTransportHeaders(Map<String, List<String>> headers) {
    for (final entry in headers.entries) {
      set(entry.key, entry.value);
    }
  }

  final _headers = <String, _ApproovTransportHeaderValues>{};

  Map<String, List<String>> toApproovHeaders() {
    return {
      for (final entry in _headers.values)
        entry.name: List<String>.unmodifiable(entry.values)
    };
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    final key = name.toLowerCase();
    final values = _headers.putIfAbsent(
      key,
      () => _ApproovTransportHeaderValues(
        preserveHeaderCase ? name : key,
        <String>[],
      ),
    );
    values.values.addAll(_valueList(value));
  }

  @override
  void clear() {
    _headers.clear();
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    for (final entry in _headers.values) {
      action(entry.name, List<String>.unmodifiable(entry.values));
    }
  }

  @override
  void noFolding(String name) {}

  @override
  void remove(String name, Object value) {
    final key = name.toLowerCase();
    final values = _headers[key];
    if (values == null) return;
    for (final item in _valueList(value)) {
      values.values.remove(item);
    }
    if (values.values.isEmpty) _headers.remove(key);
  }

  @override
  void removeAll(String name) {
    _headers.remove(name.toLowerCase());
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _headers[name.toLowerCase()] = _ApproovTransportHeaderValues(
      preserveHeaderCase ? name : name.toLowerCase(),
      _valueList(value),
    );
  }

  @override
  String? value(String name) {
    final values = _headers[name.toLowerCase()]?.values;
    if (values == null || values.isEmpty) return null;
    return values.first;
  }

  @override
  List<String>? operator [](String name) {
    final values = _headers[name.toLowerCase()]?.values;
    if (values == null) return null;
    return List<String>.unmodifiable(values);
  }

  List<String> _valueList(Object value) {
    if (value is Iterable) {
      return value.map((item) => '$item').toList();
    }
    return ['$value'];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ApproovTransportHeaderValues {
  _ApproovTransportHeaderValues(this.name, this.values);

  final String name;
  final List<String> values;
}

/// Possible write operations that may need to be placed in the pending list
enum _WriteOpType {
  unknown,
  add,
  addError,
  write,
  writeAll,
  writeCharCode,
  writeln
}

/// Holds a pending write operation that must be delayed because issuing it immediately
/// would cause the headers to become immutable, but it is not possible to update the headers
/// because this can only be done in an async method that returns a Future to ensure that the
/// caller will wait for it to be completed.
class _PendingWriteOp {
  // state held for an individual pending write operation
  _WriteOpType type = _WriteOpType.unknown;
  List<int>? data;
  Object? error;
  StackTrace? stackTrace;
  Object? object;
  Iterable? objects;
  String? separator;
  int charCode = 0;

  void add(List<int> data) {
    this.type = _WriteOpType.add;
    this.data = data;
  }

  void addError(Object error, [StackTrace? stackTrace]) {
    this.type = _WriteOpType.addError;
    this.error = error;
    this.stackTrace = stackTrace;
  }

  void write(Object? object) {
    this.type = _WriteOpType.write;
    this.object = object;
  }

  void writeAll(Iterable objects, [String separator = ""]) {
    this.type = _WriteOpType.writeAll;
    this.objects = objects;
    this.separator = separator;
  }

  void writeCharCode(int charCode) {
    this.type = _WriteOpType.writeCharCode;
    this.charCode = charCode;
  }

  void writeln([Object? object = ""]) {
    this.type = _WriteOpType.writeln;
    this.object = object;
  }

  void performOperation(HttpClientRequest delegateRequest) {
    switch (type) {
      case _WriteOpType.add:
        delegateRequest.add(data!);
        break;
      case _WriteOpType.addError:
        delegateRequest.addError(error!, stackTrace);
        break;
      case _WriteOpType.write:
        delegateRequest.write(object);
        break;
      case _WriteOpType.writeAll:
        delegateRequest.writeAll(objects!, separator!);
        break;
      case _WriteOpType.writeCharCode:
        delegateRequest.writeCharCode(charCode);
        break;
      case _WriteOpType.writeln:
        delegateRequest.writeln(object);
        break;
      default:
        break;
    }
  }
}

/// Approov version of an HttpClientRequest, which delegates to an HttpClientRequest provided by the standard HttpClient. This
/// is necessary because Approov needs to be able to read, add and modify outgoing headers. This cannot be done at the time
/// of initial connection since the headers will not have been added at this time, and these are required for the token binding
/// and secret protection options (where a placeholder value in a header is replaced by the actual secret). Things are complicated
/// by the fact that headers are only mutable until anything is written to the body. Thus the headers are updated just before any
/// operation that updates the body. This is further limited by the fact that the updates can only be done on functions that return
/// a future (since the Approov fetch is an asynchronous operation), so some operaions have to be delayed until a suitable method is
/// called, knowing that in the worst case it can be performed when "close" is called.
class _ApproovHttpClientRequest implements HttpClientRequest {
  // request to be delegated to
  late HttpClientRequest _delegateRequest;

  // true if request should go through Approov processing.
  final bool _shouldProcessApproov;

  // changes applied before and during request mutation.
  final ApproovRequestMutations _requestMutations;

  // list of write operations (that update the body of the request) which have been delayed until there
  // is a possibility of updating the headers in the request with Approov
  List<_PendingWriteOp> _pendingWriteOps = <_PendingWriteOp>[];

  // true if the request has been updated with Approov related headers
  bool _requestUpdated = false;

  // true if the body will be provided through a stream, meaning we cannot cache the payload bytes
  bool _hasStreamBody = false;

  // Construct a new _ApproovHttpClientRequest that delegates to the given request. This adds Approov as late as possible while
  // the headers are still mutable.
  //
  // @param request is the HttpClientRequest to be delegated to
  // @param shouldProcessApproov indicates if this request should be mutated by Approov
  // @param requestMutations tracks all request mutations for callback reporting
  _ApproovHttpClientRequest(
    HttpClientRequest request, {
    required bool shouldProcessApproov,
    required ApproovRequestMutations requestMutations,
  })  : _shouldProcessApproov = shouldProcessApproov,
        _requestMutations = requestMutations {
    _delegateRequest = request;
  }

  // Updates the request if that is required. This may require the headers to be updated and therefore it cannot be
  // done after write operations to the body which make the headers immutable (as they may have already been transmitted).
  // Thus pending write operations are held and issue after the header updates.
  Future _updateRequestIfRequired() async {
    if (!_requestUpdated) {
      final Uint8List? pendingBodyBytes = _snapshotPendingBodyBytes();
      // update the request while the headers can still be mutated
      await ApproovService._updateRequest(
        _delegateRequest,
        pendingBodyBytes,
        shouldProcessApproov: _shouldProcessApproov,
        requestMutations: _requestMutations,
      );
      _requestUpdated = true;

      // now perform any pending write operations
      for (final pendingWriteOp in _pendingWriteOps) {
        pendingWriteOp.performOperation(_delegateRequest);
      }
      _pendingWriteOps = <_PendingWriteOp>[];
    }
  }

  /// Builds a best-effort byte snapshot of pending buffered request body writes.
  ///
  /// This is used by message signing so the signature can include request body
  /// bytes when the body has been written with buffered write APIs.
  ///
  /// @return buffered body bytes, empty bytes if none, or null for stream bodies
  Uint8List? _snapshotPendingBodyBytes() {
    if (_hasStreamBody) {
      return null;
    }
    if (_pendingWriteOps.isEmpty) {
      return Uint8List(0);
    }
    final encoding = _delegateRequest.encoding;
    final builder = BytesBuilder(copy: false);
    for (final pending in _pendingWriteOps) {
      switch (pending.type) {
        case _WriteOpType.add:
          if (pending.data != null) builder.add(pending.data!);
          break;
        case _WriteOpType.write:
          final str = pending.object?.toString() ?? "";
          builder.add(encoding.encode(str));
          break;
        case _WriteOpType.writeAll:
          if (pending.objects != null) {
            final sep = pending.separator ?? "";
            var isFirst = true;
            for (final element in pending.objects!) {
              if (!isFirst && sep.isNotEmpty) {
                builder.add(encoding.encode(sep));
              }
              final str = element?.toString() ?? "";
              builder.add(encoding.encode(str));
              isFirst = false;
            }
          }
          break;
        case _WriteOpType.writeCharCode:
          builder.add(encoding.encode(String.fromCharCode(pending.charCode)));
          break;
        case _WriteOpType.writeln:
          final str = pending.object?.toString() ?? "";
          builder.add(encoding.encode(str));
          builder.add(encoding.encode("\n"));
          break;
        default:
          break;
      }
    }
    return builder.toBytes();
  }

  @override
  set bufferOutput(bool _bufferOutput) =>
      _delegateRequest.bufferOutput = _bufferOutput;
  @override
  bool get bufferOutput => _delegateRequest.bufferOutput;

  @override
  HttpConnectionInfo? get connectionInfo => _delegateRequest.connectionInfo;

  @override
  set contentLength(int _contentLength) =>
      _delegateRequest.contentLength = _contentLength;
  @override
  int get contentLength => _delegateRequest.contentLength;

  @override
  List<Cookie> get cookies => _delegateRequest.cookies;

  @override
  Future<HttpClientResponse> get done => _delegateRequest.done;

  @override
  set encoding(Encoding _encoding) => _delegateRequest.encoding = _encoding;
  @override
  Encoding get encoding => _delegateRequest.encoding;

  @override
  set followRedirects(bool _followRedirects) =>
      _delegateRequest.followRedirects = _followRedirects;
  @override
  bool get followRedirects => _delegateRequest.followRedirects;

  @override
  HttpHeaders get headers => _delegateRequest.headers;

  @override
  set maxRedirects(int _maxRedirects) =>
      _delegateRequest.maxRedirects = _maxRedirects;
  @override
  int get maxRedirects => _delegateRequest.maxRedirects;

  @override
  String get method => _delegateRequest.method;

  @override
  set persistentConnection(bool _persistentConnection) =>
      _delegateRequest.persistentConnection = _persistentConnection;
  @override
  bool get persistentConnection => _delegateRequest.persistentConnection;

  @override
  Uri get uri => _delegateRequest.uri;

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    _delegateRequest.abort(exception, stackTrace);
  }

  @override
  void add(List<int> data) {
    if (_requestUpdated)
      _delegateRequest.add(data);
    else {
      _PendingWriteOp pendingWriteOp = new _PendingWriteOp();
      pendingWriteOp.add(data);
      _pendingWriteOps.add(pendingWriteOp);
    }
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    if (_requestUpdated)
      _delegateRequest.addError(error, stackTrace);
    else {
      _PendingWriteOp pendingWriteOp = new _PendingWriteOp();
      pendingWriteOp.addError(error, stackTrace);
      _pendingWriteOps.add(pendingWriteOp);
    }
  }

  @override
  Future addStream(Stream<List<int>> stream) async {
    _hasStreamBody = true;
    await _updateRequestIfRequired();
    return _delegateRequest.addStream(stream);
  }

  @override
  Future<HttpClientResponse> close() async {
    await _updateRequestIfRequired();
    return _delegateRequest.close();
  }

  @override
  Future flush() async {
    await _updateRequestIfRequired();
    return _delegateRequest.flush();
  }

  @override
  void write(Object? object) {
    if (_requestUpdated)
      _delegateRequest.write(object);
    else {
      _PendingWriteOp pendingWriteOp = new _PendingWriteOp();
      pendingWriteOp.write(object);
      _pendingWriteOps.add(pendingWriteOp);
    }
  }

  @override
  void writeAll(Iterable objects, [String separator = ""]) {
    if (_requestUpdated)
      _delegateRequest.writeAll(objects, separator);
    else {
      _PendingWriteOp pendingWriteOp = new _PendingWriteOp();
      pendingWriteOp.writeAll(objects, separator);
      _pendingWriteOps.add(pendingWriteOp);
    }
  }

  @override
  void writeCharCode(int charCode) {
    if (_requestUpdated)
      _delegateRequest.writeCharCode(charCode);
    else {
      _PendingWriteOp pendingWriteOp = new _PendingWriteOp();
      pendingWriteOp.writeCharCode(charCode);
      _pendingWriteOps.add(pendingWriteOp);
    }
  }

  @override
  void writeln([Object? object = ""]) {
    if (_requestUpdated)
      _delegateRequest.writeln(object);
    else {
      _PendingWriteOp pendingWriteOp = new _PendingWriteOp();
      pendingWriteOp.writeln(object);
      _pendingWriteOps.add(pendingWriteOp);
    }
  }
}

/// ApproovHttpClient is a drop-in replacement for the Dart IO library's HttpClient. If Approov is configured to protect
/// an API on a host, then an ApproovHttpClient will automatically set up pinning and add relevant headers for a request,
/// and also provide secret substitution if required. Otherwise the behaviour of ApproovHttpClient is the same as for the
/// Dart IO library's HttpClient.
class ApproovHttpClient implements HttpClient {
  // logging tag
  static const String TAG = "ApproovService:ApproovHttpClient";

  // global configuration epoch for the delegate HttpClient cache. If the global configuration epoch changes then
  // the cache must be cleared because the pins may have changed that are embodied in the pinned security context.
  int _cachedConfigEpoch = 0;

  // internal HttpClient delegates for each host domain that is connected to. These will be rebuilt if pinning
  // fails, pins change or configurable attributes on the client are modified. We need to have a different delegate
  // per host because they will have different pinning sets. Changes to the properties of the HttpClient need to be
  // delegated to all of the active clients.  Note that a null entry indicates that the no connection client should be used.
  Map<String, Future<HttpClient?>> _delegatePinnedHttpClients = {};

  // list of all delegate HttpClients that have been created. This is used to make sure all delegates are closed
  // when the ApproovHttpClient is closed. We cannot use the map since entries may be removed due to pinning or
  // configuration changes. Note that a null entry indicates that the no connection client should be used.
  List<Future<HttpClient?>> _createdPinnedHttpClients = [];

  // a special client that is used when we want to force a no connection, such as when there is a forced pin
  // update required or if we have failed to fetch the certificates for a host. Note we don't update its
  // attribute state since it is not relevant given it will never actually connect.
  HttpClient _noConnectionClient =
      HttpClient(context: SecurityContext(withTrustedRoots: false));

  // indicates whether the ApproovHttpClient has been closed by calling close()
  bool _isClosed = false;

  // state required to implement getters and setters required by the HttpClient interface
  Future<bool> Function(Uri url, String scheme, String? realm)? _authenticate;
  Future<ConnectionTask<Socket>> Function(
      Uri url, String? proxyHost, int? proxyPort)? _connectionFactory;
  void Function(String line)? _keyLog;
  final List _credentials = [];
  String Function(Uri url)? _findProxy;
  Future<bool> Function(String host, int port, String scheme, String? realm)?
      _authenticateProxy;
  final List _proxyCredentials = [];
  bool Function(X509Certificate cert, String host, int port)?
      _badCertificateCallback;
  Duration _idleTimeout = const Duration(seconds: 15);
  Duration? _connectionTimeout;
  int? _maxConnectionsPerHost;
  bool _autoUncompress = true;
  String? _userAgent;

  /// Pinning failure callback function for the badCertificateCallback of HttpClient. This is called if the pinning
  /// certificate check failed, which can indicate a certificate update on the server or a Man-in-the-Middle (MitM)
  /// attack. It invalidates the certificates for the given host so they will be refreshed and the communication with
  /// the server can be re-established for the case of a certificate update. Returns false to prevent the request to
  /// be sent for the case of a MitM attack.
  ///
  /// @param cert is the certificate which could not be authenticated
  /// @param host is the host name of the server to which the request is being sent
  /// @param port is the port of the server
  /// @return false to prevent the request from being sent
  bool _pinningFailureCallback(X509Certificate cert, String host, int port) {
    // reset host certificates and delegate pinned HttpClient for the host to force
    // them to be recreated
    Log.d("$TAG: pinning failure callback for $host");
    ApproovService._removeCertificates(host);
    _delegatePinnedHttpClients
        .removeWhere((key, _) => key == host || key.startsWith('$host|'));

    // call any user defined function for its side effects only (as we are going to reject anyway)
    Function(X509Certificate cert, String host, int port)?
        badCertificateCallback = _badCertificateCallback;
    if (badCertificateCallback != null) {
      badCertificateCallback(cert, host, port);
    }

    // prevent the request from being sent
    return false;
  }

  /// Create an HTTP client with pinning enabled for the given host if so configured in Approov. The state for the new
  /// HTTP client is copied from the current delegate.
  ///
  /// @param url for which to set up pinning
  /// @param shouldApplyPinning is true to apply pinning setup, false to bypass
  /// @return the future delegate HTTP client, or null if the no connnection client should be used
  Future<HttpClient?> _createPinnedHttpClient(
    Uri url, {
    required bool shouldApplyPinning,
  }) async {
    // enusre the SDK has been initialized at this point
    await ApproovService._requireInitialized();

    if (!shouldApplyPinning) {
      final unpinnedHttpClient = HttpClient();
      _copyClientState(unpinnedHttpClient);
      String isolate = ApproovService._isRootIsolate ? "root" : "background";
      Log.d("$TAG: $isolate client ready for ${url.host}, pinning bypassed");
      return unpinnedHttpClient;
    }

    // prefetch the host certificates for the URL so this can be done in parallel with the token fetch
    final stopWatch = Stopwatch();
    stopWatch.start();
    final futureHostCerts = ApproovService._fetchHostCertificates(url);
    final certStartTime = stopWatch.elapsedMilliseconds;

    // check if the URL matches one of the exclusion regexs
    bool isExcluded = false;
    String urlString = url.toString();
    for (RegExp regExp in ApproovService._exclusionURLRegexs.values) {
      if (regExp.hasMatch(urlString)) isExcluded = true;
    }

    // perform an Approov token fetching unless the URL is excluded
    int tokenStartTime = 0;
    int tokenFinishTime = 0;
    Map<dynamic, dynamic> allPins = {};
    String isolate = ApproovService._isRootIsolate ? "root" : "background";
    if (isExcluded) {
      // get whatever pins we currently have without forcing a fetch of new ones
      allPins = await ApproovService.getPins("public-key-sha256");
    } else {
      // start the process of fetching an Approov token to get the latest configuration
      final futureApproovToken = ApproovService._fetchApproovToken(urlString);
      tokenStartTime = stopWatch.elapsedMilliseconds - certStartTime;

      // wait on the Approov token fetching to complete - but note we do not fail if a token fetch was not possible
      ApproovTokenFetchResult fetchResult = await futureApproovToken;
      tokenFinishTime =
          stopWatch.elapsedMilliseconds - tokenStartTime - certStartTime;
      Log.d(
          "$TAG: $isolate pinning setup fetch token for ${url.host}: ${fetchResult.tokenFetchStatus.name}, certStart ${certStartTime}ms, tokenStart ${tokenStartTime}ms, tokenFinish ${tokenFinishTime}ms");

      // if the config has changed then fetch a new configuration which will cause the configuration epoch to change
      // across all isolates, which will cause pinned delegate clients to be cleared since the pins may have changed
      if (fetchResult.isConfigChanged) {
        await ApproovService._fetchConfig();
        Log.d(
            "$TAG: $isolate creating pinning delegate client, dynamic configuration update");
      }

      // get pins from Approov - note that it is still possible at this point if the token fetch failed that no pins
      // have are available, in which case we detect that at the time we are processing a request to add Approov
      allPins = await ApproovService.getPins("public-key-sha256");

      // if we didn't manage to fetch a token before then it is possible we have never fetched a token and therefore
      // not have any available pins - we force another token fetch in that case so that we can check
      if ((fetchResult.tokenFetchStatus != ApproovTokenFetchStatus.SUCCESS) &&
          (fetchResult.tokenFetchStatus !=
              ApproovTokenFetchStatus.UNKNOWN_URL)) {
        // perform another attempted token fetch
        fetchResult = await ApproovService._fetchApproovToken(urlString);
        Log.d(
            "$TAG: $isolate pinning setup retry fetch token for ${url.host}: ${fetchResult.tokenFetchStatus.name}");

        // if we are forced to update pins then this likely means that no pins were ever fetched and in this
        // case we must force a no connection so that another fetch can be tried again. This is because
        // once a connection is made it might not be dropped until the app is executed so there is no possibility
        // to retry and get the pins without restarting the app. We just return the no connection client
        // in this case.
        if (fetchResult.isForceApplyPins) {
          Log.d(
              "$TAG: $isolate force apply pins asserted so forcing no connection");
          return null;
        }
      }
    }

    // get any pins defined for the host domain
    List pins = List.empty();
    if (allPins[url.host] != null) {
      // get the pins for the host
      pins = (allPins[url.host] as List);

      // if there are no pins for the host domain then we use any associated with the managed trust roots instead - note
      // this means that this will only be applied to domains added in Approov
      if (pins.isEmpty && (allPins["*"] != null)) pins = (allPins["*"] as List);
    }

    // get the fetched certificates and just force a no connection if they couldn't be obtained
    List<Uint8List>? hostCerts = await futureHostCerts;
    if (hostCerts == null) {
      Log.d("$TAG: $isolate cannot get certificates by probing ${url.host}");
      return null;
    }

    // construct a new http client
    HttpClient? newHttpClient;
    if (pins.isEmpty) {
      // if there are no pins then we can just use a standard http client
      newHttpClient = HttpClient();
      Log.d(
          "$TAG: $isolate client ready for ${url.host}, without pinning restriction");
    } else {
      // create HttpClient with pinning enabled by determining the particular certificates we should trust
      Set<String> approovPins = HashSet();
      for (final pin in pins) {
        approovPins.add(pin);
      }
      SecurityContext securityContext =
          await ApproovService._pinnedSecurityContext(
              url.host, approovPins, hostCerts);
      newHttpClient = HttpClient(context: securityContext);
      final pinningFinishTime = stopWatch.elapsedMilliseconds -
          tokenFinishTime -
          tokenStartTime -
          certStartTime;
      Log.d(
          "$TAG: $isolate client ready for ${url.host}, pinningFinish ${pinningFinishTime}ms");
    }

    // copy state to the new delegate HttpClient
    _copyClientState(newHttpClient);

    // provide the new http client with a pinned security context
    return newHttpClient;
  }

  /// Creates the delegate cache key for a request host and pinning mode.
  ///
  /// @param url is the request URL used to derive host cache identity
  /// @param shouldApplyPinning indicates the requested pinning mode
  /// @return cache key used for delegate client lookup
  String _delegateCacheKey(Uri url, bool shouldApplyPinning) {
    return "${url.host}|p:${shouldApplyPinning ? 1 : 0}";
  }

  /// Copies `HttpClient` configuration state from this wrapper to a delegate.
  ///
  /// @param newHttpClient is the delegate receiving mirrored state
  void _copyClientState(HttpClient newHttpClient) {
    newHttpClient.idleTimeout = _idleTimeout;
    newHttpClient.connectionTimeout = _connectionTimeout;
    if (_maxConnectionsPerHost != null) {
      newHttpClient.maxConnectionsPerHost = _maxConnectionsPerHost;
    }
    newHttpClient.autoUncompress = _autoUncompress;
    newHttpClient.authenticate = _authenticate;
    newHttpClient.connectionFactory = _connectionFactory;
    newHttpClient.keyLog = _keyLog;
    if (_userAgent != null) {
      newHttpClient.userAgent = _userAgent;
    }
    for (var credential in _credentials) {
      newHttpClient.addCredentials(credential[0], credential[1], credential[2]);
    }
    newHttpClient.findProxy = _findProxy;
    newHttpClient.authenticateProxy = _authenticateProxy;
    for (var proxyCredential in _proxyCredentials) {
      newHttpClient.addProxyCredentials(proxyCredential[0], proxyCredential[1],
          proxyCredential[2], proxyCredential[3]);
    }
    newHttpClient.badCertificateCallback = _pinningFailureCallback;
  }

  // Constructor for a custom Approov HttpClient. Either providing the initial
  // configuration string or not. If the config string is missing then the SDK
  // must have been previously initialized, else there will be exceptions when
  // the client is used.
  //
  // @param initialConfig optionally provide the config string for account
  //     initialization. If provided, the config must be obtained using the
  //     Approov CLI or from the original onboarding email.
  // @param initialComment optionally provide the comment string for account
  //     initialization. If no config is provided the comment string is
  //     ignored.
  ApproovHttpClient([String? initialConfig, String? initialComment]) : super() {
    if (initialConfig != null) {
      ApproovService.initialize(initialConfig, initialComment);
    }
  }

  // Gets the delegate HttpClient to be used for the given URL. This looks up the
  // cache of clients per host and creates a new one if there is no entry for the host.
  // The cache is populated with Futures since we want to be able to cache as soon as
  // possible to avoid parallel Http operations from also creating unnecesary new
  // delegate clients for the same host. Any given host may be forced to a no connection
  // client and in this case we don't want to cache this as we want to quickly recover
  // from these cases, e.g. if we were unable to successfully fetch the certificates
  // for the host.
  //
  // @param url for which to get the delegate HttpClient
  // @return the future delegate HttpClient (which will be null for no connection)
  Future<HttpClient?> _getDelegateHttpClient(
    Uri url, {
    required bool shouldApplyPinning,
  }) async {
    // check that the cache is still valid and hasn't been fully invalidated due to
    // a cnnfiguration epoch change which invalidates all clients because the pins
    // may have changed which impacts the pinned security contexts
    if (ApproovService._configEpoch != _cachedConfigEpoch) {
      _delegatePinnedHttpClients.clear();
      _cachedConfigEpoch = ApproovService._configEpoch;
      String isolate = ApproovService._isRootIsolate ? "root" : "background";
      Log.d(
          "$TAG: $isolate configuration epoch changed, clearing delegate cache");
    }

    // lookup the cache and see if a new delegate is required - note that we
    // want to do this without an awaits because we wish parallel fetch operations
    // to the same domain to share the same delegate client if possible
    var createNewDelegate = false;
    final cacheKey = _delegateCacheKey(url, shouldApplyPinning);
    var futureDelegateClient = _delegatePinnedHttpClients[cacheKey];
    if (futureDelegateClient == null) {
      // if the cache is empty for the host then we definitely need to create a new delegate
      // and we don't need to await on its result
      createNewDelegate = true;
    } else {
      // if there is any entry then we await on it to see if it is null (no connection)
      // since we don't want to use the cached version of this because we want to force
      // a reprobing of the certificates in case that was the issue
      final delegateClient = await futureDelegateClient;
      if (delegateClient == null) createNewDelegate = true;
    }

    // create a new delegate if required
    if (createNewDelegate) {
      // don't create new delegates if the ApproovHttpClient has been closed
      if (_isClosed) {
        throw StateError("ApproovHttpClient is closed");
      }

      // create a new delegate client and add its future to the cache
      String isolate = ApproovService._isRootIsolate ? "root" : "background";
      Log.d("$TAG: $isolate creating pinned delegate creation for $cacheKey");
      futureDelegateClient = _createPinnedHttpClient(
        url,
        shouldApplyPinning: shouldApplyPinning,
      );
      _createdPinnedHttpClients.add(futureDelegateClient);
      _delegatePinnedHttpClients[cacheKey] = futureDelegateClient;
    }

    // provide the future delegate client
    return futureDelegateClient;
  }

  @override
  Future<HttpClientRequest> open(
      String method, String host, int port, String path) async {
    Uri url = Uri(scheme: "https", host: host, port: port, path: path);
    final preparation =
        await ApproovService._prepareRequestForApproov(method, url, const {}, null);
    var delegateClient = await _getDelegateHttpClient(
      preparation.uri,
      shouldApplyPinning: preparation.shouldApplyPinning,
    );
    if (delegateClient == null) delegateClient = _noConnectionClient;
    return delegateClient.openUrl(method, preparation.uri).then((request) {
      return _ApproovHttpClientRequest(
        request,
        shouldProcessApproov: preparation.shouldProcessApproov,
        requestMutations: preparation.requestMutations,
      );
    });
  }

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final preparation =
        await ApproovService._prepareRequestForApproov(method, url, const {}, null);
    var delegateClient = await _getDelegateHttpClient(
      preparation.uri,
      shouldApplyPinning: preparation.shouldApplyPinning,
    );
    if (delegateClient == null) delegateClient = _noConnectionClient;
    return delegateClient.openUrl(method, preparation.uri).then((request) {
      return _ApproovHttpClientRequest(
        request,
        shouldProcessApproov: preparation.shouldProcessApproov,
        requestMutations: preparation.requestMutations,
      );
    });
  }

  @override
  Future<HttpClientRequest> get(String host, int port, String path) =>
      open("get", host, port, path);

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl("get", url);

  @override
  Future<HttpClientRequest> post(String host, int port, String path) =>
      open("post", host, port, path);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl("post", url);

  @override
  Future<HttpClientRequest> put(String host, int port, String path) =>
      open("put", host, port, path);

  @override
  Future<HttpClientRequest> putUrl(Uri url) => openUrl("put", url);

  @override
  Future<HttpClientRequest> delete(String host, int port, String path) =>
      open("delete", host, port, path);

  @override
  Future<HttpClientRequest> deleteUrl(Uri url) => openUrl("delete", url);

  @override
  Future<HttpClientRequest> head(String host, int port, String path) =>
      open("head", host, port, path);

  @override
  Future<HttpClientRequest> headUrl(Uri url) => openUrl("head", url);

  @override
  Future<HttpClientRequest> patch(String host, int port, String path) =>
      open("patch", host, port, path);

  @override
  Future<HttpClientRequest> patchUrl(Uri url) => openUrl("patch", url);

  @override
  set idleTimeout(Duration timeout) {
    _idleTimeout = timeout;
    _delegatePinnedHttpClients.clear();
  }

  @override
  Duration get idleTimeout => _idleTimeout;

  @override
  set connectionTimeout(Duration? timeout) {
    _connectionTimeout = timeout;
    _delegatePinnedHttpClients.clear();
  }

  @override
  Duration? get connectionTimeout => _connectionTimeout;

  @override
  set maxConnectionsPerHost(int? maxConnections) {
    _maxConnectionsPerHost = maxConnections;
    _delegatePinnedHttpClients.clear();
  }

  @override
  int? get maxConnectionsPerHost => _maxConnectionsPerHost;

  @override
  set autoUncompress(bool autoUncompress) {
    _autoUncompress = autoUncompress;
    _delegatePinnedHttpClients.clear();
  }

  @override
  bool get autoUncompress => _autoUncompress;

  @override
  set userAgent(String? userAgent) {
    _userAgent = userAgent;
    _delegatePinnedHttpClients.clear();
  }

  @override
  String? get userAgent => _userAgent;

  @override
  set authenticate(Future<bool> f(Uri url, String scheme, String? realm)?) {
    _authenticate = f;
    _delegatePinnedHttpClients.clear();
  }

  @override
  set connectionFactory(
      Future<ConnectionTask<Socket>> f(
          Uri url, String? proxyHost, int? proxyPort)?) {
    _connectionFactory = f;
    _delegatePinnedHttpClients.clear();
  }

  @override
  set keyLog(void f(String line)?) {
    _keyLog = f;
    _delegatePinnedHttpClients.clear();
  }

  @override
  void addCredentials(
      Uri url, String realm, HttpClientCredentials credentials) {
    _credentials.add({url, realm, credentials});
    _delegatePinnedHttpClients.clear();
  }

  @override
  set findProxy(String f(Uri url)?) {
    _findProxy = f;
    _delegatePinnedHttpClients.clear();
  }

  @override
  set authenticateProxy(
      Future<bool> f(String host, int port, String scheme, String? realm)?) {
    _authenticateProxy = f;
    _delegatePinnedHttpClients.clear();
  }

  @override
  void addProxyCredentials(
      String host, int port, String realm, HttpClientCredentials credentials) {
    _proxyCredentials.add({host, port, realm, credentials});
    _delegatePinnedHttpClients.clear();
  }

  @override
  set badCertificateCallback(
      bool callback(X509Certificate cert, String host, int port)?) {
    _badCertificateCallback = callback;
  }

  @override
  void close({bool force = false}) async {
    _isClosed = true;
    var closeNoConnectionClient = false;
    for (var futureDelegateClient in _createdPinnedHttpClients) {
      final delegateClient = await futureDelegateClient;
      if (delegateClient == null)
        closeNoConnectionClient = true;
      else
        delegateClient.close(force: force);
    }
    if (closeNoConnectionClient) {
      _noConnectionClient.close(force: force);
    }
  }
}

// ApproovClient is a drop-in replacement for client from the Flutter http package (https://pub.dev/packages/http).
// This class is designed to be composable. This makes it easy for external libraries to work with one another to add
// behavior to it. Libraries wishing to add behavior should create a subclass of BaseClient that wraps an ApproovClient
// and adds the desired behavior.
class ApproovClient extends http.BaseClient {
  // logging tag
  static const String TAG = "ApproovService:ApproovClient";

  // internal client delegate used to perform the actual requests
  http.Client? _delegateClient;

  // Constructor for a custom Approov Client. Either providing the initial
  // configuration string or not. If the config string is missing then the SDK
  // must have been previously initialized, else there will be exceptions when
  // the client is used.
  //
  // @param initialConfig optionally provide the config string for account
  //     initialization. If provided, the config must be obtained using the
  //     Approov CLI or from the original onboarding email.
  // @param initialComment optionally provide the comment string for account
  //     initialization. If no config is provided the comment string is
  //     ignored.
  ApproovClient([String? initialConfig, String? initialComment])
      : _delegateClient =
            httpio.IOClient(ApproovHttpClient(initialConfig, initialComment)),
        super() {}

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    // preserve old behavior - if the client was closed and then used again,
    // reinitialize the delegate now send using the delegate http client
    if (_delegateClient == null) {
      _delegateClient = httpio.IOClient(ApproovHttpClient());
    }
    return _delegateClient!.send(request);
  }

  @override
  void close() {
    if (_delegateClient != null) {
      _delegateClient!.close();
      _delegateClient = null;
    }
  }
}
