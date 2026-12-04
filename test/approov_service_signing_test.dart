import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';

import 'approov_service_pipeline_test.dart'
    show MockPlatform, transportRequest, header;

// the r and s values of the install signature used by the tests
final r = Uint8List.fromList(List<int>.filled(32, 0x11));
final s = Uint8List.fromList(List<int>.filled(32, 0x22));

// the canonical DER encoding of the install signature, and its raw r||s form
final validDer =
    Uint8List.fromList([0x30, 0x44, 0x02, 0x20, ...r, 0x02, 0x20, ...s]);
final rawSignature = Uint8List.fromList([...r, ...s]);

// a DER encoding of the same signature with a long form SEQUENCE length, which is not canonical
final nonCanonicalDer = Uint8List.fromList(
    [0x30, 0x81, 0x44, 0x02, 0x20, ...r, 0x02, 0x20, ...s]);

// the account signature returned by the platform
final accountSignature = Uint8List.fromList([1, 2, 3, 4]);

// SigningPlatform adds the signing and time methods to the mock platform.
class SigningPlatform {
  SigningPlatform(this.platform) {
    platform.fgHandlers['getInstallMessageSignature'] = (args) {
      events.add('install');
      installMessages.add(args['message'] as String);
      if (installError != null) throw installError!;
      return installDer;
    };
    platform.fgHandlers['getAccountMessageSignature'] = (args) {
      events.add('account');
      accountMessages.add(args['message'] as String);
      if (accountError != null) throw accountError!;
      return account;
    };
    platform.fgHandlers['getServerAdjustedCurrentTimeMS'] = (args) {
      timeCalls++;
      if (timeError != null) throw timeError!;
      return time;
    };
  }

  final MockPlatform platform;
  String? installDer = base64Encode(validDer);
  Object? installError;
  String? account = base64Encode(accountSignature);
  Object? accountError;
  Object? time = 1700000000000;
  Object? timeError;
  int timeCalls = 0;
  final List<String> installMessages = [];
  final List<String> accountMessages = [];
  final List<String> events = [];
}

// ChangingDecisions adds a header in the processed request hook.
class ChangingDecisions extends ApproovServiceMutator {
  ChangingDecisions(this.events);

  final List<String> events;

  @override
  FutureOr<void> handleInterceptorProcessedRequest(
      dynamic request, ApproovRequestMutations changes) {
    events.add('processed');
    (request as HttpClientRequest).headers.set('X-Added', 'added');
  }
}

// ThrowingFactory is a custom factory that fails to build the parameters.
class ThrowingFactory extends SignatureParametersFactory {
  @override
  SignatureParameters build(ApproovSigningContext context, {String? alg}) {
    throw StateError('factory failure');
  }
}

// SigningCore prepares requests with the real service and leaves pinning out.
class SigningCore extends ApproovDioTransportCore {
  const SigningCore();

  @override
  Future<ApproovPinningConfig> preparePinningForUri(Uri uri) async {
    return ApproovPinningConfig.bypassed(configEpoch: currentConfigEpoch);
  }
}

// RecordingAdapter returns the given responses and records each request.
class RecordingAdapter implements HttpClientAdapter {
  RecordingAdapter(this._responses);

  final List<ResponseBody> _responses;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    return _responses.removeAt(0);
  }

  @override
  void close({bool force = false}) {}
}

