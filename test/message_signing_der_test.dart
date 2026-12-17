import 'dart:io';
import 'dart:typed_data';

import 'package:approov_service_flutter_dio_http2/src/message_signing.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _hex(String text) {
  final h = text.replaceAll(' ', '');
  final bytes = Uint8List(h.length ~/ 2);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = int.parse(h.substring(2 * i, 2 * i + 2), radix: 16);
  }
  return bytes;
}

String _rep(String s, int n) => List.filled(n, s).join();

// the raw form of r and s as unsigned 32 byte big-endian values
Uint8List _raw(String rHex, String sHex) {
  Uint8List fixed(String hex) {
    var value = _hex(hex);
    while ((value.length > 32) && (value[0] == 0)) {
      value = value.sublist(1);
    }
    return Uint8List(32)..setRange(32 - value.length, 32, value);
  }

  return Uint8List.fromList([...fixed(rHex), ...fixed(sHex)]);
}

final _r32 = '11${_rep('22', 31)}';
final _s32 = '33${_rep('44', 31)}';
final _r33 = '00ff${_rep('ee', 31)}';
final _r31 = '7f${_rep('aa', 30)}';

void main() {
  test('golden vectors convert to the expected raw signature', () {
    final lines =
        File('test/fixtures/es256_der_to_raw_vectors.txt').readAsLinesSync();
    var count = 0;
    for (final line in lines) {
      if (line.isEmpty || line.startsWith('#')) continue;
      final parts = line.split(' ');
      expect(es256DerToRaw(_hex(parts[0])), _hex(parts[1]),
          reason: 'vector $count: ${parts[0]}');
      count++;
    }
    expect(count, 519);
  });

  test('well formed edge vectors are padded to 32 bytes', () {
    final vectors = <String, List<Object>>{
      '32/32': ['3044 0220$_r32 0220$_s32', _raw(_r32, _s32)],
      '33/32 (sign pad)': ['3045 0221$_r33 0220$_s32', _raw(_r33, _s32)],
      '33/33': ['3046 0221$_r33 0221$_r33', _raw(_r33, _r33)],
      '31/32 (left pad)': ['3043 021f$_r31 0220$_s32', _raw(_r31, _s32)],
      '1/1 tiny': ['3006 020101 020102', _raw('01', '02')],
      'zero r': ['3006 020100 020101', _raw('00', '01')],
    };
    vectors.forEach((name, v) {
      final raw = es256DerToRaw(_hex(v[0] as String));
      expect(raw, v[1], reason: name);
      expect(raw!.length, 64, reason: name);
    });
  });

  test('malformed DER vectors are rejected', () {
    final vectors = <String, String>{
      'long-form seq len 0x81 (non-minimal)': '308144 0220$_r32 0220$_s32',
      'BER indefinite length': '3080 0220$_r32 0220$_s32 0000',
      'trailing byte after seq': '3044 0220$_r32 0220$_s32 00',
      '3 integers in seq': '3047 0220$_r32 0220$_s32 020101',
      'wrong outer tag 0x31': '3144 0220$_r32 0220$_s32',
      'wrong int tag 0x03': '3044 0320$_r32 0220$_s32',
      'negative r minimal (0x8f..)': '3044 0220 8f${_rep('ee', 31)} 0220$_s32',
      'negative r (high bit, no pad)':
          '3044 0220 ff${_rep('ee', 31)} 0220$_s32',
      'non-minimal r (00 00 pad)': '3046 0222 00$_r33 0220$_s32',
      'redundant 00 before small r': '3044 0220 00$_r31 0220$_s32',
      'r 33 bytes no 00 lead': '3045 0221 01$_r32 0220$_s32',
      'r 34 bytes': '3046 0222 0000$_r32 0220$_s32',
      's 33 bytes no 00 lead': '3045 0220$_r32 0221 01$_s32',
      'r 34 bytes minimal': '3046 0222 0101$_r32 0220$_s32',
      's 34 bytes minimal': '3046 0220$_r32 0222 0101$_s32',
      's 33 bytes with 00 lead but no high bit': '3045 0220$_r32 0221 00$_s32',
      'truncated': '3044 0220$_r32 0220${_s32.substring(0, 40)}',
      'empty': '',
      // further cases that a re-encoding to canonical DER also rejects
      'zero length r': '3024 0200 0220$_s32',
      'zero length s': '3024 0220$_r32 0200',
      'empty sequence': '3000',
      'one integer only': '3022 0220$_r32',
      'long-form int len 0x81': '3045 028120$_r32 0220$_s32',
      'seq len too short': '3043 0220$_r32 0220$_s32',
      'seq len too long': '3045 0220$_r32 0220$_s32',
      'tag only': '30',
      'negative s': '3044 0220$_r32 0220 80${_rep('44', 31)}',
    };
    vectors.forEach((name, der) {
      expect(es256DerToRaw(_hex(der)), isNull, reason: name);
    });
  });

  test('the input is not changed', () {
    final der = _hex('3045 0221$_r33 0220$_s32');
    final copy = Uint8List.fromList(der);
    es256DerToRaw(der);
    expect(der, copy);
  });
}
