import 'dart:convert';
import 'dart:typed_data';

import 'package:approov_service_flutter_dio_http2/src/message_signing.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

SignatureParameters _params(String alg) => SignatureParameters()
  ..addComponentIdentifier('@method')
  ..addComponentIdentifier('@target-uri')
  ..addComponentIdentifier('Approov-Token')
  ..setCreated(1700000000)
  ..setExpires(1700000015)
  ..setAlg(alg);

Uint8List _bytes(int length, int start) =>
    Uint8List.fromList(List<int>.generate(length, (i) => (start + i) & 0xff));

const _inputValue =
    '("@method" "@target-uri" "approov-token");created=1700000000;expires=1700000015';

void main() {
  final installSig = _bytes(64, 0);
  final accountSig = _bytes(32, 100);
  final installB64 = base64Encode(installSig);
  final accountB64 = base64Encode(accountSig);

  test('install and account are members of the same dictionaries', () {
    final headers = ApproovSignatureHeaders.build([
      ApproovSignatureEntry(
          'install', _params('ecdsa-p256-sha256'), installSig),
      ApproovSignatureEntry('account', _params('hmac-sha256'), accountSig),
    ]);
    expect(headers.signature, 'install=:$installB64:, account=:$accountB64:');
    expect(
        headers.signatureInput,
        'install=$_inputValue;alg="ecdsa-p256-sha256", '
        'account=$_inputValue;alg="hmac-sha256"');
    expect(headers.signatureBaseDigest, isNull);
  });

  test('install comes before account whatever the given order', () {
    final headers = ApproovSignatureHeaders.build([
      ApproovSignatureEntry('account', _params('hmac-sha256'), accountSig),
      ApproovSignatureEntry(
          'install', _params('ecdsa-p256-sha256'), installSig),
    ]);
    expect(headers.signature, startsWith('install=:'));
    expect(headers.signatureInput, startsWith('install=('));
  });

  test('a single member matches the single signature form', () {
    final params = _params('ecdsa-p256-sha256');
    final headers = ApproovSignatureHeaders.build(
        [ApproovSignatureEntry('install', params, installSig)]);
    expect(headers.signature, 'install=:$installB64:');
    expect(
        headers.signatureInput, 'install=${params.serializeComponentValue()}');
  });

  test('the base digest is a dictionary of the signature bases', () {
    const installBase = 'install base';
    const accountBase = 'account base';
    final headers = ApproovSignatureHeaders.build([
      ApproovSignatureEntry('install', _params('ecdsa-p256-sha256'), installSig,
          signatureBase: installBase),
      ApproovSignatureEntry('account', _params('hmac-sha256'), accountSig,
          signatureBase: accountBase),
    ]);
    String digest(String base) =>
        base64Encode(sha256.convert(utf8.encode(base)).bytes);
    expect(headers.signatureBaseDigest,
        'install=:${digest(installBase)}:, account=:${digest(accountBase)}:');
  });

  test('no entry or a repeated label is an error', () {
    expect(() => ApproovSignatureHeaders.build([]), throwsArgumentError);
    expect(
        () => ApproovSignatureHeaders.build([
              ApproovSignatureEntry(
                  'install', _params('ecdsa-p256-sha256'), installSig),
              ApproovSignatureEntry(
                  'install', _params('ecdsa-p256-sha256'), installSig),
            ]),
        throwsArgumentError);
  });

  test('the parameters serialize as an inner list', () {
    final params = _params('hmac-sha256');
    expect(params.toInnerList().serialize(), params.serializeComponentValue());
  });
}
