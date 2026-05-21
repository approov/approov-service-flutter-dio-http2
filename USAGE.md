# Usage

Initialize Approov exactly as you do with the existing Flutter service package,
then install the Dio HTTP/2 adapter.

```dart
await ApproovService.initialize('<initial-config>');

final dio = Dio();
ApproovDioHttp2.install(
  dio,
  fallbackPolicy: ApproovHttp2FallbackPolicy.protectedHttp1,
);
```

The adapter:

- maps Dio `RequestOptions` into an Approov transport request,
- runs Approov request preparation,
- prepares pinning before HTTP/2 connection creation,
- sends the request through `dio_http2_adapter`,
- handles redirects manually so each redirected URI is reprocessed,
- optionally falls back to a protected HTTP/1.1 path if HTTP/2 is unavailable.

## Body Signing Policy

For streaming request bodies, choose an explicit policy:

```dart
ApproovDioHttp2Adapter(
  bodySigningPolicy: ApproovBodySigningPolicy.bufferUpToLimit,
  maxBodyBytesForSigning: 1024 * 1024,
);
```

`bufferUpToLimit` buffers bodies up to the configured limit for signing and
still replays larger bodies to the network while marking them as streaming for
the Approov core.

## Redirects

`ApproovRedirectPolicy.manual` is the v1 redirect mode. It disables inner
automatic redirect handling and re-runs Approov processing for each redirect
target.

## HTTP/1.1 Fallback

`ApproovHttp2FallbackPolicy.protectedHttp1` is the default. It retries an
already prepared request through a pinned HTTP/1.1 adapter when ALPN does not
negotiate HTTP/2.

Use `failIfHttp2Unavailable` when HTTP/2 is mandatory.
