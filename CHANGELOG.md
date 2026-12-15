# Changelog

All notable changes to this package are documented in this file.

The format is based on Keep a Changelog and this project adheres to Semantic Versioning.

## [3.7.0] - 2026-11-30

Entries marked **Breaking** need a source change. See [Upgrading from 3.5.x](README.md#upgrading-from-35x).

### Added
- `ApproovServiceMutator.CLOSE_FAILURE`, the default, and `ApproovServiceMutator.ALWAYS_PROCEED`, which never fails a request because of its token fetch. See [what happens by default](ADVANCED.md#what-happens-by-default).
- `ApproovDefaultMessageSigning`, the message signing service mutator. Its constructor gives a signer with no factory, and `ApproovDefaultMessageSigning.combined([decisions])` gives a signer that adds the install and the account signature. Install it with `setServiceMutator`. See [message signing](ADVANCED.md#message-signing).
- `SignatureParametersFactory.setUseInstallAndAccountMessageSigning()`, `getAlgs()`, `setAddApproovTraceIDHeader(bool)` and `generateCombinedFactory()`.
- `RequiredBodyDigestException` and `UnsupportedSignatureAlgorithmException`, the only signing failures that fail a request. The request fails with an `ApproovException` whose new `error` field holds one of them.
- `ApproovService.getServerAdjustedCurrentTimeMS()`, the current time corrected to the clock of the Approov servers. Signatures take `created` and `expires` from it. It throws `ApproovException` before `initialize` and in bypass mode, as `fetchToken` does.
- `ApproovService.setInstallAttributes(String)`.
- The names that all Approov packages use: `setTokenHeader`, `getTokenHeader`, `getTokenPrefix`, `setTraceIDHeader`, `getTraceIDHeader`, `isApproovServiceEnabled` and `isApproovProtectionEnabled`.
- **Breaking:** `ApproovLogLevel.INFO` and `ApproovLogLevel.DEBUG`, placed before `TRACE`. This changes the `index` of `TRACE`, and an exhaustive `switch` on `ApproovLogLevel` needs the new cases. The loggable token is logged at `DEBUG` only.
- `ApproovService.serviceLayerVersion`. The package sends `approov-service-flutter-dio-http2/3.7.0` to the SDK as a user property.
- Swift Package Manager support for iOS.

### Changed
- The package uses Approov SDK 3.7.0 on Android and iOS, where 3.5.0 used 3.5.3. A CocoaPods app adds the SDK pod from GitHub to its `Podfile`. See the [README](README.md#ios).
- The minimum versions are Android API level 23 and iOS 12.0.
- **Breaking:** `fetchToken` throws on `NO_APPROOV_SERVICE`. It returns a token only on `SUCCESS`.
- **Breaking:** An API added with `-noApproovToken` (`UNPROTECTED_URL`) has no token header. Its secure strings are still substituted.
- **Breaking:** A failed secure string fetch no longer fails the request. The status name replaces the key, such as `X-Api-Key: REJECTED`. `UNKNOWN_KEY` leaves the value as your app wrote it.
- **Breaking:** An exception thrown by your own code in a request mutator hook, also an `ApproovException`, becomes an `ApproovException` that names the hook. Its `error` field holds the original exception. The `CLOSE_FAILURE` decisions keep their 3.5.x exceptions. A direct method hook, such as `handleFetchTokenResult`, still passes your `ApproovException` through unchanged.
- A failed token fetch only affects requests to your Approov API domains. Requests to other hosts are sent unchanged.
- `NO_APPROOV_SERVICE` sends an empty token header. The trace ID header is sent whenever the SDK gives a trace ID, also an empty one.
- `setUseApproovStatusIfNoToken(true)` puts the status in the token header for each failure that goes ahead.
- A request that is not `https`, such as one with status `BAD_URL`, gets no secure string. When it goes ahead to one of your API domains, it has the token header (empty, or the status) and any trace header.
- A request that is not `https` or has status `BAD_URL` logs one warning for each substitution header and query parameter that has a placeholder. The warning gives the name and the reason, but not the value. A request with no placeholder logs no warning.
- The default logging level is now `INFO` (was `WARNING`).
- Each `initialize` that is not ignored resets the configuration to its defaults: headers, prefix, binding, substitutions, exclusions, the mutator, message signing and the last ARC. The logging level is kept. Configure after `initialize`.
- An invalid exclusion pattern is logged as an error.
- The default signing factories cover the trace ID header when the request carries it.
- A pinned HTTP/2 connection is not reused after the pins change. New requests open a connection with the new pins. A request that read its pins before the change reads them again before it is sent.
- A listed host with no pins and no managed trust roots logs one warning, as its connections use the OS trust.
- Secure strings are substituted only over `https`, with token fetch status `SUCCESS` or `UNPROTECTED_URL`.
- Query parameters are substituted only for your API domains and never into a query that a redirect `Location` sets. A redirect whose `Location` is empty or only a fragment keeps the query your app wrote, and its placeholders are substituted again. Only the value of the parameter changes.
- Substitution header names match without regard to case. Using one header for both token binding and substitution throws `ArgumentError`.
- `handleInterceptorProcessedRequest` is not called for a request sent untouched. The `ApproovRequestSnapshot` given to hooks has the real request headers.
- A request sent before `initialize` goes out without Approov protection, with one warning log. 3.5.0 threw an exception.
- Each request's token is bound to the binding header value of that request.
- Pins match without regard to host case and a trailing dot. `http://` requests are never probed or blocked. A host with no pins is never probed.
- `getLastARC()` makes no token fetch. It returns the ARC of the last fetch, or `""` after a failed fetch.
- Logged URLs and exception messages leave out the user info, query and fragment.
- Message signing signs the request as it is sent: no fragment, no explicit default port, `/` for an empty path and an IPv6 host in brackets. The `@query` component starts with `?`.
- A missing install or account signature is logged as a warning once per isolate, and a request sent unsigned as an error once per isolate. Later ones are logged at debug level.
- An install signature that is not canonical DER is left out of that request only.
- Each request that carries the token header is signed, also one that goes ahead with an empty token or the status in the token header.
- A certificate pin mismatch fails only that connection. Later requests on the same `Dio` work.
- A request with pinning always uses a connection with pinning. A request whose mutator turns pinning off uses its own connection.
- The HTTP/1 fallback uses one pinned client for each origin.
- A relative redirect `Location` is resolved against the URI your app wrote.
- A redirect to another origin removes the `authorization`, `www-authenticate`, `cookie`, `cookie2`, `proxy-authorization` and `proxy-authenticate` headers, as Dio's `Http2Adapter` does.
- Each redirect hop is prepared and pinned again, with the mutator of the first hop.
- `failIfBodyDigestRequiredAndStreaming` buffers up to `maxBodyBytesForSigning` and fails only a body over the limit. 3.5.0 failed each request with a body.

### Deprecated
- `setApproovHeader`, `setApproovTraceIDHeader`, `getApproovTraceIDHeader`, `getApproovTokenHeader` and `getApproovTokenPrefix`. Use `setTokenHeader`, `setTraceIDHeader`, `getTraceIDHeader`, `getTokenHeader` and `getTokenPrefix`.
- `getMessageSignature`. Use `getAccountMessageSignature`.
- `ApproovLogLevel.TRACE`. Use `DEBUG`, which does the same.

### Removed
- **Breaking:** `setProceedOnNetworkFail`. Use `ApproovServiceMutator.ALWAYS_PROCEED` or `setUseApproovStatusIfNoToken(true)`.
- **Breaking:** `prefetch()`. The SDK does the prefetch itself.
- **Breaking:** `setApproovInterceptorExtensions` and `getApproovInterceptorExtensions`. Use `setServiceMutator` and `getServiceMutator`.

## [3.5.0]

- Initial package structure.
- Added `ApproovDioHttp2Adapter`.
- Added `ApproovDioHttp2.install`.
- Added redirect, fallback, and body-signing policies.
- Added injectable `ApproovTransportCore` bridge for the required
  transport-neutral Approov hooks.
