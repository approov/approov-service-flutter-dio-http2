# Reference

This document describes the public contract for the Approov Service for Flutter Dio HTTP/2 integration.

## `ApproovService`

The core singleton class managing SDK configuration and state.

### Lifecycle and State

#### `Future<void> initialize(String config, [String? comment])`
Initializes the Approov SDK with the configuration string. A comment can optionally be specified (e.g. for developer options or dynamic reinit).
```dart
await ApproovService.initialize("<your-config-string>");
```

#### `void setLoggingLevel(ApproovLogLevel level)`
Sets the service-layer logging level. Possible levels are:
- `ApproovLogLevel.OFF`
- `ApproovLogLevel.ERROR`
- `ApproovLogLevel.WARNING`
- `ApproovLogLevel.TRACE`

#### `ApproovLogLevel getLoggingLevel()`
Returns the currently configured logging level.

---

### Token and Header Configuration

#### `void setApproovHeader(String header, String prefix)`
Configures the header and prefix used to transmit the Approov token. Default: `Approov-Token` with an empty prefix (`""`).
```dart
ApproovService.setApproovHeader("Authorization", "Bearer ");
```

#### `void setApproovTraceIDHeader(String? header)`
Sets the header name to carry the Approov Trace ID. Pass `null` to disable trace header emission. Default: `Approov-TraceID`.

#### `String? getApproovTraceIDHeader()`
Returns the configured Trace ID header name, or `null` if disabled.

#### `void setBindingHeader(String header)`
Configures automatic request-header token binding. The service layer reads this header value on outgoing requests, computes its SHA-256 hash, and binds the token payload to it.

#### `Future<void> setDataHashInToken(String data)`
Manually sets binding data for subsequent token fetches. Do not mix manual binding with automatic header binding.

#### `void setUseApproovStatusIfNoToken(bool shouldUse)`
When enabled, injects the token fetch status as a fallback header value if no token is available and the mutator allows the request to proceed.

---

### Request Exclusion and Substitution

#### `void addExclusionURLRegex(String urlRegex)`
Registers a regular expression to exclude matching request URLs from Approov token injection, trace headers, message signing, and secret substitutions. Pinning checks are still applied to excluded hosts.

#### `void removeExclusionURLRegex(String urlRegex)`
Removes a previously registered exclusion regular expression.

#### `void addSubstitutionHeader(String header, String? requiredPrefix)`
Registers a header name and optional prefix for secure string substitution. The value is extracted, looked up against the secure string cache, and replaced in transit.

#### `void removeSubstitutionHeader(String header)`
Removes a registered substitution header.

#### `void addSubstitutionQueryParam(String key)`
Registers a query parameter key for secure string substitution.

#### `void removeSubstitutionQueryParam(String key)`
Removes a registered query parameter key.

---

### Attestation and Token Fetch APIs

#### `Future<void> precheck()`
Performs a development-time attestation precheck. Do not call this on every production app launch.

#### `Future<String> getDeviceID()`
Returns the unique Approov device ID for the current app installation.

#### `Future<String> getLastARC()`
Returns the last Attestation Response Code (ARC) received from the Approov cloud.

#### `Future<String> fetchToken(String url)`
Fetches an Approov token for a specific URL host. Returned tokens must never be cached by the caller.

#### `Future<String?> fetchSecureString(String key, String? newDef)`
Fetches, defines, or deletes a secure string for a given key.

#### `Future<String> fetchCustomJWT(String payload)`
Fetches a custom JWT token containing the claims defined in the JSON payload string.

---

### Message Signing

#### `void enableMessageSigning({SignatureParametersFactory? defaultFactory, Map<String, SignatureParametersFactory>? hostFactories})`
Enables automatic message signing for outgoing requests using HTTP Message Signatures.
- **`defaultFactory`**: Configuration for default signature parameters.
- **`hostFactories`**: Overrides signature parameters for specific hosts.

#### `void disableMessageSigning()`
Disables automatic message signing.

#### `Future<String> getAccountMessageSignature(String message)`
Returns a signature using the account message-signing key.

#### `Future<String> getInstallMessageSignature(String message)`
Returns a signature using the install message-signing key.

---

### Custom Mutators

#### `void setServiceMutator(ApproovServiceMutator? mutator)`
Registers a custom mutator to override default fail-closed behavior. Pass `null` to restore the default mutator.

#### `ApproovServiceMutator getServiceMutator()`
Returns the active mutator implementation.

---

## `ApproovDioHttp2Adapter`

Implements Dio's `HttpClientAdapter` to handle HTTP/2 request interception and certificate pinning.

```dart
ApproovDioHttp2Adapter({
  ApproovTransportCore? core,
  ApproovHttp2FallbackPolicy fallbackPolicy,
  ApproovRedirectPolicy redirectPolicy,
  ApproovBodySigningPolicy bodySigningPolicy,
  int maxBodyBytesForSigning,
  Duration idleTimeout,
  Duration handshakeTimeout,
});
```

### Configurable Policies

#### `ApproovHttp2FallbackPolicy`
- **`protectedHttp1`**: Falls back to a pinned HTTP/1.1 path if HTTP/2 is negotiated unsuccessfully (default).
- **`failIfHttp2Unavailable`**: Aborts the request with a connection error if HTTP/2 is unavailable.

#### `ApproovRedirectPolicy`
- **`manual`**: Disables automatic inner redirects to ensure Approov processing is re-run for each redirect target URL.

#### `ApproovBodySigningPolicy`
- **`bufferUpToLimit`**: Buffers and signs request bodies up to the limit (default).
- **`skipDigestForStreamingBodies`**: signs request path/headers without a body digest for streaming bodies.
- **`failIfBodyDigestRequiredAndStreaming`**: Rejects request if body digest is required but body is streaming.
