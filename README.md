# Approov Service for Flutter Dio HTTP/2

Approov support for Flutter apps that use Dio with HTTP/2.

This package provides a Dio `HttpClientAdapter` that prepares each request
through Approov before sending it with `dio_http2_adapter`.

```dart
import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:dio/dio.dart';

Future<void> main() async {
  await ApproovService.initialize('<initial-config>');

  final dio = Dio();
  dio.httpClientAdapter = ApproovDioHttp2Adapter(
    fallbackPolicy: ApproovHttp2FallbackPolicy.protectedHttp1,
    redirectPolicy: ApproovRedirectPolicy.manual,
    bodySigningPolicy: ApproovBodySigningPolicy.bufferUpToLimit,
    maxBodyBytesForSigning: 1024 * 1024,
  );

  final response = await dio.get('https://api.example.com/v1/data');
  print(response.statusCode);
}
```

## Package Boundary

This is a standalone Flutter plugin for Dio HTTP/2. It does not depend on
`approov_service_flutter_httpclient` at runtime.

The Approov service layer, mutators, message signing, secure string
substitution, host certificate probing, and dynamic pinning logic are reused in
this repo so the Dio adapter can run the same request-processing flow locally.

## Why an Adapter

Dio interceptors are not enough for this integration. Approov request
processing must run at the transport boundary so redirects, pinning, body
signing, and HTTP/2 fallback can be handled consistently per attempted URI.

## Public API

- `ApproovDioHttp2Adapter implements HttpClientAdapter`
- `ApproovDioHttp2.install(Dio dio, ...)`
- `ApproovHttp2FallbackPolicy.failIfHttp2Unavailable`
- `ApproovHttp2FallbackPolicy.protectedHttp1`
- `ApproovRedirectPolicy.manual`
- `ApproovBodySigningPolicy.skipDigestForStreamingBodies`
- `ApproovBodySigningPolicy.bufferUpToLimit`
- `ApproovBodySigningPolicy.failIfBodyDigestRequiredAndStreaming`

This package also exports the local public service, mutator, and
message-signing APIs.

## Documentation

- [Usage](USAGE.md)
- [Reference](REFERENCE.md)
- [Migration](MIGRATION.md)
- [Troubleshooting](TROUBLESHOOTING.md)

## Platform Support

The package follows the Approov Flutter plugin support matrix: Android and iOS.
Although `dio_http2_adapter` supports additional Dart platforms, Approov
platform SDK access is provided by this package's Android/iOS plugin code.
