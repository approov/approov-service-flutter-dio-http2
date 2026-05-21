# Approov Dio HTTP/2 Shapes Example

This example exercises the public Approov Shapes API through
`ApproovDioHttp2Adapter`.

It runs three checks:

- `GET https://shapes.approov.io/v1/hello` for basic connectivity.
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
--approov-shapes-api-key=yXClypapWNHIifHUWmBIyPFAm
--approov-message-signing-mode=install
```

The app prints a single summary line without token or signature material:

```text
APPROOV_DIO_HTTP2_SHAPES_RESULT: PASS
```
