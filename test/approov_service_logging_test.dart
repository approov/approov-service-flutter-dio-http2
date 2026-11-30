import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';

// This file runs in its own isolate, so the logging level is the default one until a test sets it.
void main() {
  test('the default logging level is INFO', () {
    expect(ApproovService.getLoggingLevel(), ApproovLogLevel.INFO);

    final written = <OutputEvent>[];
    void listener(OutputEvent event) => written.add(event);
    Logger.addOutputListener(listener);
    addTearDown(() => Logger.removeOutputListener(listener));
    Log.i('info line');
    Log.d('debug line');
    expect(written.map((e) => e.origin.message), ['info line']);
  });
}
