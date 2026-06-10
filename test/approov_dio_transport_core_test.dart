import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const fgChannel = MethodChannel('approov_service_flutter_dio_http2_fg');
  const bgChannel = MethodChannel('approov_service_flutter_dio_http2_bg');

  setUp(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(fgChannel, (call) async {
      switch (call.method) {
        case 'setUserProperty':
          return null;
        case 'fetchApproovToken':
          final args = Map<String, dynamic>.from(call.arguments as Map);
          final response = {
            'TransactionID': args['transactionID'],
            'TokenFetchStatus': 'SUCCESS',
            'Token': 'transport-token',
            'TraceID': 'transport-trace',
            'ConfigEpoch': 7,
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
          return null;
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
    ApproovService.setApproovTraceIDHeader(null);
    ApproovService.setApproovHeader('Approov-Token', '');
    ApproovService.setServiceMutator(null);
  });

  test('default Dio core uses local Approov service request preparation',
      () async {
    await ApproovService.initialize('transport-core-test', 'reinit-transport');
    ApproovService.setApproovHeader('Approov-Token', 'Bearer ');
    ApproovService.setApproovTraceIDHeader('Approov-TraceID');

    const core = ApproovDioTransportCore();
    final prepared = await core.prepareTransportRequest(
      ApproovTransportRequest(
        method: 'GET',
        uri: Uri.parse('https://api.example.com/v1/data'),
        headers: const {},
        bodyBytes: null,
        bodyIsStreaming: false,
      ),
    );

    expect(prepared.uri.toString(), 'https://api.example.com/v1/data');
    expect(prepared.headers['Approov-Token'], ['Bearer transport-token']);
    expect(prepared.headers['Approov-TraceID'], ['transport-trace']);
    expect(core.currentConfigEpoch, 7);
  });
}
