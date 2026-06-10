# Migration

This package is for Dio users who need HTTP/2 transport while keeping the
Approov Flutter service API shape.

Existing setup:

```dart
await ApproovService.initialize('<initial-config>');
final client = ApproovHttpClient();
```

Dio HTTP/2 setup:

```dart
await ApproovService.initialize('<initial-config>');

final dio = Dio();
dio.httpClientAdapter = ApproovDioHttp2Adapter();
```

The service configuration remains the same:

- token header configuration,
- trace ID header configuration,
- binding header configuration,
- URL exclusions,
- secure string substitutions,
- message signing configuration,
- mutator configuration.

The transport behavior differs where Dio/HTTP/2 differs from `dart:io`:

- HTTP/2 headers are sent lowercase.
- Redirects are handled inside the adapter so each target URI is reprocessed.
- Streaming body signing requires an explicit body policy.
- HTTP/2 unavailable fallback is controlled by `ApproovHttp2FallbackPolicy`.

This package is independent from `approov_service_flutter_httpclient`, so apps
should use one package or the other for Approov service initialization.
