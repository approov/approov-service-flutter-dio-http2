import 'package:approov_service_flutter_dio_http2/src/message_signing.dart';
import 'package:flutter_test/flutter_test.dart';

const _warning = ApproovMissingSignatureLogLevel.warning;
const _error = ApproovMissingSignatureLogLevel.error;
const _debug = ApproovMissingSignatureLogLevel.debug;

List<ApproovMissingSignatureLogLevel> _levels(
        List<ApproovMissingSignatureLogLine> lines) =>
    lines.map((line) => line.level).toList();

void main() {
  setUp(ApproovMissingSignatureLog.resetForTesting);
  tearDown(ApproovMissingSignatureLog.resetForTesting);

  test('a missing install signature is a warning once then debug', () {
    final first = ApproovMissingSignatureLog.linesFor(
        {'install': 'unavailable'},
        signed: true);
    expect(_levels(first), [_warning]);
    expect(first.single.message,
        'Message signing: install signature unavailable, signed without it');
    final second = ApproovMissingSignatureLog.linesFor(
        {'install': 'unavailable'},
        signed: true);
    expect(_levels(second), [_debug]);
    expect(second.single.message, first.single.message);
  });

  test('a missing account signature is a warning once then debug', () {
    expect(
        _levels(ApproovMissingSignatureLog.linesFor(
            {'account': 'unavailable: no key'},
            signed: true)),
        [_warning]);
    expect(
        _levels(ApproovMissingSignatureLog.linesFor({'account': 'unavailable'},
            signed: true)),
        [_debug]);
  });

  test('the install and account warnings are separate', () {
    ApproovMissingSignatureLog.linesFor({'install': 'unavailable'},
        signed: true);
    expect(
        _levels(ApproovMissingSignatureLog.linesFor({'account': 'unavailable'},
            signed: true)),
        [_warning]);
  });

  test('an unsigned request is an error once then debug', () {
    final first = ApproovMissingSignatureLog.linesFor(
        {'install': 'not ASN.1 DER ES256', 'account': 'unavailable'},
        signed: false);
    expect(_levels(first), [_error]);
    expect(
        first.single.message,
        'Message signing: no signature produced, proceeding unsigned: '
        'install signature not ASN.1 DER ES256: account signature unavailable');
    final second = ApproovMissingSignatureLog.linesFor(
        {'install': 'unavailable', 'account': 'unavailable'},
        signed: false);
    expect(_levels(second), [_debug]);
  });

  test('an unsigned request does not use up the per signature warnings', () {
    ApproovMissingSignatureLog.linesFor({'install': 'unavailable'},
        signed: false);
    expect(
        _levels(ApproovMissingSignatureLog.linesFor({'install': 'unavailable'},
            signed: true)),
        [_warning]);
  });

  test('both missing on a signed request give one line each', () {
    final lines = ApproovMissingSignatureLog.linesFor(
        {'install': 'a', 'account': 'b'},
        signed: true);
    expect(_levels(lines), [_warning, _warning]);
    expect(lines.first.message, contains('install signature a'));
    expect(lines.last.message, contains('account signature b'));
  });

  test('nothing missing on a signed request gives no line', () {
    expect(ApproovMissingSignatureLog.linesFor({}, signed: true), isEmpty);
  });

  test('the reset restores the first time levels', () {
    ApproovMissingSignatureLog.linesFor({'install': 'x'}, signed: true);
    ApproovMissingSignatureLog.linesFor({}, signed: false);
    ApproovMissingSignatureLog.resetForTesting();
    expect(
        _levels(ApproovMissingSignatureLog.linesFor({'install': 'x'},
            signed: true)),
        [_warning]);
    expect(_levels(ApproovMissingSignatureLog.linesFor({}, signed: false)),
        [_error]);
  });
}
