import 'dart:async';
import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const fgChannel = MethodChannel('approov_service_flutter_dio_http2_fg');
  const bgChannel = MethodChannel('approov_service_flutter_dio_http2_bg');

  bool shouldThrowOnInit = false;

  setUp(() {
    shouldThrowOnInit = false;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(fgChannel, (call) async {
      switch (call.method) {
        case 'setUserProperty':
          return null;
        case 'getDeviceID':
          return 'mock-device-id';
        case 'getMessageSignature':
        case 'getAccountMessageSignature':
          return 'mock-signature';
        case 'getInstallMessageSignature':
          // Must return base64 encoded ECDSA DER signature, e.g. a valid DER sequence
          // For simplicity of test, a basic valid base64 representation of DER signature:
          // SEQUENCE (30) of length 44, containing two INTEGERs (02) of length 20
          // e.g. "MEYCIQCc3v9s4s2wWzWzWzWzWzWzWzWzWzWzWzWzWzWzWzWzIQCc3v9s4s2wWzWzWzWzWzWzWzWzWzWzWzWzWzWzWzWz"
          // We can construct a valid short mock DER signature:
          // 30 06 02 01 01 02 01 01 -> base64: "MAMCAQECAQE="
          return 'MAMCAQECAQE=';
        case 'fetchSecureString':
        case 'fetchCustomJWT':
        case 'fetchApproovToken':
          final args = Map<String, dynamic>.from(call.arguments as Map);
          if (args['performCallBack'] == 'YES') {
            final response = {
              'TransactionID': args['transactionID'],
              'TokenFetchStatus': 'SUCCESS',
              'Token': 'mock-token',
              'TraceID': 'mock-trace-id',
              'SecureString': 'mock-secure-string',
              'ARC': 'mock-arc',
              'ConfigEpoch': 1,
              'IsConfigChanged': false,
              'IsForceApplyPins': false,
            };
            await messenger.handlePlatformMessage(
              'approov_service_flutter_dio_http2_fg',
              const StandardMethodCodec().encodeMethodCall(
                MethodCall('response', response),
              ),
              (_) {},
            );
          }
          return null;
        default:
          fail('Unexpected foreground method ${call.method}');
      }
    });
    messenger.setMockMethodCallHandler(bgChannel, (call) async {
      switch (call.method) {
        case 'initialize':
          if (shouldThrowOnInit) {
            throw PlatformException(code: 'ERROR', message: 'Initialization failed');
          }
          return null;
        case 'waitForFetchValue':
          final args = Map<String, dynamic>.from(call.arguments as Map);
          return {
            'TransactionID': args['transactionID'],
            'TokenFetchStatus': 'SUCCESS',
            'Token': 'mock-token',
            'TraceID': 'mock-trace',
            'SecureString': 'mock-secure-string',
            'ARC': 'mock-arc',
            'ConfigEpoch': 1,
            'IsConfigChanged': false,
            'IsForceApplyPins': false,
          };
        case 'getPins':
          return {
            'api.example.com': ['pin1'],
          };
        default:
          fail('Unexpected background method ${call.method}');
      }
    });
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(fgChannel, null);
    messenger.setMockMethodCallHandler(bgChannel, null);
    ApproovService.resetForTesting();
  });

  group('Compliance Tests - Initialization States and Bypass Mode', () {
    test('initially uninitialized and disabled', () {
      expect(ApproovService.isInitialized(), isFalse);
      expect(ApproovService.isApproovEnabled(), isFalse);
    });

    test('empty configuration sets bypass mode', () async {
      await ApproovService.initialize('');
      expect(ApproovService.isInitialized(), isTrue);
      expect(ApproovService.isApproovEnabled(), isFalse);
    });

    test('public APIs throw ApproovException in bypass mode', () async {
      await ApproovService.initialize('');

      expect(() => ApproovService.setDevKey('key'), throwsA(isA<ApproovException>()));
      expect(() => ApproovService.setDataHashInToken('data'), throwsA(isA<ApproovException>()));
      expect(() => ApproovService.fetchToken('https://api.example.com'), throwsA(isA<ApproovException>()));
      expect(() => ApproovService.getDeviceID(), throwsA(isA<ApproovException>()));
      expect(() => ApproovService.fetchSecureString('key', null), throwsA(isA<ApproovException>()));
      expect(() => ApproovService.fetchCustomJWT('payload'), throwsA(isA<ApproovException>()));
      expect(() => ApproovService.getMessageSignature('msg'), throwsA(isA<ApproovException>()));
      expect(() => ApproovService.getAccountMessageSignature('msg'), throwsA(isA<ApproovException>()));
      expect(() => ApproovService.getInstallMessageSignature('msg'), throwsA(isA<ApproovException>()));
      expect(() => ApproovService.precheck(), throwsA(isA<ApproovException>()));

      // getLastARC returns empty string and does not throw
      final arc = await ApproovService.getLastARC();
      expect(arc, equals(''));
    });

    test('can upgrade from bypass mode to protected mode', () async {
      await ApproovService.initialize('');
      expect(ApproovService.isInitialized(), isTrue);
      expect(ApproovService.isApproovEnabled(), isFalse);

      await ApproovService.initialize('valid-config');
      expect(ApproovService.isInitialized(), isTrue);
      expect(ApproovService.isApproovEnabled(), isTrue);

      // Now public APIs should work normally (returns normally)
      expect(await ApproovService.getDeviceID(), equals('mock-device-id'));
    });

    test('initialization failure recovery retry logic', () async {
      shouldThrowOnInit = true;
      await expectLater(() => ApproovService.initialize('some-config'), throwsA(isA<ApproovException>()));
      expect(ApproovService.isInitialized(), isFalse);
      expect(ApproovService.isApproovEnabled(), isFalse);

      // Subsequent initialization retry should succeed
      shouldThrowOnInit = false;
      await ApproovService.initialize('some-config');
      expect(ApproovService.isInitialized(), isTrue);
      expect(ApproovService.isApproovEnabled(), isTrue);
    });
  });
}
