import 'dart:async';

import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';

// MockPlatform plays the native Approov plugin for the request pipeline tests.
class MockPlatform {
  // token fetch result fields for each request URL, the default is SUCCESS
  Map<String, Object?> Function(String url) tokenFor = (url) => {
        'TokenFetchStatus': 'SUCCESS',
        'Token': 'token',
        'TraceID': 'trace',
      };

  // secure string fetch results for each key, any other key is UNKNOWN_KEY
  Map<String, Map<String, Object?>> secureStrings = {};

  // the pin set returned by getPins
  Map<String, List<String>> pins = {
    'api.example.com': ['pin'],
  };

  // delay before a fetch result is delivered
  Duration fetchDelay = Duration.zero;

  // the calls made to the platform layer, in order
  final List<String> events = [];

  // the last data hash set in the token
  String? dataHash;

  // called on each SDK initialize, it may throw to fail the initialization
  FutureOr<void> Function()? onInitialize;

  // error thrown by setUserProperty, if any
  Object? userPropertyError;

  // error thrown by fetchSecureString, if any
  Object? secureStringError;

  // handlers for any other foreground method, keyed by method name
  final Map<String, FutureOr<Object?> Function(Map<String, dynamic> args)>
      fgHandlers = {};

  // results waiting for a background isolate to collect them
  final Map<String, Map<String, Object?>> _pending = {};

  void install() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(fgChannel, (call) async {
      final args = (call.arguments is Map)
          ? Map<String, dynamic>.from(call.arguments as Map)
          : <String, dynamic>{};
      switch (call.method) {
        case 'setUserProperty':
          if (userPropertyError != null) throw userPropertyError!;
          return null;
        case 'setDataHashInToken':
          events.add('hash:${args['data']}');
          dataHash = args['data'] as String;
          return null;
        case 'fetchApproovToken':
          final url = args['url'] as String;
          events.add('fetch:$url');
          final result = Map<String, Object?>.from(tokenFor(url));
          if (dataHash != null) result['Token'] = 'bound-$dataHash';
          _deliver(args, result);
          return null;
        case 'fetchSecureString':
          if (secureStringError != null) throw secureStringError!;
          final key = args['key'] as String;
          events.add('secure:$key');
          _deliver(args,
              secureStrings[key] ?? {'TokenFetchStatus': 'UNKNOWN_KEY'});
          return null;
        default:
          final handler = fgHandlers[call.method];
          if (handler != null) return handler(args);
          fail('Unexpected foreground method ${call.method}');
      }
    });
    messenger.setMockMethodCallHandler(bgChannel, (call) async {
      final args = (call.arguments is Map)
          ? Map<String, dynamic>.from(call.arguments as Map)
          : <String, dynamic>{};
      switch (call.method) {
        case 'initialize':
          await onInitialize?.call();
          return null;
        case 'getPins':
          events.add('getPins');
          return pins;
        case 'waitForFetchValue':
          await Future<void>.delayed(fetchDelay);
          return _pending.remove(args['transactionID']);
        default:
          fail('Unexpected background method ${call.method}');
      }
    });
  }

  void uninstall() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(fgChannel, null);
    messenger.setMockMethodCallHandler(bgChannel, null);
  }

  void _deliver(Map<String, dynamic> args, Map<String, Object?> fields) {
    final result = <String, Object?>{
      'TransactionID': args['transactionID'],
      'ConfigEpoch': 1,
      'IsConfigChanged': false,
      'IsForceApplyPins': false,
      ...fields,
    };
    if (args['performCallBack'] == 'YES') {
      Future<void>.delayed(fetchDelay, () async {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        await messenger.handlePlatformMessage(
          'approov_service_flutter_dio_http2_fg',
          const StandardMethodCodec()
              .encodeMethodCall(MethodCall('response', result)),
          (_) {},
        );
      });
    } else {
      _pending[args['transactionID'] as String] = result;
    }
  }
}

const fgChannel = MethodChannel('approov_service_flutter_dio_http2_fg');
const bgChannel = MethodChannel('approov_service_flutter_dio_http2_bg');

// RecordingMutator records the hooks called on it and can throw from them.
class RecordingMutator extends ApproovServiceMutator {
  RecordingMutator({this.throwOnShouldProcess, this.throwOnTokenResult});

  final Object? throwOnShouldProcess;
  final Object? throwOnTokenResult;
  final List<String> calls = [];

