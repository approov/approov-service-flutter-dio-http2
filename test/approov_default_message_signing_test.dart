import 'dart:async';

import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:flutter_test/flutter_test.dart';

// RecordingDecisions records the hooks the signer forwards to it.
class RecordingDecisions extends ApproovServiceMutator {
  final List<String> calls = [];

  @override
  FutureOr<void> handlePrecheckResult(ApproovTokenFetchResult approovResults) {
    calls.add('precheck');
  }

  @override
  FutureOr<void> handleFetchTokenResult(ApproovTokenFetchResult approovResults) {
    calls.add('fetchToken');
  }

  @override
  FutureOr<void> handleFetchSecureStringResult(
      ApproovTokenFetchResult approovResults, String operation, String key) {
    calls.add('fetchSecureString');
  }

  @override
  FutureOr<void> handleFetchCustomJWTResult(
      ApproovTokenFetchResult approovResults) {
    calls.add('fetchCustomJWT');
  }

  @override
  FutureOr<bool> handleInterceptorShouldProcessRequest(
      ApproovRequestSnapshot request) {
    calls.add('shouldProcess');
    return false;
  }

  @override
  FutureOr<bool> handleInterceptorFetchTokenResult(
      ApproovTokenFetchResult approovResults, String url) {
    calls.add('tokenResult');
    return false;
  }

  @override
  FutureOr<bool> handleInterceptorHeaderSubstitutionResult(
      ApproovTokenFetchResult approovResults, String header) {
    calls.add('headerSubstitution');
    return false;
  }

  @override
  FutureOr<bool> handleInterceptorQueryParamSubstitutionResult(
      ApproovTokenFetchResult approovResults, String queryKey) {
    calls.add('querySubstitution');
    return false;
  }

  @override
  FutureOr<void> handleInterceptorProcessedRequest(
      dynamic request, ApproovRequestMutations changes) {
    calls.add('processed');
  }

  @override
  FutureOr<bool> handlePinningShouldProcessRequest(
      ApproovRequestSnapshot request) {
    calls.add('pinning');
    return false;
  }
}

ApproovTokenFetchResult result(String status) {
  return ApproovTokenFetchResult.fromTokenFetchResultMap(
      {'TokenFetchStatus': status});
}

void main() {
  final snapshot = ApproovRequestSnapshot(
    requestMethod: 'GET',
    uri: Uri.parse('https://api.example.com/p'),
    headers: const {},
    isURLExcluded: false,
  );

  test('every decision hook forwards to the decisions', () async {
    final decisions = RecordingDecisions();
    final signer = ApproovDefaultMessageSigning.combined(decisions);
    await signer.handlePrecheckResult(result('SUCCESS'));
    await signer.handleFetchTokenResult(result('SUCCESS'));
    await signer.handleFetchSecureStringResult(result('SUCCESS'), 'lookup', 'k');
    await signer.handleFetchCustomJWTResult(result('SUCCESS'));
    expect(await signer.handleInterceptorShouldProcessRequest(snapshot), isFalse);
    expect(await signer.handleInterceptorFetchTokenResult(result('SUCCESS'), 'u'),
        isFalse);
    expect(
        await signer.handleInterceptorHeaderSubstitutionResult(
            result('SUCCESS'), 'h'),
        isFalse);
    expect(
        await signer.handleInterceptorQueryParamSubstitutionResult(
            result('SUCCESS'), 'q'),
        isFalse);
    await signer.handleInterceptorProcessedRequest(
        Object(), ApproovRequestMutations());
    expect(await signer.handlePinningShouldProcessRequest(snapshot), isFalse);
    expect(decisions.calls, [
      'precheck',
      'fetchToken',
      'fetchSecureString',
      'fetchCustomJWT',
      'shouldProcess',
      'tokenResult',
      'headerSubstitution',
      'querySubstitution',
      'processed',
      'pinning',
    ]);
  });

  test('the unnamed signer makes the CLOSE_FAILURE decisions and signs nothing',
      () {
    final signer = ApproovDefaultMessageSigning();
    expect(
        signer.messageSigningForTesting
            .factoryFor(Uri.parse('https://api.example.com/')),
        isNull);
    expect(
        () => signer.handleInterceptorFetchTokenResult(
            result('NO_NETWORK'), 'https://api.example.com/'),
        throwsA(isA<ApproovNetworkException>()));
    expect(signer.toString(), 'ApproovDefaultMessageSigning');
  });

  test('combined signs install and account with CLOSE_FAILURE decisions', () {
    final signer = ApproovDefaultMessageSigning.combined();
    expect(
        () => signer.handleInterceptorFetchTokenResult(
            result('NO_NETWORK'), 'https://api.example.com/'),
        throwsA(isA<ApproovNetworkException>()));
    final factory = signer.messageSigningForTesting
        .factoryFor(Uri.parse('https://api.example.com/'))!;
    expect(factory.getAlgs(),
        [ApproovMessageSigning.algES256, ApproovMessageSigning.algHS256]);
    expect(signer.toString(),
        'ApproovDefaultMessageSigning(ApproovServiceMutator.CLOSE_FAILURE)');
  });

  test('combined takes the decisions it is given', () {
    final signer =
        ApproovDefaultMessageSigning.combined(ApproovServiceMutator.ALWAYS_PROCEED);
    expect(signer.toString(),
        'ApproovDefaultMessageSigning(ApproovServiceMutator.ALWAYS_PROCEED)');
    expect(
        signer.handleInterceptorFetchTokenResult(
            result('NO_NETWORK'), 'https://api.example.com/'),
        isTrue);
  });

  test('each combined call returns a new signer', () {
    expect(ApproovDefaultMessageSigning.combined(),
        isNot(same(ApproovDefaultMessageSigning.combined())));
  });

  test('host factories match without regard to case and chain', () {
    final hostFactory = SignatureParametersFactory();
    final defaultFactory = SignatureParametersFactory();
    final signer = ApproovDefaultMessageSigning()
        .setDefaultFactory(defaultFactory)
        .putHostFactory('API.Example.com', hostFactory);
    final signing = signer.messageSigningForTesting;
    expect(signing.factoryFor(Uri.parse('https://api.example.COM/p')),
        same(hostFactory));
    expect(signing.factoryFor(Uri.parse('https://other.example.com/p')),
        same(defaultFactory));

    // a null factory removes the host factory, and a null default signs nothing
    signer.putHostFactory('api.example.com', null).setDefaultFactory(null);
    expect(signing.factoryFor(Uri.parse('https://api.example.com/p')), isNull);
  });

  test('the signing exceptions are exported and kept as the error', () {
    final digest = RequiredBodyDigestException('digest');
    expect(ApproovException('m', error: digest).error, same(digest));
    expect(ApproovException('m').error, isNull);
    expect(UnsupportedSignatureAlgorithmException('alg'), isA<StateError>());
  });
}
