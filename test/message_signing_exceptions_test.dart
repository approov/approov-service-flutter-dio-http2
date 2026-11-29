import 'dart:typed_data';

import 'package:approov_service_flutter_dio_http2/src/message_signing.dart';
import 'package:flutter_test/flutter_test.dart';

ApproovSigningContext _context({Uint8List? body}) => ApproovSigningContext(
      requestMethod: 'POST',
      uri: Uri.parse('https://api.example.com/v1'),
      headers: const {},
      bodyBytes: body,
      tokenHeaderName: 'approov-token',
    );

void main() {
  test('both exceptions are state errors', () {
    expect(RequiredBodyDigestException('x'), isA<StateError>());
    expect(UnsupportedSignatureAlgorithmException('x'), isA<StateError>());
    expect(RequiredBodyDigestException('no body').message, 'no body');
  });

  test('a required digest without a body throws RequiredBodyDigestException', () {
    expect(
        () => _context().ensureContentDigest(SignatureDigest.sha256,
            required: true),
        throwsA(isA<RequiredBodyDigestException>()));
  });

  test('an optional digest without a body gives no header', () {
    expect(
        _context().ensureContentDigest(SignatureDigest.sha256,
            required: false),
        isNull);
  });

  test('a factory with a required digest throws RequiredBodyDigestException',
      () {
    final factory = SignatureParametersFactory()
        .setBodyDigestConfig('sha-256', required: true);
    expect(() => factory.build(_context()),
        throwsA(isA<RequiredBodyDigestException>()));
  });

  test('an empty body still gets a digest', () {
    final context = _context(body: Uint8List(0));
    expect(context.ensureContentDigest(SignatureDigest.sha256, required: true),
        'sha-256=:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=:');
  });
}
