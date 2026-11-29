import 'dart:async';
import 'dart:typed_data';

import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() {
    ApproovService.setServiceMutator(null);
    ApproovService.setLoggingLevel(ApproovLogLevel.WARNING);
    ApproovService.setUseApproovStatusIfNoToken(false);
  });

  test('setServiceMutator updates active mutator', () {
    final custom = _RecordingMutator();
    ApproovService.setServiceMutator(custom);
    expect(ApproovService.getServiceMutator(), same(custom));

    ApproovService.setServiceMutator(null);
    expect(ApproovService.getServiceMutator(),
        same(ApproovServiceMutator.DEFAULT));
  });

  test('default mutator throws rejection for precheck rejected', () {
    final mutator = ApproovServiceMutator.DEFAULT;
    expect(
      () => mutator
          .handlePrecheckResult(_result(ApproovTokenFetchStatus.REJECTED)),
      throwsA(isA<ApproovRejectionException>()),
    );
  });

  test('default mutator allows fetchToken success only', () {
    final mutator = ApproovServiceMutator.DEFAULT;
    expect(
      () => mutator
          .handleFetchTokenResult(_result(ApproovTokenFetchStatus.SUCCESS)),
      returnsNormally,
    );
    expect(
      () => mutator.handleFetchTokenResult(
          _result(ApproovTokenFetchStatus.NO_APPROOV_SERVICE)),
      throwsA(isA<ApproovException>()),
    );
    expect(
      () => mutator
          .handleFetchTokenResult(_result(ApproovTokenFetchStatus.NO_NETWORK)),
      throwsA(isA<ApproovNetworkException>()),
    );
  });

  test('fetchToken exception message has no query, user info or fragment', () {
    final result = ApproovTokenFetchResult(
      tokenFetchStatus: ApproovTokenFetchStatus.REJECTED,
      token: '',
      secureString: null,
      arc: '',
      rejectionReasons: '',
      isConfigChanged: false,
      isForceApplyPins: false,
      measurementConfig: Uint8List(0),
      loggableToken: '',
      traceID: null,
      requestURL: 'https://user:pw@api.example.com:8443/p?key=secret#frag',
      useApproovStatusIfNoToken: false,
    );
    expect(
      () => ApproovServiceMutator.DEFAULT.handleFetchTokenResult(result),
      throwsA(isA<ApproovException>().having((e) => e.cause, 'cause',
          'fetchToken for https://api.example.com:8443/p: REJECTED')),
    );
  });

  test('CLOSE_FAILURE is DEFAULT and the standard mutators are named', () {
    expect(ApproovServiceMutator.CLOSE_FAILURE,
        same(ApproovServiceMutator.DEFAULT));
    expect(ApproovServiceMutator.CLOSE_FAILURE.toString(),
        'ApproovServiceMutator.CLOSE_FAILURE');
    expect(ApproovServiceMutator.ALWAYS_PROCEED.toString(),
        'ApproovServiceMutator.ALWAYS_PROCEED');
    expect(ApproovService.getServiceMutator(),
        same(ApproovServiceMutator.CLOSE_FAILURE));
  });

  test('ALWAYS_PROCEED token decisions', () {
    final mutator = ApproovServiceMutator.ALWAYS_PROCEED;
    for (final status in ApproovTokenFetchStatus.values) {
      final expected = (status != ApproovTokenFetchStatus.UNKNOWN_URL) &&
          (status != ApproovTokenFetchStatus.UNPROTECTED_URL);
      expect(
          mutator.handleInterceptorFetchTokenResult(
              _result(status), 'https://api.example.com'),
          expected,
          reason: status.name);
      expect(
          mutator.handleInterceptorHeaderSubstitutionResult(
              _result(status), 'Api-Key'),
          status == ApproovTokenFetchStatus.SUCCESS,
          reason: status.name);
      expect(
          mutator.handleInterceptorQueryParamSubstitutionResult(
              _result(status), 'api_key'),
          status == ApproovTokenFetchStatus.SUCCESS,
          reason: status.name);
    }
  });

  test(
      'default mutator token callback handles network and unprotected statuses',
      () {
    final mutator = ApproovServiceMutator.DEFAULT;
    expect(
      mutator.handleInterceptorFetchTokenResult(
          _result(ApproovTokenFetchStatus.SUCCESS), 'https://api.example.com'),
      isTrue,
    );
    expect(
      mutator.handleInterceptorFetchTokenResult(
          _result(ApproovTokenFetchStatus.UNPROTECTED_URL),
          'https://api.example.com'),
      isFalse,
    );
    expect(
      () => mutator.handleInterceptorFetchTokenResult(
          _result(ApproovTokenFetchStatus.NO_NETWORK),
          'https://api.example.com'),
      throwsA(isA<ApproovNetworkException>()),
    );
    expect(
      () => mutator.handleInterceptorFetchTokenResult(
          _result(ApproovTokenFetchStatus.REJECTED),
          'https://api.example.com'),
      throwsA(isA<ApproovException>()),
    );
    expect(
      () => mutator.handleInterceptorFetchTokenResult(
          _result(ApproovTokenFetchStatus.NOT_INITIALIZED),
          'https://api.example.com'),
      throwsA(isA<ApproovException>()),
    );
    expect(
      mutator.handleInterceptorFetchTokenResult(
          _result(ApproovTokenFetchStatus.NO_APPROOV_SERVICE),
          'https://api.example.com'),
      isTrue,
    );
    expect(
      mutator.handleInterceptorFetchTokenResult(
          _result(ApproovTokenFetchStatus.UNKNOWN_URL),
          'https://api.example.com'),
      isFalse,
    );
    expect(
      mutator.handleInterceptorFetchTokenResult(
          _result(ApproovTokenFetchStatus.NO_NETWORK,
              useApproovStatusIfNoToken: true),
          'https://api.example.com'),
      isTrue,
    );
    expect(
      mutator.handleInterceptorFetchTokenResult(
          _result(ApproovTokenFetchStatus.POOR_NETWORK,
              useApproovStatusIfNoToken: true),
          'https://api.example.com'),
      isTrue,
    );
    expect(
      mutator.handleInterceptorFetchTokenResult(
          _result(ApproovTokenFetchStatus.MITM_DETECTED,
              useApproovStatusIfNoToken: true),
          'https://api.example.com'),
      isTrue,
    );
    expect(
      mutator.handleInterceptorFetchTokenResult(
          _result(ApproovTokenFetchStatus.NO_APPROOV_SERVICE,
              useApproovStatusIfNoToken: true),
          'https://api.example.com'),
      isTrue,
    );
  });

  test('default mutator handles header and query substitution statuses', () {
    final mutator = ApproovServiceMutator.DEFAULT;
    expect(
      mutator.handleInterceptorHeaderSubstitutionResult(
          _result(ApproovTokenFetchStatus.SUCCESS), 'Authorization'),
      isTrue,
    );
    expect(
      mutator.handleInterceptorHeaderSubstitutionResult(
          _result(ApproovTokenFetchStatus.UNKNOWN_KEY), 'Authorization'),
      isFalse,
    );
    expect(
      mutator.handleInterceptorQueryParamSubstitutionResult(
          _result(ApproovTokenFetchStatus.UNKNOWN_KEY), 'api_key'),
      isFalse,
    );
    for (final status in [
      ApproovTokenFetchStatus.REJECTED,
      ApproovTokenFetchStatus.NO_NETWORK,
      ApproovTokenFetchStatus.INTERNAL_ERROR,
    ]) {
      expect(
          mutator.handleInterceptorHeaderSubstitutionResult(
              _result(status), 'Authorization'),
          isFalse);
      expect(
          mutator.handleInterceptorQueryParamSubstitutionResult(
              _result(status), 'api_key'),
          isFalse);
    }
  });

  test('mutator methods can be async', () async {
    final mutator = _RecordingMutator();
    await mutator
        .handleFetchTokenResult(_result(ApproovTokenFetchStatus.SUCCESS));
    expect(mutator.called, isTrue);
  });

  test('setLoggingLevel updates active level', () {
    expect(ApproovService.getLoggingLevel(), ApproovLogLevel.WARNING);

    ApproovService.setLoggingLevel(ApproovLogLevel.DEBUG);
    expect(ApproovService.getLoggingLevel(), ApproovLogLevel.DEBUG);

    ApproovService.setLoggingLevel(ApproovLogLevel.INFO);
    expect(ApproovService.getLoggingLevel(), ApproovLogLevel.INFO);

    // ignore: deprecated_member_use
    ApproovService.setLoggingLevel(ApproovLogLevel.TRACE);
    // ignore: deprecated_member_use
    expect(ApproovService.getLoggingLevel(), ApproovLogLevel.TRACE);

    ApproovService.setLoggingLevel(ApproovLogLevel.ERROR);
    expect(ApproovService.getLoggingLevel(), ApproovLogLevel.ERROR);

    ApproovService.setLoggingLevel(ApproovLogLevel.OFF);
    expect(ApproovService.getLoggingLevel(), ApproovLogLevel.OFF);
  });

  test('setUseApproovStatusIfNoToken updates active value', () {
    expect(ApproovService.getUseApproovStatusIfNoToken(), isFalse);
    ApproovService.setUseApproovStatusIfNoToken(true);
    expect(ApproovService.getUseApproovStatusIfNoToken(), isTrue);
    ApproovService.setUseApproovStatusIfNoToken(false);
    expect(ApproovService.getUseApproovStatusIfNoToken(), isFalse);
  });
}

class _RecordingMutator extends ApproovServiceMutator {
  bool called = false;

  @override
  FutureOr<void> handleFetchTokenResult(
      ApproovTokenFetchResult approovResults) async {
    await Future<void>.delayed(const Duration(milliseconds: 1));
    called = true;
  }
}

ApproovTokenFetchResult _result(
  ApproovTokenFetchStatus status, {
  bool useApproovStatusIfNoToken = false,
}) {
  return ApproovTokenFetchResult(
    tokenFetchStatus: status,
    token: '',
    secureString: null,
    arc: 'arc',
    rejectionReasons: 'reasons',
    isConfigChanged: false,
    isForceApplyPins: false,
    measurementConfig: Uint8List(0),
    loggableToken: '',
    traceID: '',
    requestURL: 'https://api.example.com',
    useApproovStatusIfNoToken: useApproovStatusIfNoToken,
  );
}
