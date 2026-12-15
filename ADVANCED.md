# Advanced Options

The `approov_service_flutter_dio_http2` package works through the `ApproovDioHttp2Adapter` that you install on a `Dio` instance. After you call `ApproovService.initialize` with your account ID, the adapter adds an Approov token to each request to your API domains. The token is a signed JWT that provides proof of attestation, which your backend can check.

A standard integration needs nothing from this document. You add the dependency, initialize, and install the adapter, as the [README](README.md) shows. The options below change the defaults. You can find every method used in this document in [REFERENCE.md](REFERENCE.md).

## What each request carries

What the package adds to a request depends on the kind of host and on the result of the token fetch for the request:

| Request goes to | Token fetch status | What the package adds |
| :--- | :--- | :--- |
| an API domain you added to Approov | `SUCCESS` | the token header, and the trace header when the SDK gives a trace ID. Your secure strings, or the status of each one that could not be fetched. The signatures, if you install [message signing](#message-signing). A pinned connection. |
| a secrets-only API domain, added with `approov api -add <domain> -noApproovToken` | `UNPROTECTED_URL` | your secure strings, or the status of each one that could not be fetched. A pinned connection. No token or trace header, and no signatures. |
| a host that you did not add to Approov | `UNKNOWN_URL` | nothing. The connection uses the device trust store only. |
| an API domain you added to Approov | a failure status | depends on the [service mutator](#what-happens-by-default) |
| a host that you did not add to Approov | a failure status | nothing. The request is sent unchanged. |

Your API domains are the hosts in the pin set of your Approov configuration.

The headers your backend can receive:

* `Approov-Token` carries the Approov token. After a failed token fetch that the mutator lets go ahead, it holds an empty token after any prefix. With `setUseApproovStatusIfNoToken(true)` it holds the status name.
* `Approov-TraceID` carries the trace ID whenever the SDK gives one, also an empty one. It is an optional debug header.
* `Signature` and `Signature-Input` carry the signatures, if you install [message signing](#message-signing).

HTTP/2 sends header names in lowercase.

## What happens by default

For each request that it processes, the package fetches an Approov token for the request URL. Then it applies the decisions of the installed service mutator. The package does not process a request before `initialize`, in [bypass mode](#bypass-initialization), or to an [excluded URL](#excluding-urls).

The package gives you these standard mutators:

* `ApproovServiceMutator.CLOSE_FAILURE` is the default. A failed token fetch to one of your API domains fails the request in the app, with the same exception types as 3.5.x.
* `ApproovServiceMutator.ALWAYS_PROCEED` never fails a request because of its token fetch. The request is sent and your backend decides.
* `ApproovServiceMutator.DEFAULT` is the same object as `CLOSE_FAILURE`. `setServiceMutator(null)` puts it back, and so does each `initialize` that succeeds.

To always proceed:

```dart
ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
```

| Token fetch status | `CLOSE_FAILURE` (default) | `ALWAYS_PROCEED` |
| :--- | :--- | :--- |
| `SUCCESS` | proceeds with the token, any trace header, the secure strings and any signatures | same |
| `UNPROTECTED_URL` | proceeds with the secure strings only, no token or trace header | same |
| `UNKNOWN_URL` | proceeds unchanged | same |
| `NO_APPROOV_SERVICE` | proceeds with an empty token header (or the status), any trace header and no secure strings | same |
| `NO_NETWORK`, `POOR_NETWORK`, `MITM_DETECTED` | fails with `ApproovNetworkException`, which your app can retry. With `setUseApproovStatusIfNoToken(true)` it proceeds with the status in the token header | proceeds with an empty token header (or the status), any trace header and no secure strings |
| `BAD_URL`, the status for a URL that is not `https` | fails with `ApproovException` | proceeds with an empty token header (or the status), any trace header and no secure strings |
| any other status, such as `REJECTED` or `INTERNAL_ERROR` | fails with `ApproovException` | proceeds with an empty token header (or the status), any trace header and no secure strings |

This table applies to your API domains only. A failed token fetch for any other host sends the request unchanged under both standard mutators.

When the package fails a request, Dio gives your app a `DioException`. Its `error` is the `ApproovException`.

Under both mutators, these still fail the request:

* a connection that fails the [pinning check](#connection-validation)
* an abort that your own mutator asks for
* a [message signing configuration error](#message-signing)

## Message signing

Message signing adds HTTP message signatures (RFC 9421) to a request. It is **off unless you install it**.

### Install the signer

`ApproovDefaultMessageSigning.combined()` gives a signer that adds two signatures to each request that carries the Approov token header:

* `install`, an `ecdsa-p256-sha256` signature with a key unique to the app installation
* `account`, an `hmac-sha256` signature with the account key that the SDK receives when the app passes attestation

```dart
await ApproovService.initialize("<your-approov-account-id>");
ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined());
```

The signer is a service mutator. It makes the decisions of the mutator that you give to `combined`, or `CLOSE_FAILURE` if you give none. To sign and always proceed:

```dart
ApproovService.setServiceMutator(
    ApproovDefaultMessageSigning.combined(ApproovServiceMutator.ALWAYS_PROCEED));
```

Installing another mutator, `setServiceMutator(null)` or a successful `initialize` removes the signer. So install it after each `initialize`.

The package signs each request that carries the token header. A request can go ahead after a failed token fetch, with an empty token or the status in the token header. The package signs that request too, so that your backend can verify that the status came from a genuine installation. A request with no token header, such as an `UNPROTECTED_URL` request, is not signed.

Your backend can check the install signature only if the Approov token carries the install public key. Turn that on for your account with `approov policy -setInstallPubKey on`. See [installation message signing](https://docs.approov.io/operations/message-signing/installation/) and [account message signing](https://docs.approov.io/operations/message-signing/account/).

### Factories

A `SignatureParametersFactory` sets what each signature covers. `combined()` uses `SignatureParametersFactory.generateCombinedFactory()`, which is `generateDefaultFactory().setUseInstallAndAccountMessageSigning()`. The default factory covers:

* `@method` and `@target-uri`
* the token header
* `authorization`, `content-length` and `content-type` when the request has them
* a SHA-256 `content-digest` of the body when the package can calculate it
* `created`, and `expires` 15 seconds later

To use another factory, set it on the signer. You can also set a factory for one host:

```dart
final signer = ApproovDefaultMessageSigning.combined()
  ..setDefaultFactory(SignatureParametersFactory.generateCombinedFactory()
      .addOptionalHeaders(["x-request-id"]))
  ..putHostFactory("api.example.com",
      SignatureParametersFactory.generateDefaultFactory().setUseAccountMessageSigning());
ApproovService.setServiceMutator(signer);
```

A factory produces one of these:

* `setUseInstallMessageSigning()`: the install signature only. `generateDefaultFactory()` starts in this state.
* `setUseAccountMessageSigning()`: the account signature only. A new `SignatureParametersFactory()` starts in this state.
* `setUseInstallAndAccountMessageSigning()`: both, as members of the same `Signature` and `Signature-Input` headers, over the same covered components.

The default factories cover the trace ID header when the request carries it. To leave it out, call `setAddApproovTraceIDHeader(false)` on the factory.

### enableMessageSigning

`ApproovService.enableMessageSigning(defaultFactory: ..., hostFactories: ...)` works as in 3.5.x. Without a `defaultFactory` it uses `generateDefaultFactory()`, which gives the install signature only. `disableMessageSigning()` turns it off. Use `enableMessageSigning` or the signer, not both.

### Body digest

The package calculates `content-digest` from the request body. The adapter option `bodySigningPolicy` controls a streaming body:

* `bufferUpToLimit` (default): the adapter buffers up to `maxBodyBytesForSigning` bytes (1 MB by default). A larger body is sent without a digest.
* `skipDigestForStreamingBodies`: a streaming body never has a digest.
* `failIfBodyDigestRequiredAndStreaming`: the adapter buffers up to the limit. A body over the limit fails the request.

To make the digest required, call `setBodyDigestConfig("sha-256", required: true)` on the factory. A request whose digest the package cannot calculate then fails (see [Signing failures](#signing-failures)).

### Signing failures

Only two signing failures fail a request:

* `RequiredBodyDigestException`: a required body digest cannot be calculated.
* `UnsupportedSignatureAlgorithmException`: a factory sets an algorithm that the package does not support.

Dio gives your app a `DioException` whose `error` is an `ApproovException`. The `error` of that `ApproovException` is the `RequiredBodyDigestException` or `UnsupportedSignatureAlgorithmException`.

For each other failure, the package leaves out the signature that it cannot produce. The request goes ahead with the other signature, or unsigned. The package logs a missing install or account signature as a warning, and a request sent unsigned as an error. It logs each of these once per isolate, and later ones at debug level.

### Time

The `created` and `expires` parameters come from `ApproovService.getServerAdjustedCurrentTimeMS()`. This is the device time corrected to the clock of the Approov servers. If the SDK gives no time, the signature uses the device time and the package logs one warning.

### What is signed

The package signs the request as it is sent: without the fragment, without an explicit default port (`:443` for `https`, `:80` for `http`), and with `/` for an empty path. An IPv6 host is in brackets. The `@query` component starts with `?`.

### Differences from the OkHttp package

* The missing signature logs are once per isolate, not once per process.
* `getInstallMessageSignature` returns the raw 64-byte `r||s` signature in base64. The OkHttp package returns DER.

## Header names

By default, the token goes in `Approov-Token` with no prefix, and the trace ID goes in `Approov-TraceID`:

```dart
ApproovService.setTokenHeader("Authorization", "Bearer ");
ApproovService.setTraceIDHeader(null); // null turns the trace header off
```

## Bypass initialization

Initialize with an empty string to start the package in bypass mode:

```dart
await ApproovService.initialize("");
```

In bypass mode `isApproovServiceEnabled()` is `true` and `isApproovProtectionEnabled()` is `false`. Requests go out without Approov processing and without Approov pinning. The methods that call the SDK throw `ApproovException`.

A later `initialize` with your account ID turns on protection. After protection is on, the package ignores an `initialize` with an empty string.

Before any `initialize`, requests go out without Approov protection, and the package logs one warning. If `initialize` is in progress, requests wait for it to complete.

## Initialize, then configure

Call `initialize` once, when your app starts. Then make your configuration calls. A setting applies to requests sent after you make it.

Each `initialize` that succeeds resets the configuration to its defaults: the token and trace headers, the token prefix, `setUseApproovStatusIfNoToken`, the binding header, the substitutions, the exclusions, the `DEFAULT` service mutator (which removes a signer), message signing and the last ARC. Only the logging level stays. If you call `initialize` again, make all your configuration calls again after it.

## Token binding

[Token binding](https://docs.approov.io/backend-integration/token-binding/) ties the token to the value of a request header, such as an OAuth `Authorization` header:

```dart
ApproovService.setBindingHeader("Authorization");
```

The package binds each request's token to the value of that header on the request. This is also true when your app sends requests with different values at the same time.

To bind to a value that is not in a header, call `setDataHashInToken(data)`. Do not use the two methods together.

## Secure strings

[Secure strings](https://docs.approov.io/backend-integration/secure-strings/) remove API keys and other secrets from your app. You put a key in a request header or query parameter. The package replaces it with the secure string before the request is sent:

```dart
ApproovService.addSubstitutionHeader("X-Api-Key", null);        // the whole value is the key
ApproovService.addSubstitutionHeader("Authorization", "Bearer "); // the value after the prefix is the key
ApproovService.addSubstitutionQueryParam("api_key");
```

The rules:

* The package substitutes only over `https`, and only when the token fetch status is `SUCCESS` or `UNPROTECTED_URL`.
* If the secure string fetch fails, the status name replaces the key, after any prefix, for example `X-Api-Key: REJECTED`. The request goes ahead.
* `UNKNOWN_KEY` means that no secure string has that key, or that the value cannot be decrypted. The status name replaces the key, as for any other failure.
* The package substitutes query parameters only for your API domains. It never substitutes into a query that a redirect `Location` sets. A redirect whose `Location` is empty or only a fragment keeps the query you wrote, and the package substitutes its placeholders again. The package changes only the value of the parameter. The rest of the query stays as you wrote it.
* Header names match without regard to case. A header cannot be both a binding header and a substitution header. The second call throws `ArgumentError`.

You can also fetch a secure string, or a custom JWT, directly:

```dart
final String? value = await ApproovService.fetchSecureString("api-key-name", null);
final String jwt = await ApproovService.fetchCustomJWT('{"sub":"user-123"}');
```

Do not cache the values that these methods return.

## Excluding URLs

A request whose URL matches an exclusion regular expression has no token, secure strings or signature added. The package compares the expression with the full URL:

```dart
ApproovService.addExclusionURLRegex(r"^https://api\.example\.com/health.*");
```

Pinning still applies to an excluded request to one of your API domains.

## Connection validation

The adapter pins each `https` connection to your API domains, with the pins from your Approov configuration. The adapter does not probe a host that has no pins.

* The adapter checks the pins when it makes an HTTP/2 connection, not for each request.
* A request with pinning and a request without pinning use separate connections, also to the same host. A request with pinning never uses a connection that was made without pinning. If the adapter has no pins ready for a new connection, the connection fails and the next request prepares the pins again.
* The adapter reads the trust anchors from a separate native certificate probe connection.
* A pin mismatch fails only that connection. Later requests on the same `Dio` to that host and to other hosts work.
* After a pin update, new requests use new connections with the new pins. A request that is already in progress on a connection with the old pins completes on that connection. No new request uses that connection.
* The adapter does not probe or block `http://` requests.

## Redirects and the HTTP/1 fallback

The adapter follows redirects itself (`redirectPolicy: ApproovRedirectPolicy.manual`), as Dio's `followRedirects` and `maxRedirects` allow:

* Each redirect hop is prepared and pinned again, with the mutator of the first hop.
* A relative `Location` is resolved against the URI that your app wrote.
* A redirect to another origin removes the `authorization`, `www-authenticate`, `cookie`, `cookie2`, `proxy-authorization` and `proxy-authenticate` headers, as Dio's `Http2Adapter` does.
* A 307 or 308 redirect sends the body again only if the adapter buffered it. A streaming body over the buffer limit fails the redirect.

If the server does not negotiate HTTP/2, `fallbackPolicy` decides what to do:

* `protectedHttp1` (default): the adapter sends the request over a pinned HTTP/1.1 connection. It uses one pinned client for each origin.
* `failIfHttp2Unavailable`: the request fails with a `DioException`.

## Service mutators

A service mutator, an `ApproovServiceMutator`, holds the decisions of the package. To change a decision, extend `ApproovServiceMutator` and override only the hooks that you need:

```dart
import 'dart:async';

class MyMutator extends ApproovServiceMutator {
  @override
  FutureOr<bool> handleInterceptorFetchTokenResult(ApproovTokenFetchResult approovResults, String url) {
    return ApproovServiceMutator.ALWAYS_PROCEED.handleInterceptorFetchTokenResult(approovResults, url);
  }
}

ApproovService.setServiceMutator(MyMutator());
```

| Hook | Decides |
| :--- | :--- |
| `handleInterceptorShouldProcessRequest` | if the package processes a request (by default, each request that is not excluded) |
| `handleInterceptorFetchTokenResult` | after the token fetch, if the request goes ahead with the token header, goes ahead without it, or fails |
| `handleInterceptorHeaderSubstitutionResult`, `handleInterceptorQueryParamSubstitutionResult` | if a secure string is substituted |
| `handleInterceptorProcessedRequest` | last changes to the request. The package does not call it for a request that it sends untouched |
| `handlePinningShouldProcessRequest` | if pinning applies to the connection |
| `handlePrecheckResult`, `handleFetchTokenResult`, `handleFetchSecureStringResult`, `handleFetchCustomJWTResult` | how the direct methods change a result into an exception |

To fail a request, a hook throws an exception. The request fails with an `ApproovException` whose message names the hook, and whose `error` field holds the exception that your hook threw. This also applies to an `ApproovException` that your hook throws, so do not rely on its subtype or identity. Two kinds of exception reach your app unchanged: the exceptions of the standard `CLOSE_FAILURE` decisions, and an `ApproovException` thrown by a direct method hook (`handlePrecheckResult`, `handleFetchTokenResult`, `handleFetchSecureStringResult`, `handleFetchCustomJWTResult`).

## Diagnostics

The package logs at `INFO` and above by default. To see the result of each token fetch, set the level to `DEBUG` in a debug build:

```dart
ApproovService.setLoggingLevel(ApproovLogLevel.DEBUG);
```

The levels are `OFF`, `ERROR`, `WARNING`, `INFO` and `DEBUG`. `TRACE` is deprecated and is the same as `DEBUG`. At `DEBUG` the package logs the [loggable token](https://docs.approov.io/core-concepts/approov-tokens/architecture-and-security/#loggable-tokens) of each request. Its `arc` claim tells why attestation gave that result. Logged URLs and exception messages do not include the user info, query or fragment.

To correlate a rejected request with your backend, read the device ID and the last Attestation Response Code:

```dart
try {
  await dio.get("https://api.example.com/v1/items");
} on DioException catch (e) {
  final deviceID = await ApproovService.getDeviceID();
  final arc = await ApproovService.getLastARC();
  print("request failed: ${e.message}, device $deviceID, ARC $arc");
}
```

`getLastARC()` returns the ARC of the last fetch. It does no fetch of its own, and it returns `""` after a failed fetch.

During development, `ApproovService.precheck()` tells you if the app passes attestation. Do not call it each time a production app starts.

## Dio limits

Dio over HTTP/2 cannot do all that the OkHttp package does:

* Pins are checked for each connection, not for each request (see [Connection validation](#connection-validation)).
* A 307 or 308 redirect with a streaming body over the buffer limit cannot be sent again.
* A body over `maxBodyBytesForSigning`, or any streaming body with `skipDigestForStreamingBodies`, has no `content-digest`. If the digest is required, the request fails (see [Signing failures](#signing-failures)).
* The package does not support WebSockets, because Dio cannot carry a WebSocket.

This package is separate from `approov_service_flutter_httpclient`. Use one of the two packages in an app, not both.
