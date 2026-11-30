import 'dart:convert';

import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// a self-signed test certificate, used only for its structure
final Uint8List testCertificate = base64Decode(
    'MIIBJzCBzqADAgECAgkA1Dp/SEFofbQwCgYIKoZIzj0EAwIwDzENMAsGA1UEAwwEdGVzdDAeFw0yNjExMjkwMjA1MzZaFw0zNjExMjYwMjA1'
    'MzZaMA8xDTALBgNVBAMMBHRlc3QwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAASp3wqAPBAntUPFy/UxitDGtjeQedrucaKz7FT3S5YTum8A'
    'Svw/dXoEv+DxnUUKbnwRTlvflsOKWz4BTs+yqIUhoxMwETAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0gAMEUCIBcZzfPpIQiXrU4+'
    'MQL9lRfv5SRee6rD7mun/RyPEomiAiEAxkaGoVRVZGNsTALIyzKxBJhZ/oYCXIvWPq5lHdmRKiw=');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const fgChannel = MethodChannel('approov_service_flutter_dio_http2_fg');
  const bgChannel = MethodChannel('approov_service_flutter_dio_http2_bg');

  // the pin set returned by getPins
  late Map<String, List<String>> pins;

  // true if the certificate probe fails
  late bool probeFails;

  // true if the SDK initialize fails
  late bool initializeFails;

  // the URLs probed for their certificates
  late List<String> probes;

  // the calls made to the platform layer
  late List<String> calls;

  // results waiting for a background isolate to collect them
  final pending = <String, Map<String, Object?>>{};

  Future<void> deliver(Map<String, dynamic> args, Map<String, Object?> result) async {
    result['TransactionID'] = args['transactionID'];
    if (args['performCallBack'] == 'YES') {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      await messenger.handlePlatformMessage(
        'approov_service_flutter_dio_http2_fg',
        const StandardMethodCodec()
            .encodeMethodCall(MethodCall('response', result)),
        (_) {},
      );
    } else {
      pending[args['transactionID'] as String] = result;
    }
  }

  setUp(() {
    pins = {};
    probeFails = false;
    initializeFails = false;
    probes = [];
    calls = [];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Future<Object?> handler(MethodCall call) async {
      calls.add(call.method);
      final args = (call.arguments is Map)
          ? Map<String, dynamic>.from(call.arguments as Map)
          : <String, dynamic>{};
      switch (call.method) {
        case 'initialize':
          if (initializeFails) {
            throw PlatformException(code: 'Approov', message: 'bad config');
          }
          return null;
        case 'setUserProperty':
          return null;
        case 'getPins':
          return pins;
        case 'fetchApproovToken':
          await deliver(args, {
            'TokenFetchStatus': 'SUCCESS',
            'Token': 'token',
            'ConfigEpoch': 1,
            'IsConfigChanged': false,
            'IsForceApplyPins': false,
          });
          return null;
        case 'fetchHostCertificates':
          probes.add(args['url'] as String);
          await deliver(
              args,
              probeFails
                  ? {'Error': 'probe failed'}
                  : {
                      'Certificates': [testCertificate]
                    });
          return null;
        case 'waitForFetchValue':
        case 'waitForHostCertificates':
          return pending.remove(args['transactionID']);
        default:
          fail('Unexpected method ${call.method}');
      }
    }

    messenger.setMockMethodCallHandler(fgChannel, handler);
    messenger.setMockMethodCallHandler(bgChannel, handler);
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(fgChannel, null);
    messenger.setMockMethodCallHandler(bgChannel, null);
    ApproovService.resetForTesting();
  });

  test('no pinning before initialize and no native call', () async {
    final config = await ApproovService.preparePinningForUri(
        Uri.parse('https://api.example.com/'));
    expect(config.pinningBypassed, isTrue);
    expect(calls, isEmpty);
  });

  test('no pinning in bypass mode', () async {
    await ApproovService.initialize('');
    calls.clear();
    final config = await ApproovService.preparePinningForUri(
        Uri.parse('https://api.example.com/'));
    expect(config.pinningBypassed, isTrue);
    expect(calls, isEmpty);
  });

  test('a failed initialize after a successful one keeps pinning', () async {
    await ApproovService.initialize('config');
    initializeFails = true;
    await expectLater(
        ApproovService.initialize('other'), throwsA(isA<ApproovException>()));
    pins = {
      'api.example.com': ['AAAA']
    };
    final config = await ApproovService.preparePinningForUri(
        Uri.parse('https://api.example.com/'));
    expect(config.pinningBypassed, isFalse);
    expect(config.securityContext, isNotNull);
  });

  test('cleartext is not probed and not blocked', () async {
    await ApproovService.initialize('config');
    pins = {
      'api.example.com': ['AAAA']
    };
    final config = await ApproovService.preparePinningForUri(
        Uri.parse('http://api.example.com/'));
    expect(config.forceNoConnection, isFalse);
    expect(probes, isEmpty);
  });

  test('a probe failure does not block a host without pins', () async {
    await ApproovService.initialize('config');
    probeFails = true;
    final config = await ApproovService.preparePinningForUri(
        Uri.parse('https://other.example.com/'));
    expect(config.forceNoConnection, isFalse);
    expect(config.securityContext, isNull);
    expect(probes, isEmpty);
  });

  test('a probe failure blocks a pinned host', () async {
    await ApproovService.initialize('config');
    pins = {
      'API.Example.COM.': ['AAAA']
    };
    probeFails = true;
    final config = await ApproovService.preparePinningForUri(
        Uri.parse('https://api.example.com/'));
    expect(config.forceNoConnection, isTrue);
    expect(probes, hasLength(1));
  });

  test('certificates are cached by host and port', () async {
    await ApproovService.initialize('config');
    pins = {
      'api.example.com': ['AAAA']
    };
    for (final url in [
      'https://api.example.com/',
      'https://api.example.com:8443/',
      'https://API.example.com/x',
    ]) {
      final config = await ApproovService.preparePinningForUri(Uri.parse(url));
      expect(config.securityContext, isNotNull, reason: url);
    }
    expect(probes, hasLength(2));

    ApproovService.invalidatePinningForHost('api.example.com');
    await ApproovService.preparePinningForUri(
        Uri.parse('https://api.example.com/'));
    expect(probes, hasLength(3));
  });
}
