# Reference

This page lists the public API of the package. To use it, import:

```dart
import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
```

All methods of `ApproovService` are static. [ADVANCED.md](ADVANCED.md) tells what the package does with a request.

Each method that calls the Approov SDK waits for any `initialize` in progress. Before `initialize`, and in [bypass mode](ADVANCED.md#bypass-initialization), it throws `ApproovException` with the message `<method>: Approov is not enabled`. These methods are `setDevKey`, `precheck`, `getDeviceID`, `setDataHashInToken`, `fetchToken`, `getMessageSignature`, `getAccountMessageSignature`, `getInstallMessageSignature`, `getServerAdjustedCurrentTimeMS`, `setInstallAttributes`, `fetchSecureString` and `fetchCustomJWT`.

The exceptions:

* `ApproovException` has a description in `cause`, and in `error` the exception that caused it, if there is one.
* `ApproovNetworkException`, a subclass, means a network problem (`NO_NETWORK`, `POOR_NETWORK` or `MITM_DETECTED`). Your app can let the user try again.
* `ApproovRejectionException`, a subclass, means the app failed attestation. `arc` holds the [Attestation Response Code](https://docs.approov.io/app-integration/frontend/attestation/#attestation-response-code) and `rejectionReasons` the rejection reasons, if your account turns them on.

When the adapter fails a request, Dio gives your app a `DioException` whose `error` is the exception.

## ApproovService

### Initialization

#### initialize

```dart
static Future<void> initialize(String config, [String? comment])
```

Initializes the Approov SDK with your account ID (`config`). The optional `comment` goes to the SDK unchanged. Pass `""` as `config` for bypass mode. After protection is on, the package ignores an empty `config`. A `config` that the SDK does not accept throws `ApproovException`. Each `initialize` that succeeds resets the configuration to its defaults: the token and trace headers, the token prefix, `setUseApproovStatusIfNoToken`, the binding header, the substitutions, the exclusions, the `DEFAULT` service mutator, message signing and the last ARC. The logging level is kept. Make your configuration calls after `initialize`.

#### isApproovServiceEnabled

```dart
static bool isApproovServiceEnabled()
```

Returns `true` after any `initialize` that succeeded, bypass mode included.

#### isApproovProtectionEnabled

```dart
static bool isApproovProtectionEnabled()
```

Returns `true` after an `initialize` with an account ID that succeeded. Returns `false` before `initialize` and in bypass mode.

#### isInitialized, isApproovEnabled

```dart
static bool isInitialized()
static bool isApproovEnabled()
```

The same as `isApproovServiceEnabled` and `isApproovProtectionEnabled`.

#### serviceLayerVersion

```dart
static const String serviceLayerVersion
```

The version of this package. The package sends `approov-service-flutter-dio-http2/<version>` to the SDK as a user property.

### Service mutator

#### setServiceMutator

```dart
static void setServiceMutator(ApproovServiceMutator? mutator)
```

Installs a service mutator. `null` puts back `ApproovServiceMutator.DEFAULT`. To install message signing, pass an [ApproovDefaultMessageSigning](#approovdefaultmessagesigning). See [service mutators](ADVANCED.md#service-mutators).

#### getServiceMutator

```dart
static ApproovServiceMutator getServiceMutator()
```

Returns the installed service mutator.

### Headers

#### setTokenHeader, getTokenHeader, getTokenPrefix

```dart
static void setTokenHeader(String header, String? prefix)
static String getTokenHeader()
static String getTokenPrefix()
```

Sets or returns the header that carries the token, and the prefix before the token, such as `"Bearer "`. The default is `Approov-Token` with no prefix. A `null` prefix means no prefix.

#### setTraceIDHeader, getTraceIDHeader

```dart
static void setTraceIDHeader(String? header)
static String? getTraceIDHeader()
```

Sets or returns the header that carries the trace ID. The default is `Approov-TraceID`. `null` turns the header off.

#### setUseApproovStatusIfNoToken, getUseApproovStatusIfNoToken

```dart
static void setUseApproovStatusIfNoToken(bool shouldUse)
static bool getUseApproovStatusIfNoToken()
```

When `true`, the token header holds the status name, such as `NO_NETWORK`, in place of an empty token. This applies to a request that goes ahead after a failed token fetch. Under `CLOSE_FAILURE` it also lets `NO_NETWORK`, `POOR_NETWORK` and `MITM_DETECTED` go ahead. The default is `false`.

#### setBindingHeader

```dart
static void setBindingHeader(String header)
```

Sets the header whose value the package binds to the token. See [token binding](ADVANCED.md#token-binding). Throws `ArgumentError` if the header is a substitution header.

#### Deprecated header methods

These still work. Each one calls the new method:

* `setApproovHeader(String header, String prefix)` calls `setTokenHeader`
* `setApproovTraceIDHeader(String? header)` calls `setTraceIDHeader`
* `getApproovTraceIDHeader()` calls `getTraceIDHeader`
* `getApproovTokenHeader()` calls `getTokenHeader`
* `getApproovTokenPrefix()` calls `getTokenPrefix`

### Secure strings and exclusions

#### addSubstitutionHeader, removeSubstitutionHeader

```dart
static void addSubstitutionHeader(String header, String? requiredPrefix)
static void removeSubstitutionHeader(String header)
```

Adds or removes a header whose value, after `requiredPrefix`, is a secure string key. Header names match without regard to case. `addSubstitutionHeader` throws `ArgumentError` if the header is the binding header. See [secure strings](ADVANCED.md#secure-strings).

#### addSubstitutionQueryParam, removeSubstitutionQueryParam

```dart
static void addSubstitutionQueryParam(String key)
static void removeSubstitutionQueryParam(String key)
```

Adds or removes a query parameter whose value is a secure string key.

#### substituteQueryParam

```dart
static Future<Uri> substituteQueryParam(Uri uri, String queryParameter)
```

Returns `uri` with the value of `queryParameter` replaced by its secure string. It returns `uri` unchanged if the parameter is not present, if the URL is excluded, or if the fetch status is not `SUCCESS`. Throws `ApproovException` if the fetch fails.

#### addExclusionURLRegex, removeExclusionURLRegex

```dart
static void addExclusionURLRegex(String urlRegex)
static void removeExclusionURLRegex(String urlRegex)
```

Adds or removes a regular expression. The package does not process a request whose URL matches it. Pinning still applies. See [excluding URLs](ADVANCED.md#excluding-urls).

### Message signing

#### enableMessageSigning, disableMessageSigning

```dart
static void enableMessageSigning({
  SignatureParametersFactory? defaultFactory,
  Map<String, SignatureParametersFactory>? hostFactories,
})
static void disableMessageSigning()
```

Turns message signing on or off, as in 3.5.x. Without `defaultFactory` it uses `SignatureParametersFactory.generateDefaultFactory()`. A host key in `hostFactories` must not be empty, or the call throws `ArgumentError`. [ApproovDefaultMessageSigning](#approovdefaultmessagesigning) is the other way to sign. Use one of them, not both.

#### getAccountMessageSignature

```dart
static Future<String> getAccountMessageSignature(String message)
```

Returns the base64 HMAC-SHA256 signature of `message` with the account key.

#### getInstallMessageSignature

```dart
static Future<String> getInstallMessageSignature(String message)
```

Returns the base64 ECDSA P-256 signature of `message` with the installation key, as the raw 64-byte `r||s` form.

#### getMessageSignature (deprecated)

```dart
static Future<String> getMessageSignature(String message)
```

Use `getAccountMessageSignature`.

#### getServerAdjustedCurrentTimeMS

```dart
static Future<int> getServerAdjustedCurrentTimeMS()
```

Returns the current time in milliseconds since the epoch, corrected to the clock of the Approov servers. Throws `ApproovException` if the SDK gives no time.

### Attestation

#### precheck

```dart
static Future<void> precheck()
```

Checks if the app passes attestation. Throws `ApproovRejectionException` if it does not, and `ApproovNetworkException` on a network problem. Use it during development only.

#### fetchToken

```dart
static Future<String> fetchToken(String url)
```

Returns an Approov token for `url`. Throws `ApproovException` for each status except `SUCCESS`, and `ApproovNetworkException` on a network problem. Do not cache the token.

#### fetchSecureString

```dart
static Future<String?> fetchSecureString(String key, String? newDef)
```

Returns the secure string for `key`, or `null` if there is none. A `newDef` that is not `null` sets a value for this installation, and `""` removes it. Throws `ApproovRejectionException` if the app fails attestation. Do not cache the value.

#### fetchCustomJWT

```dart
static Future<String> fetchCustomJWT(String payload)
```

Returns a JWT that carries the claims of the JSON `payload`. Throws `ApproovRejectionException` if the app fails attestation.

#### setDataHashInToken

```dart
static Future<void> setDataHashInToken(String data)
```

Puts the SHA-256 hash of `data` in the `pay` claim of later tokens. Do not use it together with `setBindingHeader`.

#### setInstallAttributes

```dart
static Future<void> setInstallAttributes(String attrs)
```

Sends a signed install attributes JWT with the next token fetch. Throws `ApproovException` if the SDK does not accept it.

#### setDevKey

```dart
static Future<void> setDevKey(String devKey)
```

Sets a [development key](https://approov.io/docs/latest/approov-usage-documentation/#using-a-development-key), so that a re-signed test build passes attestation.

#### getDeviceID

```dart
static Future<String> getDeviceID()
```

Returns the Approov device ID of this app installation.

#### getLastARC

```dart
static Future<String> getLastARC()
```

Returns the Attestation Response Code of the last token, secure string or custom JWT fetch. It makes no fetch of its own. It returns `""` if there was no fetch, if the last fetch failed, or if your account does not give an ARC.

#### getPins

```dart
static Future<Map> getPins(String pinType)
```

Returns the pins of the current configuration, from host name to a list of pins of type `pinType`.

### Logging

#### setLoggingLevel, getLoggingLevel

```dart
static void setLoggingLevel(ApproovLogLevel level)
static ApproovLogLevel getLoggingLevel()
```

Sets or returns the level of the package logging. The levels are `OFF`, `ERROR`, `WARNING`, `INFO` (the default) and `DEBUG`. `TRACE` is deprecated and is the same as `DEBUG`. At `DEBUG` the package logs the loggable token of each request. The SDK logging does not change.

### Transport core

```dart
static Future<ApproovPreparedRequest> prepareTransportRequest(ApproovTransportRequest request)
static Future<ApproovPinningConfig> preparePinningForUri(Uri uri)
static void invalidatePinningForHost(String host)
static int get currentConfigEpoch
```

The adapter calls these through `ApproovDioTransportCore`. Your app does not need them. `resetForTesting()` is for tests only.

## Dio classes

### ApproovDioHttp2

```dart
static ApproovDioHttp2Adapter install(
  Dio dio, {
  ApproovTransportCore? core,
  ApproovHttp2FallbackPolicy fallbackPolicy = ApproovHttp2FallbackPolicy.protectedHttp1,
  ApproovRedirectPolicy redirectPolicy = ApproovRedirectPolicy.manual,
  ApproovBodySigningPolicy bodySigningPolicy = ApproovBodySigningPolicy.bufferUpToLimit,
  int maxBodyBytesForSigning = 1024 * 1024,
  Duration idleTimeout = const Duration(seconds: 15),
  Duration handshakeTimeout = const Duration(seconds: 15),
})
```

Makes an `ApproovDioHttp2Adapter`, sets it as `dio.httpClientAdapter` and returns it.

### ApproovDioHttp2Adapter

```dart
ApproovDioHttp2Adapter({
  ApproovTransportCore? core,
  ApproovHttp2FallbackPolicy fallbackPolicy = ApproovHttp2FallbackPolicy.protectedHttp1,
  ApproovRedirectPolicy redirectPolicy = ApproovRedirectPolicy.manual,
  ApproovBodySigningPolicy bodySigningPolicy = ApproovBodySigningPolicy.bufferUpToLimit,
  int maxBodyBytesForSigning = 1024 * 1024,
  Duration idleTimeout = const Duration(seconds: 15),
  Duration handshakeTimeout = const Duration(seconds: 15),
  HttpClientAdapter? http2Adapter,
  HttpClientAdapter? http1FallbackAdapter,
})
```

A Dio `HttpClientAdapter` that adds Approov protection and pins connections. `core` defaults to `ApproovDioTransportCore`, which calls `ApproovService`. `http2Adapter` and `http1FallbackAdapter` replace the inner adapters, for tests.

| Option | Values |
| :--- | :--- |
| `fallbackPolicy` | `protectedHttp1` (default) sends the request over pinned HTTP/1.1 if the server does not negotiate HTTP/2. `failIfHttp2Unavailable` fails it |
| `redirectPolicy` | `manual`: the adapter follows redirects and prepares each hop again |
| `bodySigningPolicy` | `bufferUpToLimit` (default), `skipDigestForStreamingBodies` or `failIfBodyDigestRequiredAndStreaming`. See [body digest](ADVANCED.md#body-digest) |
| `maxBodyBytesForSigning` | the largest body that the adapter buffers for the digest |
| `idleTimeout`, `handshakeTimeout` | the HTTP/2 connection timeouts |

### ApproovTransportCore

An abstract class with `prepareTransportRequest`, `preparePinningForUri`, `invalidatePinningForHost` and `currentConfigEpoch`. `ApproovDioTransportCore` is the implementation that calls `ApproovService`. `ApproovTransportRequest`, `ApproovPreparedRequest` and `ApproovPinningConfig` are the values that it uses. Your app needs them only to test the adapter without the SDK.

## Mutator classes

### ApproovServiceMutator

Extend it and override only the hooks you need. See [service mutators](ADVANCED.md#service-mutators).

| Member | Default |
| :--- | :--- |
| `FutureOr<bool> handleInterceptorShouldProcessRequest(ApproovRequestSnapshot request)` | `false` for an excluded URL, else `true` |
| `FutureOr<bool> handleInterceptorFetchTokenResult(ApproovTokenFetchResult approovResults, String url)` | `true` for `SUCCESS` and `NO_APPROOV_SERVICE`. `false` for `UNKNOWN_URL` and `UNPROTECTED_URL`. Throws `ApproovNetworkException` for a network failure, or returns `true` with `setUseApproovStatusIfNoToken(true)`. Throws `ApproovException` for each other status |
| `FutureOr<bool> handleInterceptorHeaderSubstitutionResult(ApproovTokenFetchResult approovResults, String header)` | `true` for `SUCCESS` |
| `FutureOr<bool> handleInterceptorQueryParamSubstitutionResult(ApproovTokenFetchResult approovResults, String queryKey)` | `true` for `SUCCESS` |
| `FutureOr<void> handleInterceptorProcessedRequest(dynamic request, ApproovRequestMutations changes)` | does nothing |
| `FutureOr<bool> handlePinningShouldProcessRequest(ApproovRequestSnapshot request)` | `true` |
| `FutureOr<void> handlePrecheckResult(ApproovTokenFetchResult approovResults)` | throws for each status except `SUCCESS` and `UNKNOWN_KEY` |
| `FutureOr<void> handleFetchTokenResult(ApproovTokenFetchResult approovResults)` | throws for each status except `SUCCESS` |
| `FutureOr<void> handleFetchSecureStringResult(ApproovTokenFetchResult approovResults, String operation, String key)` | throws for each status except `SUCCESS` and `UNKNOWN_KEY` |
| `FutureOr<void> handleFetchCustomJWTResult(ApproovTokenFetchResult approovResults)` | throws for each status except `SUCCESS` |
| `static bool isNetworkFailure(ApproovTokenFetchStatus status)` | `true` for `NO_NETWORK`, `POOR_NETWORK` and `MITM_DETECTED` |

| Constant | Meaning |
| :--- | :--- |
| `CLOSE_FAILURE` | the defaults above |
| `ALWAYS_PROCEED` | `handleInterceptorFetchTokenResult` returns `false` for `UNKNOWN_URL` and `UNPROTECTED_URL`, and `true` for each other status. It never throws |
| `DEFAULT` | the same object as `CLOSE_FAILURE` |

### ApproovRequestSnapshot

The request given to `handleInterceptorShouldProcessRequest` and `handlePinningShouldProcessRequest`: `requestMethod`, `uri`, `headers` (lowercase names), `isURLExcluded`, `hasHeader(name)` and `headerValue(name)`.

### ApproovRequestMutations

Given to `handleInterceptorProcessedRequest`. It tells what the package changed: `tokenHeaderKey`, `traceIDHeaderKey`, `substitutionHeaderKeys`, `originalURL` and `substitutionQueryParamKeys`.

### ApproovTokenFetchResult

The result of a fetch: `tokenFetchStatus`, `token`, `secureString`, `arc`, `rejectionReasons`, `isConfigChanged`, `isForceApplyPins`, `measurementConfig`, `loggableToken`, `traceID`, `hasTraceID`, `requestURL` and `useApproovStatusIfNoToken`. `proceedOnNetworkFail` is deprecated and is always `false`.

### ApproovTokenFetchStatus

`SUCCESS`, `NO_NETWORK`, `MITM_DETECTED`, `POOR_NETWORK`, `NO_APPROOV_SERVICE`, `BAD_URL`, `UNKNOWN_URL`, `UNPROTECTED_URL`, `NOT_INITIALIZED`, `NO_NETWORK_PERMISSION`, `MISSING_LIB_DEPENDENCY`, `INTERNAL_ERROR`, `REJECTED`, `DISABLED`, `UNKNOWN_KEY`, `BAD_KEY` and `BAD_PAYLOAD`.

## Signing classes

### ApproovDefaultMessageSigning

The message signing service mutator. See [message signing](ADVANCED.md#message-signing).

| Member | Meaning |
| :--- | :--- |
| `ApproovDefaultMessageSigning()` | a new signer with no factory, which signs nothing until you set a factory. It makes the `CLOSE_FAILURE` decisions. For the install signature only, call `setDefaultFactory(SignatureParametersFactory.generateDefaultFactory())` |
| `static ApproovDefaultMessageSigning combined([ApproovServiceMutator? decisions])` | a new signer that adds the install and the account signature, with the factory `generateDefaultFactory().setUseInstallAndAccountMessageSigning()`. It makes the decisions of `decisions`, or of `CLOSE_FAILURE` if you give none |
| `setDefaultFactory(SignatureParametersFactory? factory)` | the factory for each host that has no factory of its own. `null` signs nothing for such hosts |
| `putHostFactory(String host, SignatureParametersFactory? factory)` | the factory for one host, matched without regard to case. `null` removes it |

### SignatureParametersFactory

Builds the signature parameters for each request. Each setter returns the factory.

| Member | Meaning |
| :--- | :--- |
| `SignatureParametersFactory()` | a factory that produces the account signature only |
| `static generateDefaultFactory({SignatureParameters? overrideBase})` | the default factory: the install signature only, over the components listed in [factories](ADVANCED.md#factories) |
| `static generateCombinedFactory({SignatureParameters? overrideBase})` | `generateDefaultFactory().setUseInstallAndAccountMessageSigning()` |
| `setUseInstallMessageSigning()` | the install signature only |
| `setUseAccountMessageSigning()` | the account signature only |
| `setUseInstallAndAccountMessageSigning()` | both signatures |
| `List<String> getAlgs()` | the algorithms, in the order of the signatures. Throws `StateError` if there are none |
| `setBaseParameters(SignatureParameters base)` | the components that are always covered |
| `setBodyDigestConfig(String? algorithm, {required bool required})` | `"sha-256"`, `"sha-512"` or `null` for no digest. With `required: true`, a digest that cannot be calculated fails the request |
| `setAddCreated(bool addCreated)` | add `created` |
| `setExpiresLifetime(int seconds)` | add `expires` this many seconds after `created`. `0` leaves it out |
| `setAddApproovTokenHeader(bool add)` | cover the token header |
| `setAddApproovTraceIDHeader(bool add)` | cover the trace ID header when the request has it. Off for a new `SignatureParametersFactory()`, on in `generateDefaultFactory()` and `generateCombinedFactory()` |
| `addOptionalHeaders(List<String> headers)` | cover these headers when the request has them |
| `setDebugMode(bool debugMode)` | add a `Signature-Base-Digest` header, to help you debug a verifier |

### RequiredBodyDigestException, UnsupportedSignatureAlgorithmException

`StateError` subclasses. They are the only signing failures that fail a request. The request fails with an `ApproovException` whose `error` is one of them. The first is for a required body digest that cannot be calculated. The second is for a signature algorithm that the package does not support.

### Other signing classes

`SignatureParameters`, `SignatureBaseBuilder`, `SignatureDigest`, `ApproovSigningContext` and `ApproovMessageSigning` are public because a custom factory can use them. A standard integration does not need them.
