import 'package:approov_service_flutter_dio_http2/src/message_signing.dart';
import 'package:flutter_test/flutter_test.dart';

ApproovSigningContext _context({int? signatureTimeMs}) => ApproovSigningContext(
      requestMethod: 'GET',
      uri: Uri.parse('https://api.example.com/v1'),
      headers: const {},
      bodyBytes: null,
      tokenHeaderName: null,
      signatureTimeMs: signatureTimeMs,
    );

void main() {
  test('created and expires come from the signature time', () {
    final params = SignatureParametersFactory.generateDefaultFactory()
        .build(_context(signatureTimeMs: 1700000000999));
    expect(params.serializeComponentValue(),
        '("@method" "@target-uri");alg="ecdsa-p256-sha256";created=1700000000;expires=1700000015');
  });

  test('the device clock is used without a signature time', () {
    final before = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final params =
        SignatureParametersFactory().setAddCreated(true).build(_context());
    final after = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final created = RegExp(r'created=(\d+)')
        .firstMatch(params.serializeComponentValue())!
        .group(1)!;
    expect(int.parse(created), inInclusiveRange(before, after));
  });

  test('the signature time is kept on the context', () {
    expect(_context(signatureTimeMs: 42).signatureTimeMs, 42);
    expect(_context().signatureTimeMs, isNull);
  });
}
