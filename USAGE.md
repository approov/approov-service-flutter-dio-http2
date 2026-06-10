# Usage

This document describes the features and functionality of the Approov Service for Flutter Dio HTTP/2. It provides details on how to interact with the service layer and customize its behavior to suit your application's needs.

## Basic Setup

Initialize the service once before creating protected Dio sessions:

```dart
import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:dio/dio.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  
  // Initialize the service layer
  await ApproovService.initialize("<enter-your-config-string-here>");
  
  // Configure logging verbosity (OFF, ERROR, WARNING, TRACE)
  ApproovService.setLoggingLevel(ApproovLogLevel.WARNING);
}
```

Then create and configure your `Dio` client:

```dart
final dio = Dio();
ApproovDioHttp2.install(
  dio,
  fallbackPolicy: ApproovHttp2FallbackPolicy.protectedHttp1,
);
```

## Token and Trace Headers

The default token header is `Approov-Token`. You can configure custom header names, prefixes, and trace ID headers:

```dart
// Use 'Authorization' header with 'Bearer ' prefix
ApproovService.setApproovHeader("Authorization", "Bearer ");

// Enable trace ID header emission
ApproovService.setApproovTraceIDHeader("X-Approov-TraceID");
```

For protected requests, the backend will see `Authorization: Bearer <token>` and `X-Approov-TraceID: <trace-id>` (if trace IDs are enabled by account policy).

For diagnostics, you can instruct the service layer to inject the token fetch status as a fallback header value when no token is available:

```dart
ApproovService.setUseApproovStatusIfNoToken(true);
```

If enabled, the configured header will receive fallback values like `NO_NETWORK`, `POOR_NETWORK`, or `MITM_DETECTED`.

## Token Binding

Token Binding binds the Approov token to a specific piece of request data, such as an authorization header or oauth token. The SDK hashes this value and embeds it as the `pay` claim in the attestation token.

### Automatic Request-Header Binding

Configure automatic binding on a named header (e.g., `Authorization`):

```dart
ApproovService.setBindingHeader("Authorization");
```

For subsequent requests, the service layer automatically reads the header value from the request, hashes it, and requests a bound token. The header itself remains untouched.

### Manual Binding

Use manual binding only when there is no suitable request header available:

```dart
ApproovService.setBindingHeader(""); // Disable automatic header binding
await ApproovService.setDataHashInToken("user-session-token");
```

Do not mix manual and automatic token binding. Keep the validation model consistent on your backend.

## Exclusions

Exclude URLs that must pass through without Approov request mutation (e.g., static assets, third-party analytics):

```dart
ApproovService.addExclusionURLRegex(r"^https://api\.example\.com/public/.*$");
```

Remove exclusions when no longer needed:

```dart
ApproovService.removeExclusionURLRegex(r"^https://api\.example\.com/public/.*$");
```

Exclusions skip token headers, trace headers, message signing, and secure string substitution. Note that pinning validation is still applied to excluded URLs if they belong to a protected host.

## Secure String Substitution

You can substitute placeholder keys in request headers or query parameters with secure secrets held in the Approov cloud.

### Header Substitution

Register a header name and an optional prefix for substitution:

```dart
ApproovService.addSubstitutionHeader("Api-Key", "approov:");

// Set the request header with the placeholder key prefixed by the required prefix
final response = await dio.get(
  "https://api.example.com/secure",
  options: Options(headers: {"Api-Key": "approov:prod-api-key"}),
);
```

The service layer looks up the secure string for key `prod-api-key` and replaces `"approov:prod-api-key"` with the actual secret value in transit.

### Query Parameter Substitution

Register a query parameter key for substitution:

```dart
ApproovService.addSubstitutionQueryParam("api_key");

// The query parameter value 'prod-api-key' will be treated as the key
final response = await dio.get("https://api.example.com/search?api_key=prod-api-key");
```

Remove substitutions when a flow no longer requires them:

```dart
ApproovService.removeSubstitutionHeader("Api-Key");
ApproovService.removeSubstitutionQueryParam("api_key");
```

## Direct Secure Strings and Custom JWT

Fetch a secure string directly:

```dart
// key: key to look up; newDef: optional value to define/delete
String? value = await ApproovService.fetchSecureString("prod-api-key", null);
```

Fetch a custom JWT for a custom JSON payload:

```dart
String payload = '{"sub":"user-123","scope":"orders:read"}';
String jwt = await ApproovService.fetchCustomJWT(payload);
```

Returned values should be used immediately and must never be cached.

## Development Precheck

Use `precheck` during development to confirm SDK wiring and account reachability:

```dart
try {
  await ApproovService.precheck();
  print("Approov precheck succeeded");
} catch (e) {
  print("Approov precheck failed: $e");
}
```

Do not call `precheck()` on every production app launch.

## Message Signing

It is possible to sign HTTP requests using Approov to ensure message integrity and authenticity.

Enable message signing by opting in:

```dart
// Configure message signing factories
ApproovService.enableMessageSigning();
```

By default, repeatable bodies (POST, PUT, PATCH) are hashed and included as a `Content-Digest` header in the message signature canonical representation. You can customize the body signing policy:

```dart
ApproovDioHttp2Adapter(
  bodySigningPolicy: ApproovBodySigningPolicy.bufferUpToLimit,
  maxBodyBytesForSigning: 1024 * 1024, // 1MB buffer limit
);
```

- **`bufferUpToLimit`**: Buffers and signs bodies up to the limit. Bodies larger than the limit are sent unsigned (without a digest) but still proceed.
- **`skipDigestForStreamingBodies`**: Skips the digest for all streaming bodies, signing only the request path and headers.
- **`failIfBodyDigestRequiredAndStreaming`**: Aggressively fails the request if body digest computation is required but the body is streaming.

Disable message signing:

```dart
ApproovService.disableMessageSigning();
```

Manual message signing is also available:

```dart
String? accountSig = await ApproovService.getAccountMessageSignature("message");
String? installSig = await ApproovService.getInstallMessageSignature("message");
```

## Telemetry & Rejection Logging

Obtain the Approov device ID and last Attestation Response Code (ARC) to log to your telemetry when a request fails or is rejected:

```dart
try {
  final response = await dio.get("https://api.example.com/data");
} on DioException catch (e) {
  if (e.response?.statusCode == 403) {
    String deviceId = await ApproovService.getDeviceID();
    String lastArc = await ApproovService.getLastARC();
    print("Request rejected. Device ID: $deviceId, ARC: $lastArc");
  }
}
```
