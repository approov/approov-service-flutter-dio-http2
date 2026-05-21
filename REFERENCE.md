# Reference

## `ApproovDioHttp2Adapter`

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

Implements Dio's `HttpClientAdapter`.

## `ApproovDioHttp2.install`

```dart
final adapter = ApproovDioHttp2.install(dio);
```

Creates an `ApproovDioHttp2Adapter`, assigns it to `dio.httpClientAdapter`, and
returns the adapter.

## `ApproovTransportCore`

Bridge interface required by the adapter:

```dart
abstract class ApproovTransportCore {
  Future<ApproovPreparedRequest> prepareTransportRequest(
    ApproovTransportRequest request,
  );

  Future<ApproovPinningConfig> preparePinningForUri(Uri uri);

  void invalidatePinningForHost(String host);

  int get currentConfigEpoch;
}
```

The default implementation throws until the existing Approov Flutter service
package exposes equivalent public hooks.

## Policies

`ApproovHttp2FallbackPolicy`:

- `protectedHttp1`
- `failIfHttp2Unavailable`

`ApproovRedirectPolicy`:

- `manual`

`ApproovBodySigningPolicy`:

- `skipDigestForStreamingBodies`
- `bufferUpToLimit`
- `failIfBodyDigestRequiredAndStreaming`