ApproovTransportRequest postRequest(String url, Uint8List? body) {
  return ApproovTransportRequest(
    method: 'POST',
    uri: Uri.parse(url),
    headers: const {
      'Content-Type': ['application/json']
    },
    bodyBytes: body,
    bodyIsStreaming: body == null,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockPlatform platform;
  late SigningPlatform signing;
  final logs = <LogEvent>[];
  void listener(LogEvent event) => logs.add(event);

  // the message signing log lines, as level and message
  List<String> signingLogs() => logs
      .where((e) => '${e.message}'.contains('Message signing'))
      .map((e) => '${e.level.name}: ${e.message}')
      .toList();

  setUp(() async {
    platform = MockPlatform()..install();
    signing = SigningPlatform(platform);
    logs.clear();
    Logger.addLogListener(listener);
    await ApproovService.initialize('config');
  });

  tearDown(() {
    Logger.removeLogListener(listener);
    platform.uninstall();
    ApproovService.resetForTesting();
  });

  test('signing is off until the app installs a signer', () async {
    final prepared = await ApproovService.prepareTransportRequest(
        transportRequest('https://api.example.com/p'));
    expect(header(prepared, 'Approov-Token'), 'token');
    expect(header(prepared, 'Signature'), isNull);
    expect(signing.timeCalls, 0);
  });

  test('combined adds install and account signatures in one dictionary',
      () async {
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined());
    final prepared = await ApproovService.prepareTransportRequest(
        transportRequest('https://api.example.com/p'));
    expect(header(prepared, 'Signature'),
        'install=:${base64Encode(rawSignature)}:, account=:${base64Encode(accountSignature)}:');
    final input = header(prepared, 'Signature-Input')!;
    expect(input, startsWith('install=("@method" "@target-uri" "approov-token" "approov-traceid")'));
    expect(input, contains(', account=("@method" "@target-uri" "approov-token" "approov-traceid")'));
    expect(input, contains('alg="ecdsa-p256-sha256"'));
    expect(input, contains('alg="hmac-sha256"'));
    expect(input, contains('created=1700000000;expires=1700000015'));

    // each signature has its own signature base, which includes its algorithm
    expect(signing.installMessages.single, contains('alg="ecdsa-p256-sha256"'));
    expect(signing.accountMessages.single, contains('alg="hmac-sha256"'));
    expect(signing.installMessages.single,
        contains('"@target-uri": https://api.example.com/p\n'));
    expect(signing.timeCalls, 1);
    expect(signingLogs(), isEmpty);
  });

  // the signing log lines above debug level
  List<String> visibleSigningLogs() =>
      signingLogs().where((line) => !line.startsWith('debug: ')).toList();

  test('combined with ALWAYS_PROCEED signs a failed token fetch',
      () async {
    platform.tokenFor = (url) => {'TokenFetchStatus': 'NO_NETWORK'};
    ApproovService.setServiceMutator(
        ApproovDefaultMessageSigning.combined(ApproovServiceMutator.ALWAYS_PROCEED));
    final prepared = await ApproovService.prepareTransportRequest(
        transportRequest('https://api.example.com/p'));
    expect(header(prepared, 'Approov-Token'), '');
    // spec 3.4: the token header as sent, empty or a status, is covered so the backend can trust the status
    expect(header(prepared, 'Signature'), isNotNull);
    expect(header(prepared, 'Signature-Input'), contains('"approov-token"'));
    expect(visibleSigningLogs(), isEmpty);
  });

  test('a status in the token header is signed', () async {
    platform.tokenFor = (url) => {'TokenFetchStatus': 'NO_NETWORK'};
    ApproovService.setUseApproovStatusIfNoToken(true);
    ApproovService.setServiceMutator(
        ApproovDefaultMessageSigning.combined(ApproovServiceMutator.ALWAYS_PROCEED));
    final prepared = await ApproovService.prepareTransportRequest(
        transportRequest('https://api.example.com/p'));
    expect(header(prepared, 'Approov-Token'), 'NO_NETWORK');
    expect(header(prepared, 'Signature'), isNotNull);
    expect(header(prepared, 'Signature-Input'), contains('"approov-token"'));
    expect(visibleSigningLogs(), isEmpty);
  });

  test('NO_APPROOV_SERVICE with an empty token is signed', () async {
    platform.tokenFor = (url) =>
        {'TokenFetchStatus': 'NO_APPROOV_SERVICE', 'Token': '', 'TraceID': ''};
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined());
    final prepared = await ApproovService.prepareTransportRequest(
        transportRequest('https://api.example.com/p'));
    expect(header(prepared, 'Approov-Token'), '');
    expect(header(prepared, 'Signature'), isNotNull);
    expect(header(prepared, 'Signature-Input'), contains('"approov-token"'));
    expect(visibleSigningLogs(), isEmpty);
  });

  test('SUCCESS with an empty token is signed', () async {
    platform.tokenFor = (url) => {'TokenFetchStatus': 'SUCCESS', 'Token': ''};
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined());
    final prepared = await ApproovService.prepareTransportRequest(
        transportRequest('https://api.example.com/p'));
    expect(header(prepared, 'Approov-Token'), '');
    expect(header(prepared, 'Signature'), isNotNull);
    expect(header(prepared, 'Signature-Input'), contains('"approov-token"'));
    expect(visibleSigningLogs(), isEmpty);
  });

  test('enableMessageSigning signs a failed token fetch', () async {
    platform.tokenFor = (url) => {'TokenFetchStatus': 'NO_NETWORK'};
    ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
    ApproovService.enableMessageSigning();
    final prepared = await ApproovService.prepareTransportRequest(
        transportRequest('https://api.example.com/p'));
    expect(header(prepared, 'Approov-Token'), '');
    expect(header(prepared, 'Signature'), isNotNull);
    expect(header(prepared, 'Signature-Input'), contains('"approov-token"'));
    expect(visibleSigningLogs(), isEmpty);
  });

  test('combined aborts a failed token fetch with CLOSE_FAILURE', () async {
    platform.tokenFor = (url) => {'TokenFetchStatus': 'NO_NETWORK'};
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined());
    await expectLater(
        ApproovService.prepareTransportRequest(
            transportRequest('https://api.example.com/p')),
        throwsA(isA<ApproovNetworkException>()));
    expect(signing.events, isEmpty);
  });

  test('a request without the token header is not signed', () async {
    platform.tokenFor = (url) => {'TokenFetchStatus': 'UNPROTECTED_URL'};
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined());
    final prepared = await ApproovService.prepareTransportRequest(
        transportRequest('https://api.example.com/p'));
    expect(header(prepared, 'Signature'), isNull);
    expect(signing.timeCalls, 0);
  });

  test('the decisions change the request before it is signed', () async {
    final decisions = ChangingDecisions(signing.events);
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined(decisions)
        .setDefaultFactory(SignatureParametersFactory.generateCombinedFactory()
            .addOptionalHeaders(['x-added'])));
    final prepared = await ApproovService.prepareTransportRequest(
        transportRequest('https://api.example.com/p'));
    expect(header(prepared, 'X-Added'), 'added');
    expect(signing.events, ['processed', 'install', 'account']);
    expect(signing.installMessages.single, contains('"x-added": added\n'));
    expect(header(prepared, 'Signature-Input'), contains('"x-added"'));
  });

  test('enableMessageSigning still signs with the install signature', () async {
    ApproovService.enableMessageSigning();
    final prepared = await ApproovService.prepareTransportRequest(
        transportRequest('https://api.example.com/p'));
    expect(header(prepared, 'Signature'),
        'install=:${base64Encode(rawSignature)}:');
    expect(signing.accountMessages, isEmpty);
  });

  test('a signer mutator is used instead of enableMessageSigning', () async {
    ApproovService.enableMessageSigning();
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning());
    final prepared = await ApproovService.prepareTransportRequest(
        transportRequest('https://api.example.com/p'));
    expect(header(prepared, 'Signature'), isNull);
    expect(signing.events, isEmpty);
  });

  test('the signature time comes from the server adjusted time', () async {
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined());
    signing.time = 1800000000123;
    final prepared = await ApproovService.prepareTransportRequest(
        transportRequest('https://api.example.com/p'));
    expect(header(prepared, 'Signature-Input'),
        contains('created=1800000000;expires=1800000015'));
  });

  test('the signature time falls back to the device clock', () async {
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined());
    for (final value in <Object?>[
      null,
      0,
      -5,
      PlatformException(code: 'time'),
    ]) {
      if (value is PlatformException) {
        signing.timeError = value;
      } else {
        signing.time = value;
      }
      final before = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p'));
      final after = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final created = int.parse(RegExp(r'created=(\d+)')
          .firstMatch(header(prepared, 'Signature-Input')!)!
          .group(1)!);
      expect(created, inInclusiveRange(before, after), reason: '$value');
    }
    // the fall back is logged as a warning once, and later at debug level
    final timeLogs = logs
        .where((e) => '${e.message}'.contains('getServerAdjustedCurrentTimeMS'))
        .map((e) => e.level.name)
        .toList();
    expect(timeLogs, ['warning', 'debug', 'debug', 'debug']);
  });

  test('a malformed install signature is left out and logged once', () async {
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined());
    signing.installDer = base64Encode(nonCanonicalDer);
    for (var i = 0; i < 2; i++) {
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p'));
      expect(header(prepared, 'Signature'),
          'account=:${base64Encode(accountSignature)}:');
      expect(header(prepared, 'Signature-Input'), startsWith('account=('));
    }
    expect(signingLogs(), [
      'warning: ApproovService: Message signing: install signature not ASN.1 DER ES256, signed without it',
      'debug: ApproovService: Message signing: install signature not ASN.1 DER ES256, signed without it',
    ]);
  });

  test('a request with no signature is sent unsigned and logged once',
      () async {
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined());
    signing.installError = PlatformException(code: 'install');
    signing.accountError = PlatformException(code: 'account');
    for (var i = 0; i < 2; i++) {
      final prepared = await ApproovService.prepareTransportRequest(
          postRequest('https://api.example.com/p', Uint8List.fromList([1])));
      expect(header(prepared, 'Approov-Token'), 'token');
      expect(header(prepared, 'Signature'), isNull);
      expect(header(prepared, 'Signature-Input'), isNull);
      expect(header(prepared, 'Content-Digest'), isNull);
    }
    final lines = signingLogs();
    expect(lines, hasLength(2));
    expect(
        lines[0],
        startsWith('error: ApproovService: Message signing: no signature produced, '
            'proceeding unsigned: install signature unavailable: '));
    expect(lines[0], contains(': account signature unavailable: '));
    expect(lines[1], startsWith('debug: '));
  });

  test('a required body digest that cannot be made fails the request',
      () async {
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined()
        .setDefaultFactory(SignatureParametersFactory.generateCombinedFactory()
            .setBodyDigestConfig('sha-256', required: true)));
    await expectLater(
        ApproovService.prepareTransportRequest(
            postRequest('https://api.example.com/p', null)),
        throwsA(isA<ApproovException>()
            .having((e) => e.cause, 'cause',
                'Message signing: required body digest not generated')
            .having((e) => e.error, 'error', isA<RequiredBodyDigestException>())));
    expect(signing.events, isEmpty);
  });

  test('an unsupported signature algorithm fails the request', () async {
    final base = SignatureParameters()
      ..addComponentIdentifier('@method')
      ..setAlg('rsa-pss-sha512');
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined()
        .setDefaultFactory(
            SignatureParametersFactory.generateCombinedFactory(overrideBase: base)));
    await expectLater(
        ApproovService.prepareTransportRequest(
            transportRequest('https://api.example.com/p')),
        throwsA(isA<ApproovException>()
            .having((e) => e.cause, 'cause',
                'Message signing: unsupported algorithm identifier: rsa-pss-sha512')
            .having((e) => e.error, 'error',
                isA<UnsupportedSignatureAlgorithmException>())));
    expect(signing.events, isEmpty);
  });

  test('an unsupported base algorithm fails a single algorithm request',
      () async {
    final base = SignatureParameters()
      ..addComponentIdentifier('@method')
      ..setAlg('rsa-pss-sha512');
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning()
        .setDefaultFactory(
            SignatureParametersFactory.generateDefaultFactory(overrideBase: base)));
    await expectLater(
        ApproovService.prepareTransportRequest(
            transportRequest('https://api.example.com/p')),
        throwsA(isA<ApproovException>()
            .having((e) => e.cause, 'cause',
                'Message signing: unsupported algorithm identifier: rsa-pss-sha512')
            .having((e) => e.error, 'error',
                isA<UnsupportedSignatureAlgorithmException>())));
    expect(signing.events, isEmpty);
  });

  test('a supported base algorithm is kept by a single algorithm factory',
      () async {
    final base = SignatureParameters()
      ..addComponentIdentifier('@method')
      ..setAlg('hmac-sha256');
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning()
        .setDefaultFactory(
            SignatureParametersFactory.generateDefaultFactory(overrideBase: base)));
    final prepared = await ApproovService.prepareTransportRequest(
        transportRequest('https://api.example.com/p'));
    expect(header(prepared, 'Signature'),
        'account=:${base64Encode(accountSignature)}:');
    expect(header(prepared, 'Signature-Input'), contains('alg="hmac-sha256"'));
    expect(signing.events, ['account']);
  });

  test('a signature base that cannot be built sends the request unsigned',
      () async {
    final base = SignatureParameters()
      ..addComponentIdentifier('@method')
      ..addComponentIdentifier('@query-param', parameters: {'name': 'missing'});
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined()
        .setDefaultFactory(
            SignatureParametersFactory.generateCombinedFactory(overrideBase: base)));
    final prepared = await ApproovService.prepareTransportRequest(
        postRequest('https://api.example.com/p', Uint8List.fromList([1, 2])));
    expect(header(prepared, 'Approov-Token'), 'token');
    expect(header(prepared, 'Signature'), isNull);
    expect(header(prepared, 'Signature-Input'), isNull);
    expect(header(prepared, 'Content-Digest'), isNull);
    expect(signingLogs().single,
        startsWith('error: ApproovService: Message signing: failed to add the signatures, proceeding unsigned: '));
  });

  test('a factory that throws sends the request unsigned', () async {
    ApproovService.setServiceMutator(
        ApproovDefaultMessageSigning().setDefaultFactory(ThrowingFactory()));
    final prepared = await ApproovService.prepareTransportRequest(
        transportRequest('https://api.example.com/p'));
    expect(header(prepared, 'Approov-Token'), 'token');
    expect(header(prepared, 'Signature'), isNull);
    expect(signingLogs().single, contains('factory failure'));
  });

  test('a body digest is added only to a signed request', () async {
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined());
    final prepared = await ApproovService.prepareTransportRequest(
        postRequest('https://api.example.com/p', Uint8List.fromList([1, 2])));
    expect(header(prepared, 'Content-Digest'), startsWith('sha-256=:'));
    expect(header(prepared, 'Signature-Input'), contains('"content-digest"'));
  });

  test('the signed URI has no empty query and no fragment', () async {
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined());
    final prepared = await ApproovService.prepareTransportRequest(
        transportRequest('https://api.example.com/p?#frag'));
    expect(prepared.uri.toString(), 'https://api.example.com/p#frag');
    expect(signing.installMessages.single,
        contains('"@target-uri": https://api.example.com/p\n'));
  });

  test('getInstallMessageSignature returns the raw signature', () async {
    expect(await ApproovService.getInstallMessageSignature('m'),
        base64Encode(rawSignature));
    signing.installDer = base64Encode(nonCanonicalDer);
    await expectLater(ApproovService.getInstallMessageSignature('m'),
        throwsA(isA<ApproovException>()));
  });

  test('the adapter sends the URI that is signed', () async {
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined());
    final http2 = RecordingAdapter([ResponseBody.fromString('done', 200)]);
    final adapter =
        ApproovDioHttp2Adapter(core: const SigningCore(), http2Adapter: http2);
    await adapter.fetch(
      RequestOptions(method: 'GET', path: 'https://api.example.com/p?#frag'),
      null,
      null,
    );
    final sent = http2.requests.single.uri;
    expect(sent.hasQuery, isFalse);
    expect(sent.path, '/p');
    expect(signing.installMessages.single,
        contains('"@target-uri": https://api.example.com/p\n'));
  });

  test('every redirect hop is signed again', () async {
    ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined());
    final http2 = RecordingAdapter([
      ResponseBody.fromString('', 302, headers: {
        'location': ['/new'],
      }),
      ResponseBody.fromString('done', 200),
    ]);
    final adapter =
        ApproovDioHttp2Adapter(core: const SigningCore(), http2Adapter: http2);
    final response = await adapter.fetch(
      RequestOptions(
          method: 'GET',
          path: 'https://api.example.com/old',
          followRedirects: true,
          maxRedirects: 5),
      null,
      null,
    );
    expect(response.statusCode, 200);
    expect(http2.requests, hasLength(2));
    for (final request in http2.requests) {
      expect(request.headers['signature'], startsWith('install=:'));
      expect(request.headers['signature-input'], contains('account=('));
    }
    expect(signing.installMessages, hasLength(2));
    expect(signing.installMessages[0],
        contains('"@target-uri": https://api.example.com/old\n'));
    expect(signing.installMessages[1],
        contains('"@target-uri": https://api.example.com/new\n'));
    expect(signing.timeCalls, 2);
  });
}
