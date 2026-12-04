import 'dart:io';

import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const fgChannel = MethodChannel('approov_service_flutter_dio_http2_fg');
  const bgChannel = MethodChannel('approov_service_flutter_dio_http2_bg');

  // calls received by the mocked platform layer
  late List<MethodCall> fgCalls;

  // value or error returned by the mocked getServerAdjustedCurrentTimeMS
  Object? serverTime;

  // error thrown by the mocked setInstallAttrsInToken, if any
  PlatformException? installAttrsError;

  setUp(() {
    fgCalls = [];
    serverTime = null;
    installAttrsError = null;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(fgChannel, (call) async {
      fgCalls.add(call);
      switch (call.method) {
        case 'setUserProperty':
          return null;
        case 'getServerAdjustedCurrentTimeMS':
          if (serverTime is PlatformException) throw serverTime!;
          return serverTime;
        case 'setInstallAttrsInToken':
          if (installAttrsError != null) throw installAttrsError!;
          return null;
        case 'getMessageSignature':
          return 'mock-signature';
        case 'getInstallMessageSignature':
          return 'not*base64*secret';
        default:
          fail('Unexpected foreground method ${call.method}');
      }
    });
    messenger.setMockMethodCallHandler(bgChannel, (call) async {
      switch (call.method) {
        case 'initialize':
          return null;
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

  List<MethodCall> callsTo(String method) =>
      fgCalls.where((call) => call.method == method).toList();

  group('service layer version', () {
    test('serviceLayerVersion matches pubspec.yaml', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final version =
          RegExp(r'^version:\s*(\S+)', multiLine: true).firstMatch(pubspec)!;
      expect(ApproovService.serviceLayerVersion, version.group(1));
    });

    test('initialize reports the versioned user property', () async {
      await ApproovService.initialize('config');
      expect(callsTo('setUserProperty').single.arguments, {
        'property':
            'approov-service-flutter-dio-http2/${ApproovService.serviceLayerVersion}'
      });
    });
  });

  group('token and trace headers', () {
    test('setTokenHeader sets header and prefix', () {
      expect(ApproovService.getTokenHeader(), 'Approov-Token');
      expect(ApproovService.getTokenPrefix(), '');
      ApproovService.setTokenHeader('Authorization', 'Bearer ');
      expect(ApproovService.getTokenHeader(), 'Authorization');
      expect(ApproovService.getTokenPrefix(), 'Bearer ');
      ApproovService.setTokenHeader('Approov-Token', null);
      expect(ApproovService.getTokenPrefix(), '');
    });

    test('setTraceIDHeader sets or disables the header', () {
      expect(ApproovService.getTraceIDHeader(), 'Approov-TraceID');
      ApproovService.setTraceIDHeader('X-Trace');
      expect(ApproovService.getTraceIDHeader(), 'X-Trace');
      ApproovService.setTraceIDHeader(null);
      expect(ApproovService.getTraceIDHeader(), isNull);
    });

    test('deprecated header names forward to the new names', () {
      // ignore: deprecated_member_use
      ApproovService.setApproovHeader('X-Token', 'Bearer ');
      expect(ApproovService.getTokenHeader(), 'X-Token');
      // ignore: deprecated_member_use
      expect(ApproovService.getApproovTokenHeader(), 'X-Token');
      // ignore: deprecated_member_use
      expect(ApproovService.getApproovTokenPrefix(), 'Bearer ');
      // ignore: deprecated_member_use
      ApproovService.setApproovTraceIDHeader('X-Trace');
      // ignore: deprecated_member_use
      expect(ApproovService.getApproovTraceIDHeader(), 'X-Trace');
      expect(ApproovService.getTraceIDHeader(), 'X-Trace');
    });
  });

  group('service and protection state', () {
    test('both are false before initialize', () {
      expect(ApproovService.isApproovServiceEnabled(), isFalse);
      expect(ApproovService.isApproovProtectionEnabled(), isFalse);
    });

    test('bypass mode enables the service but not protection', () async {
      await ApproovService.initialize('');
      expect(ApproovService.isApproovServiceEnabled(), isTrue);
      expect(ApproovService.isApproovProtectionEnabled(), isFalse);
    });

    test('a config enables the service and protection', () async {
      await ApproovService.initialize('config');
      expect(ApproovService.isApproovServiceEnabled(), isTrue);
      expect(ApproovService.isApproovProtectionEnabled(), isTrue);
    });
  });

  group('setInstallAttributes', () {
    test('passes the attributes to the SDK', () async {
      await ApproovService.initialize('config');
      await ApproovService.setInstallAttributes('signed-jwt');
      final calls = callsTo('setInstallAttrsInToken');
      expect(calls, hasLength(1));
      expect(calls.single.arguments, {'attrs': 'signed-jwt'});
    });

    test('throws before initialize and in bypass mode', () async {
      await expectLater(ApproovService.setInstallAttributes('jwt'),
          throwsA(isA<ApproovException>()));
      await ApproovService.initialize('');
      await expectLater(ApproovService.setInstallAttributes('jwt'),
          throwsA(isA<ApproovException>()));
      expect(callsTo('setInstallAttrsInToken'), isEmpty);
    });

    test('an SDK error becomes an ApproovException', () async {
      await ApproovService.initialize('config');
      installAttrsError =
          PlatformException(code: 'ERROR', message: 'invalid attrs');
      await expectLater(ApproovService.setInstallAttributes('bad'),
          throwsA(isA<ApproovException>()));
    });
  });

  group('getServerAdjustedCurrentTimeMS', () {
    test('throws with no native call before initialize', () async {
      await expectLater(ApproovService.getServerAdjustedCurrentTimeMS(),
          throwsA(isA<ApproovException>()));
      expect(callsTo('getServerAdjustedCurrentTimeMS'), isEmpty);
    });

    test('throws with no native call in bypass mode', () async {
      await ApproovService.initialize('');
      await expectLater(ApproovService.getServerAdjustedCurrentTimeMS(),
          throwsA(isA<ApproovException>()));
      expect(callsTo('getServerAdjustedCurrentTimeMS'), isEmpty);
    });

    test('returns the SDK time when protection is enabled', () async {
      await ApproovService.initialize('config');
      serverTime = 1234567;
      expect(await ApproovService.getServerAdjustedCurrentTimeMS(), 1234567);
      expect(callsTo('getServerAdjustedCurrentTimeMS').single.arguments,
          isNull);
    });

    test('throws for null, zero or an SDK error', () async {
      await ApproovService.initialize('config');
      for (final value in <Object?>[
        null,
        0,
        -5,
        PlatformException(code: 'ERROR'),
      ]) {
        serverTime = value;
        await expectLater(ApproovService.getServerAdjustedCurrentTimeMS(),
            throwsA(isA<ApproovException>()),
            reason: '$value');
      }
    });
  });

  test('resetForTesting resets the configuration', () async {
    await ApproovService.initialize('config');
    ApproovService.setTokenHeader('Authorization', 'Bearer ');
    ApproovService.setTraceIDHeader(null);
    ApproovService.setUseApproovStatusIfNoToken(true);
    ApproovService.setBindingHeader('X-Bind');
    ApproovService.addSubstitutionHeader('X-Key', null);
    ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
    ApproovService.setLoggingLevel(ApproovLogLevel.OFF);
    ApproovService.enableMessageSigning();

    ApproovService.resetForTesting();

    expect(ApproovService.isApproovServiceEnabled(), isFalse);
    expect(ApproovService.isApproovProtectionEnabled(), isFalse);
    expect(ApproovService.getTokenHeader(), 'Approov-Token');
    expect(ApproovService.getTokenPrefix(), '');
    expect(ApproovService.getTraceIDHeader(), 'Approov-TraceID');
    expect(ApproovService.getUseApproovStatusIfNoToken(), isFalse);
    expect(ApproovService.getServiceMutator(),
        same(ApproovServiceMutator.DEFAULT));
    expect(ApproovService.getLoggingLevel(), ApproovLogLevel.INFO);
    expect(ApproovService.messageSigningForTesting(), isNull);
    expect(ApproovService.currentConfigEpoch, 0);
    // a binding header that was reset no longer blocks the same substitution header
    ApproovService.addSubstitutionHeader('X-Bind', null);
  });

  // spec 5.7(b): each initialize that is not ignored resets the configuration to its defaults, except the logging level
  for (final config in ['config', '']) {
    test('initialize("$config") again resets the configuration', () async {
      await ApproovService.initialize(config);
      ApproovService.setTokenHeader('Authorization', 'Bearer ');
      ApproovService.setTraceIDHeader(null);
      ApproovService.setUseApproovStatusIfNoToken(true);
      ApproovService.setBindingHeader('X-Bind');
      ApproovService.addSubstitutionHeader('X-Key', null);
      ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
      ApproovService.setLoggingLevel(ApproovLogLevel.WARNING);
      ApproovService.enableMessageSigning();

      await ApproovService.initialize(config);

      expect(ApproovService.isApproovServiceEnabled(), isTrue);
      expect(ApproovService.getTokenHeader(), 'Approov-Token');
      expect(ApproovService.getTokenPrefix(), '');
      expect(ApproovService.getTraceIDHeader(), 'Approov-TraceID');
      expect(ApproovService.getUseApproovStatusIfNoToken(), isFalse);
      expect(ApproovService.getServiceMutator(),
          same(ApproovServiceMutator.DEFAULT));
      expect(ApproovService.messageSigningForTesting(), isNull);
      expect(await ApproovService.getLastARC(), '');
      // the logging level is kept
      expect(ApproovService.getLoggingLevel(), ApproovLogLevel.WARNING);
      // a binding header that was reset no longer blocks the same substitution header
      ApproovService.addSubstitutionHeader('X-Bind', null);
    });
  }

  test('an empty initialize after protection resets nothing', () async {
    await ApproovService.initialize('config');
    ApproovService.setTokenHeader('Authorization', 'Bearer ');
    await ApproovService.initialize('');
    expect(ApproovService.getTokenHeader(), 'Authorization');
  });

  // spec 5.10: no line carries a message signature, and FormatException.toString() quotes its input
  test('a malformed install signature is not quoted in the exception', () async {
    await ApproovService.initialize('config');
    await expectLater(
        ApproovService.getInstallMessageSignature('msg'),
        throwsA(isA<ApproovException>().having(
            (e) => e.cause, 'cause', isNot(contains('not*base64*secret')))));
  });

  test('getMessageSignature still works while deprecated', () async {
    await ApproovService.initialize('config');
    // ignore: deprecated_member_use
    expect(await ApproovService.getMessageSignature('msg'), 'mock-signature');
  });
}