  @override
  FutureOr<bool> handleInterceptorShouldProcessRequest(
      ApproovRequestSnapshot request) {
    calls.add('shouldProcess');
    if (throwOnShouldProcess != null) throw throwOnShouldProcess!;
    return super.handleInterceptorShouldProcessRequest(request);
  }

  @override
  FutureOr<bool> handleInterceptorFetchTokenResult(
      ApproovTokenFetchResult approovResults, String url) {
    calls.add('tokenResult');
    if (throwOnTokenResult != null) throw throwOnTokenResult!;
    return super.handleInterceptorFetchTokenResult(approovResults, url);
  }

  @override
  FutureOr<void> handleInterceptorProcessedRequest(
      dynamic request, ApproovRequestMutations changes) {
    calls.add('processed');
  }
}

ApproovTransportRequest transportRequest(String url,
    {Map<String, List<String>> headers = const {},
    ApproovServiceMutator? mutator,
    bool? queryIsAppOwn}) {
  return ApproovTransportRequest(
    method: 'GET',
    uri: Uri.parse(url),
    headers: headers,
    bodyBytes: null,
    bodyIsStreaming: false,
    mutator: mutator,
    queryIsAppOwn: queryIsAppOwn,
  );
}

// header gets the single value of a prepared request header, matching the name without regard to case
String? header(ApproovPreparedRequest prepared, String name) {
  for (final entry in prepared.headers.entries) {
    if (entry.key.toLowerCase() == name.toLowerCase()) {
      return entry.value.single;
    }
  }
  return null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockPlatform platform;

  setUp(() {
    platform = MockPlatform()..install();
  });

  tearDown(() {
    platform.uninstall();
    ApproovService.resetForTesting();
  });

  group('before initialize', () {
    test('a request is sent unprotected without any native call', () async {
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p?api_key=k'));
      expect(prepared.shouldProcessApproov, isFalse);
      expect(prepared.shouldApplyPinning, isFalse);
      expect(prepared.uri.toString(), 'https://api.example.com/p?api_key=k');
      expect(header(prepared, 'Approov-Token'), isNull);
      expect(platform.events, isEmpty);
    });
  });

  group('token headers', () {
    setUp(() async {
      await ApproovService.initialize('config');
    });

    test('SUCCESS adds the token and trace headers', () async {
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p'));
      expect(header(prepared, 'Approov-Token'), 'token');
      expect(header(prepared, 'Approov-TraceID'), 'trace');
      expect(prepared.mutator, same(ApproovServiceMutator.DEFAULT));
    });

    test('NO_APPROOV_SERVICE sends an empty token and the trace ID', () async {
      platform.tokenFor = (url) =>
          {'TokenFetchStatus': 'NO_APPROOV_SERVICE', 'Token': '', 'TraceID': ''};
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p'));
      expect(header(prepared, 'Approov-Token'), '');
      expect(header(prepared, 'Approov-TraceID'), '');
    });

    test('no trace header when the SDK gives no trace ID', () async {
      platform.tokenFor =
          (url) => {'TokenFetchStatus': 'NO_APPROOV_SERVICE', 'Token': ''};
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p'));
      expect(header(prepared, 'Approov-Token'), '');
      expect(header(prepared, 'Approov-TraceID'), isNull);
    });

    test('UNKNOWN_URL and UNPROTECTED_URL send no token headers', () async {
      for (final status in ['UNKNOWN_URL', 'UNPROTECTED_URL']) {
        platform.tokenFor =
            (url) => {'TokenFetchStatus': status, 'Token': '', 'TraceID': 't'};
        final prepared = await ApproovService.prepareTransportRequest(
            transportRequest('https://api.example.com/p'));
        expect(header(prepared, 'Approov-Token'), isNull, reason: status);
        expect(header(prepared, 'Approov-TraceID'), isNull, reason: status);
      }
    });

    test('a network failure on an Approov API domain aborts by default',
        () async {
      platform.tokenFor = (url) => {'TokenFetchStatus': 'NO_NETWORK'};
      await expectLater(
          ApproovService.prepareTransportRequest(
              transportRequest('https://api.example.com/p?key=secret')),
          throwsA(isA<ApproovNetworkException>().having(
              (e) => e.cause,
              'cause',
              'Approov token fetch for https://api.example.com/p: NO_NETWORK')));
    });

    test('a failure for another host sends the request untouched', () async {
      platform.tokenFor = (url) => {'TokenFetchStatus': 'NO_NETWORK'};
      final mutator = RecordingMutator();
      ApproovService.setServiceMutator(mutator);
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://other.example.com/p'));
      expect(header(prepared, 'Approov-Token'), isNull);
      expect(mutator.calls, ['shouldProcess', 'tokenResult']);
    });

    test('an app mutator may still abort a request to another host', () async {
      platform.tokenFor = (url) => {'TokenFetchStatus': 'NO_NETWORK'};
      final abort = ApproovException('app abort');
      ApproovService.setServiceMutator(
          RecordingMutator(throwOnTokenResult: abort));
      await expectLater(
          ApproovService.prepareTransportRequest(
              transportRequest('https://other.example.com/p')),
          throwsA(isA<ApproovException>()
              .having((e) => e.cause, 'cause',
                  contains('handleInterceptorFetchTokenResult'))
              .having((e) => e.error, 'error', same(abort))));
    });

    test('pin set hosts are matched regardless of case and a trailing dot',
        () async {
      platform.pins = {
        'API.Example.COM.': ['pin'],
      };
      platform.tokenFor = (url) => {'TokenFetchStatus': 'NO_NETWORK'};
      await expectLater(
          ApproovService.prepareTransportRequest(
              transportRequest('https://api.example.com./p')),
          throwsA(isA<ApproovNetworkException>()));
    });

    test('the status is sent in the token header when enabled', () async {
      ApproovService.setTokenHeader('Authorization', 'Bearer ');
      ApproovService.setUseApproovStatusIfNoToken(true);
      platform.tokenFor = (url) => {'TokenFetchStatus': 'NO_NETWORK'};
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p'));
      expect(header(prepared, 'Authorization'), 'Bearer NO_NETWORK');
    });

    test('ALWAYS_PROCEED sends an empty token header on a failure', () async {
      ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
      platform.tokenFor = (url) => {'TokenFetchStatus': 'REJECTED'};
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p'));
      expect(header(prepared, 'Approov-Token'), '');
    });

    test('a BAD_URL request that proceeds keeps its placeholders and reports the status',
        () async {
      ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
      ApproovService.addSubstitutionQueryParam('api_key');
      ApproovService.addSubstitutionHeader('api-key', null);
      platform.tokenFor =
          (url) => {'TokenFetchStatus': 'BAD_URL', 'Token': '', 'TraceID': 't'};
      platform.secureStrings = {
        'k1': {'TokenFetchStatus': 'SUCCESS', 'SecureString': 'S1'},
      };
      const url = 'http://api.example.com/p?api_key=k1';
      final appHeaders = {
        'api-key': ['k1'],
        'x-app': ['v'],
      };
      for (final useStatus in [false, true]) {
        ApproovService.setUseApproovStatusIfNoToken(useStatus);
        final prepared = await ApproovService.prepareTransportRequest(
            transportRequest(url, headers: appHeaders));
        expect(prepared.uri.toString(), url, reason: 'status $useStatus');
        // spec 1.3, 6.4: a listed host gets the token header (empty, or the status) and the trace header
        expect(
            prepared.headers,
            {
              ...appHeaders,
              'Approov-Token': [useStatus ? 'BAD_URL' : ''],
              'Approov-TraceID': ['t'],
            },
            reason: 'status $useStatus');
      }
      expect(platform.events, isNot(contains('secure:k1')));
    });

    test('a BAD_URL request fails under CLOSE_FAILURE', () async {
      platform.tokenFor =
          (url) => {'TokenFetchStatus': 'BAD_URL', 'Token': '', 'TraceID': 't'};
      await expectLater(
          ApproovService.prepareTransportRequest(
              transportRequest('http://api.example.com/p')),
          throwsA(isA<ApproovException>().having((e) => e.cause, 'cause',
              'Approov token fetch for http://api.example.com/p: BAD_URL')));
    });

    test('a request that is not https or BAD_URL logs each placeholder by name',
        () async {
      final logs = <LogEvent>[];
      void listener(LogEvent event) => logs.add(event);
      Logger.addLogListener(listener);
      addTearDown(() => Logger.removeLogListener(listener));
      List<String> lines(Level level) => logs
          .where((e) => e.level == level)
          .map((e) => '${e.message}')
          .toList();
      ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
      ApproovService.addSubstitutionQueryParam('api_key');
      ApproovService.addSubstitutionHeader('api-key', null);
      platform.tokenFor = (url) => {
            'TokenFetchStatus': 'BAD_URL',
            'Token': '',
            'ARC': 'ARC1',
            'RejectionReasons': 'reason1',
          };
      platform.secureStrings = {
        'hkey': {'TokenFetchStatus': 'SUCCESS', 'SecureString': 'secret1'},
        'qkey': {'TokenFetchStatus': 'SUCCESS', 'SecureString': 'secret2'},
      };
      final appHeaders = {
        'api-key': ['hkey'],
        'x-app': ['v'],
      };

      // a request with no placeholder logs no warning, and one debug line with the status, ARC and reasons
      await ApproovService.prepareTransportRequest(
          transportRequest('http://api.example.com/p'));
      expect(lines(Level.warning), isEmpty);
      expect(
          lines(Level.debug).where((l) => l.contains(
              'Approov token fetch for api.example.com: BAD_URL, ARC ARC1, rejection reasons reason1')),
          hasLength(1));

      // a request that is not https logs one warning per field, by name
      logs.clear();
      const httpUrl = 'http://api.example.com/p?api_key=qkey';
      final httpPrepared = await ApproovService.prepareTransportRequest(
          transportRequest(httpUrl, headers: appHeaders));
      expect(httpPrepared.uri.toString(), httpUrl);
      expect(httpPrepared.headers, {...appHeaders, 'Approov-Token': ['']});
      expect(lines(Level.warning), [
        'ApproovService: Secure string not substituted in header api-key: request is not https, placeholder left',
        'ApproovService: Secure string not substituted in query parameter api_key: request is not https, placeholder left',
      ]);

      // an https request with the BAD_URL status names that status as the reason
      logs.clear();
      const httpsUrl = 'https://api.example.com/p?api_key=qkey';
      final httpsPrepared = await ApproovService.prepareTransportRequest(
          transportRequest(httpsUrl, headers: appHeaders));
      expect(httpsPrepared.uri.toString(), httpsUrl);
      expect(httpsPrepared.headers, {...appHeaders, 'Approov-Token': ['']});
      expect(lines(Level.warning), [
        'ApproovService: Secure string not substituted in header api-key: token fetch status BAD_URL, placeholder left',
        'ApproovService: Secure string not substituted in query parameter api_key: token fetch status BAD_URL, placeholder left',
      ]);

      // no line holds a placeholder or a secure string
      for (final event in logs) {
        for (final value in ['hkey', 'qkey', 'secret1', 'secret2']) {
          expect('${event.message}', isNot(contains(value)));
        }
      }
      expect(platform.events, isNot(contains('secure:hkey')));
    });

    test('a BAD_URL request to an unlisted host logs each placeholder by name',
        () async {
      final logs = <LogEvent>[];
      void listener(LogEvent event) => logs.add(event);
      Logger.addLogListener(listener);
      addTearDown(() => Logger.removeLogListener(listener));
      ApproovService.addSubstitutionHeader('api-key', null);
      platform.tokenFor = (url) => {'TokenFetchStatus': 'BAD_URL', 'Token': ''};
      final appHeaders = {
        'api-key': ['hkey'],
      };
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('http://other.example.com/p', headers: appHeaders));
      expect(prepared.headers, appHeaders);
      expect(
          logs
              .where((e) => e.level == Level.warning)
              .map((e) => '${e.message}')
              .toList(),
          [
            'ApproovService: Secure string not substituted in header api-key: request is not https, placeholder left',
          ]);
    });

    test('the processed hook is not called for an untouched request',
        () async {
      platform.tokenFor = (url) => {'TokenFetchStatus': 'UNKNOWN_URL'};
      final mutator = RecordingMutator();
      ApproovService.setServiceMutator(mutator);
      await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p'));
      expect(mutator.calls, isNot(contains('processed')));
    });
  });

  group('mutator per request and errors', () {
    setUp(() async {
      await ApproovService.initialize('config');
    });

    test('a redirect hop uses the mutator of the first hop', () async {
      final first = RecordingMutator();
      final current = RecordingMutator();
      ApproovService.setServiceMutator(current);
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p', mutator: first));
      expect(first.calls, ['shouldProcess', 'tokenResult', 'processed']);
      expect(current.calls, isEmpty);
      expect(prepared.mutator, same(first));
    });

    test('a hook exception becomes an ApproovException naming the hook',
        () async {
      ApproovService.setServiceMutator(
          RecordingMutator(throwOnShouldProcess: StateError('boom')));
      await expectLater(
          ApproovService.prepareTransportRequest(
              transportRequest('https://api.example.com/p')),
          throwsA(isA<ApproovException>()
              .having((e) => e.cause, 'cause',
                  contains('handleInterceptorShouldProcessRequest'))
              .having((e) => e.error, 'error', isA<StateError>())));
    });

    test('an app ApproovException is a hook failure with the original as error',
        () async {
      final appException = ApproovNetworkException('app');
      ApproovService.setServiceMutator(
          RecordingMutator(throwOnShouldProcess: appException));
      await expectLater(
          ApproovService.prepareTransportRequest(
              transportRequest('https://api.example.com/p')),
          throwsA(isA<ApproovException>()
              .having((e) => e.cause, 'cause',
                  contains('handleInterceptorShouldProcessRequest'))
              .having((e) => e.error, 'error', same(appException))));
    });

    test('a standard CLOSE_FAILURE abort keeps its form', () async {
      platform.tokenFor = (url) => {'TokenFetchStatus': 'REJECTED', 'Token': ''};
      await expectLater(
          ApproovService.prepareTransportRequest(
              transportRequest('https://api.example.com/p')),
          throwsA(isA<ApproovException>()
              .having((e) => e.error, 'error', isNull)
              .having((e) => e.cause, 'cause', contains('REJECTED'))));
    });
  });

  group('secure strings', () {
    setUp(() async {
      await ApproovService.initialize('config');
    });

    test('query parameters are substituted after the token fetch', () async {
      ApproovService.addSubstitutionQueryParam('api_key');
      platform.secureStrings = {
        'k1': {'TokenFetchStatus': 'SUCCESS', 'SecureString': 'S 1'},
        'k3': {'TokenFetchStatus': 'REJECTED'},
      };
      const url =
          'https://api.example.com/p?a=s+e%26c&api_key=k1&api_key=k2&api_key=k3&z=1#f';
      final prepared =
          await ApproovService.prepareTransportRequest(transportRequest(url));
      expect(platform.events.first, 'fetch:$url');
      expect(prepared.uri.toString(),
          'https://api.example.com/p?a=s+e%26c&api_key=S%201&api_key=UNKNOWN_KEY&api_key=REJECTED&z=1#f');
      final mutations = prepared.mutations as ApproovRequestMutations;
      expect(mutations.substitutionQueryParamKeys, ['api_key']);
      expect(mutations.originalURL, url);
    });

    test('query parameters are not substituted on a redirect hop', () async {
      ApproovService.addSubstitutionQueryParam('api_key');
      platform.secureStrings = {
        'k1': {'TokenFetchStatus': 'SUCCESS', 'SecureString': 'S1'},
      };
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p?api_key=k1',
              mutator: ApproovServiceMutator.DEFAULT));
      expect(prepared.uri.query, 'api_key=k1');
      expect(platform.events, isNot(contains('secure:k1')));
    });

    test('query parameters are substituted on a redirect hop that inherits the app query', () async {
      ApproovService.addSubstitutionQueryParam('api_key');
      platform.secureStrings = {
        'k1': {'TokenFetchStatus': 'SUCCESS', 'SecureString': 'S1'},
      };
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p?api_key=k1',
              mutator: ApproovServiceMutator.DEFAULT, queryIsAppOwn: true));
      expect(prepared.uri.query, 'api_key=S1');
      expect(platform.events, contains('secure:k1'));
    });

    test('secure strings are not substituted over http', () async {
      ApproovService.addSubstitutionQueryParam('api_key');
      ApproovService.addSubstitutionHeader('Api-Key', null);
      platform.secureStrings = {
        'k1': {'TokenFetchStatus': 'SUCCESS', 'SecureString': 'S1'},
      };
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('http://api.example.com/p?api_key=k1', headers: {
        'Api-Key': ['k1']
      }));
      expect(prepared.uri.query, 'api_key=k1');
      expect(header(prepared, 'Api-Key'), 'k1');
      expect(platform.events, isNot(contains('secure:k1')));
    });

    test('secure strings are not substituted for UNKNOWN_URL', () async {
      ApproovService.addSubstitutionQueryParam('api_key');
      platform.tokenFor = (url) => {'TokenFetchStatus': 'UNKNOWN_URL'};
      platform.secureStrings = {
        'k1': {'TokenFetchStatus': 'SUCCESS', 'SecureString': 'S1'},
      };
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://other.example.com/p?api_key=k1'));
      expect(prepared.uri.query, 'api_key=k1');
      expect(platform.events, isNot(contains('secure:k1')));
    });

    test('headers are substituted for UNPROTECTED_URL', () async {
      platform.tokenFor = (url) => {'TokenFetchStatus': 'UNPROTECTED_URL'};
      ApproovService.addSubstitutionHeader('api-key', null);
      ApproovService.addSubstitutionHeader('Api-Key', 'Bearer ');
      ApproovService.addSubstitutionHeader('X-Failed', null);
      ApproovService.addSubstitutionHeader('X-Unknown', null);
      platform.secureStrings = {
        'k1': {'TokenFetchStatus': 'SUCCESS', 'SecureString': 'S1'},
        'k2': {'TokenFetchStatus': 'NO_NETWORK'},
      };
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p', headers: {
        'Api-Key': ['Bearer k1'],
        'X-Failed': ['k2'],
        'X-Unknown': ['k3'],
      }));
      expect(header(prepared, 'Approov-Token'), isNull);
      expect(header(prepared, 'Api-Key'), 'Bearer S1');
      expect(header(prepared, 'X-Failed'), 'NO_NETWORK');
      expect(header(prepared, 'X-Unknown'), 'UNKNOWN_KEY');
    });

    test('a failed token fetch that proceeds gets no secure strings',
        () async {
      ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
      ApproovService.addSubstitutionHeader('Api-Key', null);
      platform.tokenFor = (url) => {'TokenFetchStatus': 'REJECTED'};
      platform.secureStrings = {
        'k1': {'TokenFetchStatus': 'SUCCESS', 'SecureString': 'S1'},
      };
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p', headers: {
        'Api-Key': ['k1'],
      }));
      expect(header(prepared, 'Api-Key'), 'k1');
      expect(platform.events, isNot(contains('secure:k1')));
    });

    test('binding and substitution cannot use the same header', () {
      ApproovService.addSubstitutionHeader('X-Key', null);
      expect(() => ApproovService.setBindingHeader('x-key'),
          throwsArgumentError);
      ApproovService.removeSubstitutionHeader('x-KEY');
      ApproovService.setBindingHeader('Authorization');
      expect(() => ApproovService.addSubstitutionHeader('authorization', null),
          throwsArgumentError);
    });
  });

  group('getLastARC', () {
    test('returns the ARC of the last fetch without a fetch of its own',
        () async {
      expect(await ApproovService.getLastARC(), '');
      await ApproovService.initialize('config');
      expect(await ApproovService.getLastARC(), '');
      platform.tokenFor = (url) =>
          {'TokenFetchStatus': 'SUCCESS', 'Token': 't', 'ARC': 'ARC1'};
      await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p'));
      final events = List<String>.from(platform.events);
      expect(await ApproovService.getLastARC(), 'ARC1');
      expect(platform.events, events);

      platform.tokenFor = (url) =>
          {'TokenFetchStatus': 'UNKNOWN_URL', 'Token': ''};
      await ApproovService.prepareTransportRequest(
          transportRequest('https://other.example.com/p'));
      expect(await ApproovService.getLastARC(), '');
    });

    // spec 5.3: the last ARC is the one of the most recent fetch, so a direct fetch that fails clears it, as a
    // failed token fetch does
    test('a failed direct fetch clears the last ARC', () async {
      await ApproovService.initialize('config');
      platform.secureStringError = PlatformException(code: 'ERROR');
      platform.fgHandlers['fetchCustomJWT'] =
          (args) => throw PlatformException(code: 'ERROR');
      final calls = <String, Future<Object?> Function()>{
        'precheck': () => ApproovService.precheck(),
        'fetchSecureString': () => ApproovService.fetchSecureString('k', null),
        'fetchCustomJWT': () => ApproovService.fetchCustomJWT('{}'),
        'substituteQueryParam': () => ApproovService.substituteQueryParam(
            Uri.parse('https://api.example.com/p?api_key=k'), 'api_key'),
      };
      for (final call in calls.entries) {
        platform.tokenFor = (url) =>
            {'TokenFetchStatus': 'SUCCESS', 'Token': 't', 'ARC': 'ARC1'};
        await ApproovService.prepareTransportRequest(
            transportRequest('https://api.example.com/p'));
        expect(await ApproovService.getLastARC(), 'ARC1', reason: call.key);
        await expectLater(call.value(), throwsA(isA<ApproovException>()),
            reason: call.key);
        expect(await ApproovService.getLastARC(), '', reason: call.key);
      }
    });
  });

  group('token binding', () {
    setUp(() async {
      await ApproovService.initialize('config');
    });

    test('concurrent requests each get a token bound to their own value',
        () async {
      ApproovService.setBindingHeader('Authorization');
      platform.fetchDelay = const Duration(milliseconds: 20);
      final results = await Future.wait([
        ApproovService.prepareTransportRequest(
            transportRequest('https://api.example.com/a', headers: {
          'Authorization': ['A']
        })),
        ApproovService.prepareTransportRequest(
            transportRequest('https://api.example.com/b', headers: {
          'Authorization': ['B']
        })),
      ]);
      expect(header(results[0], 'Approov-Token'), 'bound-A');
      expect(header(results[1], 'Approov-Token'), 'bound-B');
    });
  });

  group('a failed initialize after a successful one', () {
    setUp(() async {
      await ApproovService.initialize('config');
      platform.onInitialize = () => throw PlatformException(
          code: 'Approov', message: 'different config');
    });

    test('keeps protection and pinning for later requests', () async {
      await expectLater(
          ApproovService.initialize('other'), throwsA(isA<ApproovException>()));
      expect(ApproovService.isApproovServiceEnabled(), isTrue);
      expect(ApproovService.isApproovProtectionEnabled(), isTrue);
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p'));
      expect(prepared.shouldProcessApproov, isTrue);
      expect(prepared.shouldApplyPinning, isTrue);
      expect(header(prepared, 'Approov-Token'), 'token');
    });

    test('keeps protection for a request made while it runs', () async {
      final sdkInitialize = Completer<void>();
      platform.onInitialize = () => sdkInitialize.future;
      final initialize = ApproovService.initialize('other');
      await pumpEventQueue();
      final request = ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p'));
      sdkInitialize.completeError(
          PlatformException(code: 'Approov', message: 'different config'));
      await expectLater(initialize, throwsA(isA<ApproovException>()));
      final prepared = await request;
      expect(prepared.shouldProcessApproov, isTrue);
      expect(prepared.shouldApplyPinning, isTrue);
      expect(header(prepared, 'Approov-Token'), 'token');
    });
  });

  test('a failed upgrade from bypass mode stays in bypass mode', () async {
    await ApproovService.initialize('');
    platform.onInitialize =
        () => throw PlatformException(code: 'Approov', message: 'bad config');
    await expectLater(
        ApproovService.initialize('config'), throwsA(isA<ApproovException>()));
    expect(ApproovService.isApproovServiceEnabled(), isTrue);
    expect(ApproovService.isApproovProtectionEnabled(), isFalse);
    final prepared = await ApproovService.prepareTransportRequest(
        transportRequest('https://api.example.com/p'));
    expect(prepared.shouldProcessApproov, isFalse);
    expect(platform.events, isEmpty);
  });

  group('a failed setUserProperty', () {
    setUp(() {
      platform.userPropertyError =
          PlatformException(code: 'Approov', message: 'property failed');
    });

    test('does not fail the first initialize', () async {
      await ApproovService.initialize('config');
      expect(ApproovService.isApproovProtectionEnabled(), isTrue);
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p'));
      expect(prepared.shouldProcessApproov, isTrue);
      expect(header(prepared, 'Approov-Token'), 'token');
    });

    test('does not fail an upgrade from bypass mode', () async {
      await ApproovService.initialize('');
      await ApproovService.initialize('config');
      expect(ApproovService.isApproovProtectionEnabled(), isTrue);
      final prepared = await ApproovService.prepareTransportRequest(
          transportRequest('https://api.example.com/p'));
      expect(prepared.shouldProcessApproov, isTrue);
      expect(header(prepared, 'Approov-Token'), 'token');
    });
  });
}
