# Approov Service for Flutter Dio HTTP/2

This package adds [Approov](https://www.approov.io) to a Flutter app that uses [`Dio`](https://pub.dev/packages/dio) over HTTP/2 with [`dio_http2_adapter`](https://pub.dev/packages/dio_http2_adapter). You install the Approov adapter on your `Dio` instance. After you initialize the package, the adapter adds an Approov token to each request to your API domains. The token, a signed JWT, provides proof of attestation. Your backend checks it to decide whether to accept or reject the request.

The adapter also pins the TLS connection to each of your API domains. See [connection validation](ADVANCED.md#connection-validation).

## BEFORE YOU START

You need:

* an Approov account, trial or paid, and its account ID
* your API domains [added to Approov](https://docs.approov.io/getting-started/add-api-domains/). The package adds a token only to requests to these domains.

Optional features are in [ADVANCED.md](ADVANCED.md). Every method is in [REFERENCE.md](REFERENCE.md).

## ADDING THE DEPENDENCY

Add the package to your `pubspec.yaml`:

```yaml
dependencies:
  dio: ^5.9.0
  approov_service_flutter_dio_http2:
    git:
      url: https://github.com/approov/approov-service-flutter-dio-http2.git
      ref: 3.7.0
```

Then run:

```bash
flutter pub get
```

### Android

The package supports Android 6.0 (API level 23) and later. Set `minSdk` to 23 or more in `android/app/build.gradle`. The package adds the `INTERNET` and `ACCESS_NETWORK_STATE` permissions to your app manifest.

The Approov SDK sets `android:label` on its `<application>` element. If your app sets `android:label` to a text value, the build fails with `Manifest merger failed` on `application@label`. To prevent this, edit `android/app/src/main/AndroidManifest.xml`. Add `xmlns:tools="http://schemas.android.com/tools"` to the `<manifest>` element and `tools:replace="android:label"` to the `<application>` element:

```xml
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:tools="http://schemas.android.com/tools">
    <application
        android:label="your_app"
        tools:replace="android:label">
```

### iOS

The package supports iOS 12.0 and later.

With Swift Package Manager, you need to do nothing more.

With CocoaPods, add the Approov SDK pod from GitHub to the `Runner` target in `ios/Podfile`, and run `pod install`:

```ruby
target 'Runner' do
  use_frameworks!
  pod 'approov-ios-sdk', :git => 'https://github.com/approov/approov-ios-sdk.git', :tag => '3.7.0'

  flutter_install_all_ios_pods File.dirname(File.realpath(__FILE__))
end
```

## INITIALIZING

Initialize `ApproovService` once, when your app starts, with your Approov account ID. Your account ID is in your onboarding email. The Approov CLI also shows it with `approov sdk -getConfigString`.

```dart
import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:flutter/material.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await ApproovService.initialize("<your-approov-account-id>");
  } on ApproovException catch (e) {
    // the account ID was not accepted, so start without Approov protection (bypass mode)
    debugPrint("Approov initialize failed: $e");
    await ApproovService.initialize("");
  }
  runApp(const MyApp());
}
```

A request sent before `initialize` goes out without Approov protection. See [bypass initialization](ADVANCED.md#bypass-initialization).

## MAKING REQUESTS

Install the Approov adapter on each `Dio` instance that sends requests to your API domains:

```dart
import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:dio/dio.dart';

final dio = Dio();
ApproovDioHttp2.install(dio);

final response = await dio.get("https://api.example.com/v1/items");
```

`ApproovDioHttp2.install` sets `dio.httpClientAdapter` to an `ApproovDioHttp2Adapter`. The adapter adds the token, substitutes secure strings, signs requests and pins connections before it sends each request. For the adapter options, see [redirects and the HTTP/1 fallback](ADVANCED.md#redirects-and-the-http1-fallback) and [message signing](ADVANCED.md#message-signing). Your backend can check the install signature only if the Approov token carries the install public key. Turn that on for your account with `approov policy -setInstallPubKey on`. See [installation message signing](https://docs.approov.io/operations/message-signing/installation/).

When the package fails a request, Dio gives your app a `DioException` whose `error` is the `ApproovException`.

## CHECKING IT WORKS

Set `ApproovService.setLoggingLevel(ApproovLogLevel.DEBUG)` in a debug build. The log then shows the result of each token fetch. Before you add API domains, the result is `UNKNOWN_URL`. Your [metrics](https://docs.approov.io/operations/metrics-graphs/grafana-overview/) show the attestations of your app within a minute.

## NEXT STEPS

1. [Register your app's signing certificate](https://docs.approov.io/getting-started/add-app-signing-certificates/), so that your release builds pass attestation.
2. [Check tokens on your backend](https://docs.approov.io/getting-started/integrate-backend/), and signatures if you installed message signing. This is the step that protects your API.
3. [Go live](https://docs.approov.io/getting-started/go-live/). Monitor first, then let your backend reject requests without a valid token.

## UPGRADING FROM 3.5.x

Read the [changelog](CHANGELOG.md) for the full list of changes. Test your app and backend together.

### Code changes

* `setProceedOnNetworkFail` is removed. To go ahead on network failures, install `ApproovServiceMutator.ALWAYS_PROCEED` or call `setUseApproovStatusIfNoToken(true)`.
* `prefetch()` is removed. The SDK does the prefetch itself.
* `setApproovInterceptorExtensions` and `getApproovInterceptorExtensions` are removed. Use `setServiceMutator` and `getServiceMutator`.
* `fetchToken` throws on `NO_APPROOV_SERVICE`. It returns a token only on `SUCCESS`.
* An exception thrown by your request mutator hook, also an `ApproovException`, reaches your app as an `ApproovException` that names the hook. Its `error` field holds the original exception. A direct method hook, such as `handleFetchTokenResult`, still passes your `ApproovException` through unchanged.
* A switch over `ApproovLogLevel` must handle the new values `INFO` and `DEBUG`.

### Behaviour changes

* An API added with `-noApproovToken` (`UNPROTECTED_URL`) has no token header. Its secure strings are still substituted.
* A failed secure string fetch no longer fails the request. The status name replaces the key, such as `X-Api-Key: REJECTED`. A backend that checks the value must expect it.
* With CocoaPods, add the `approov-ios-sdk` line to your `Podfile`. See [iOS](#ios).
