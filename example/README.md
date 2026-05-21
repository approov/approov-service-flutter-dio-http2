# Approov Dio HTTP/2 Shapes Example

This example exercises the public Approov Shapes API through
`ApproovDioHttp2Adapter`.

It runs eight checks:

- Direct service APIs: `fetchToken` for the echo URL and `getPins` for
  `httpbin.org` and `shapes.approov.io`.
- `GET https://shapes.approov.io/v1/hello` for basic connectivity.
- `POST https://httpbin.org/anything` with an automatically injected
  `Approov-Token`, verifying the echoed method header and JSON body without
  printing token material.
- The same httpbin echo request with automatic HTTP message signing enabled,
  verifying echoed `Approov-Token`, `Signature`, `Signature-Input`, and debug
  `Signature-Base-Digest` headers without printing their values.
- A custom-header echo request that changes the token header to
  `Authorization: Bearer ...`, adds a custom trace header, applies a binding
  header, and verifies all non-secret values are echoed back by httpbin.
- A URL-exclusion echo request that verifies a protected domain can be excluded
  from token and trace-header mutation.
- `GET https://shapes.approov.io/v3/shapes` with the public Shapes API key and
  an automatically injected `Approov-Token`.
- The same protected Shapes request with automatic HTTP message signing enabled.
  A test mutator verifies that `Approov-Token`, `Signature`, `Signature-Input`,
  and debug `Signature-Base-Digest` headers were added before the request is
  sent.

The Shapes request uses the same public API key shown in
`approov/quickstart-flutter-httpclient`:

```dart
const apiKey = 'yXClypapWNHIifHUWmBIyPFAm';
```

## Running

Pass your Approov config and, for simulator/emulator testing, a development key
as Dart defines:

```sh
flutter run \
  --dart-define=APPROOV_CONFIG='<initial-config>' \
  --dart-define=APPROOV_DEV_KEY='<development-key>'
```

Optional overrides:

```sh
flutter run \
  --dart-define=APPROOV_CONFIG='<initial-config>' \
  --dart-define=APPROOV_DEV_KEY='<development-key>' \
  --dart-define=APPROOV_SHAPES_URL='https://shapes.approov.io/v3/shapes' \
  --dart-define=APPROOV_ECHO_URL='https://httpbin.org/anything' \
  --dart-define=APPROOV_SHAPES_API_KEY='yXClypapWNHIifHUWmBIyPFAm' \
  --dart-define=APPROOV_MESSAGE_SIGNING_MODE='install'
```

`APPROOV_MESSAGE_SIGNING_MODE` may be `install` or `account`. The default is
`install`.

The same values may also be supplied as environment variables or launch
arguments:

```sh
--approov-config=<initial-config>
--approov-dev-key=<development-key>
--approov-shapes-url=https://shapes.approov.io/v3/shapes
--approov-echo-url=https://httpbin.org/anything
--approov-shapes-api-key=yXClypapWNHIifHUWmBIyPFAm
--approov-message-signing-mode=install
```

The app prints a single summary line without token or signature material:

```text
APPROOV_DIO_HTTP2_SHAPES_RESULT: PASS
```
