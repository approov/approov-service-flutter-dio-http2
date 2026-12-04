import 'dart:typed_data';

import 'package:approov_service_flutter_dio_http2/src/message_signing.dart';
import 'package:approov_service_flutter_dio_http2/src/structured_fields.dart';
import 'package:flutter_test/flutter_test.dart';

const _es256 = 'ecdsa-p256-sha256';
const _hs256 = 'hmac-sha256';

ApproovSigningContext _context(
        {Map<String, List<String>>? headers,
        String? traceIDHeaderName,
        String url = 'https://api.example.com/v1'}) =>
    ApproovSigningContext(
      requestMethod: 'POST',
      uri: Uri.parse(url),
      headers: headers ??
          const {
            'approov-token': ['token'],
            'approov-traceid': ['trace'],
            'content-type': ['application/json'],
          },
      bodyBytes: Uint8List.fromList([1, 2, 3]),
      tokenHeaderName: 'approov-token',
      traceIDHeaderName: traceIDHeaderName,
    );

List<String> _components(SignatureParameters params) =>
    params.componentIdentifiers
        .map((item) => item.bareItem.value as String)
        .toList();

void main() {
  group('algorithms', () {
    test('a bare factory signs with the account key only', () {
      final factory = SignatureParametersFactory();
      expect(factory.getAlgs(), [_hs256]);
      expect(factory.build(_context()).algorithmIdentifier, _hs256);
    });

    test('the default factory signs with the install key only', () {
      final factory = SignatureParametersFactory.generateDefaultFactory();
      expect(factory.getAlgs(), [_es256]);
      expect(factory.build(_context()).algorithmIdentifier, _es256);
    });

    test('install only, account only and both', () {
      final factory = SignatureParametersFactory();
      expect(factory.setUseInstallMessageSigning().getAlgs(), [_es256]);
      expect(factory.setUseAccountMessageSigning().getAlgs(), [_hs256]);
      expect(factory.setUseInstallAndAccountMessageSigning().getAlgs(),
          [_es256, _hs256]);
      expect(factory.setUseInstallMessageSigning().getAlgs(), [_es256]);
    });

    test('getAlgs returns a new list each time', () {
      final factory = SignatureParametersFactory();
      factory.getAlgs().add('other');
      expect(factory.getAlgs(), [_hs256]);
    });

    test('with both algorithms build leaves the alg out', () {
      final factory =
          SignatureParametersFactory().setUseInstallAndAccountMessageSigning();
      expect(factory.build(_context()).algorithmIdentifier, isNull);
    });

    test('build sets the alg that is given', () {
      final factory =
          SignatureParametersFactory().setUseInstallAndAccountMessageSigning();
      expect(
          factory.build(_context(), alg: _es256).algorithmIdentifier, _es256);
      expect(
          factory.build(_context(), alg: _hs256).algorithmIdentifier, _hs256);
    });

    test('a single algorithm factory keeps the alg of the base parameters',
        () {
      final base = SignatureParameters()
        ..addComponentIdentifier('@method')
        ..setAlg('rsa-pss-sha512');
      final factory = SignatureParametersFactory().setBaseParameters(base);
      expect(factory.build(_context()).algorithmIdentifier, 'rsa-pss-sha512');
      final install =
          SignatureParametersFactory.generateDefaultFactory(overrideBase: base);
      expect(install.build(_context()).algorithmIdentifier, 'rsa-pss-sha512');
      final signing = ApproovMessageSigning()..setDefaultFactory(install);
      expect(signing.algsFor(Uri.parse('https://api.example.com/v1'),
          install.build(_context())), ['rsa-pss-sha512']);
    });

    test('build rejects an unknown alg', () {
      expect(() => SignatureParametersFactory().build(_context(), alg: 'rsa'),
          throwsA(isA<UnsupportedSignatureAlgorithmException>()));
    });

    test('a per alg copy keeps every other parameter', () {
      final params = SignatureParametersFactory.generateCombinedFactory()
          .build(_context());
      final install = SignatureParameters.copy(params)..setAlg(_es256);
      final account = SignatureParameters.copy(params)..setAlg(_hs256);
      expect(_components(install), _components(params));
      expect(_components(account), _components(params));
      expect(params.algorithmIdentifier, isNull);
    });
  });

  group('signature ids', () {
    test('each alg has its signature id', () {
      expect(ApproovMessageSigning.signatureIdForAlg(_es256), 'install');
      expect(ApproovMessageSigning.signatureIdForAlg(_hs256), 'account');
      expect(() => ApproovMessageSigning.signatureIdForAlg('rsa'),
          throwsA(isA<UnsupportedSignatureAlgorithmException>()));
    });
  });

  group('default and combined factories', () {
    test('the default factory covers what it covered before', () {
      final params =
          SignatureParametersFactory.generateDefaultFactory().build(_context());
      expect(_components(params), [
        '@method',
        '@target-uri',
        'approov-token',
        'content-type',
        'content-digest',
      ]);
    });

    test('the combined factory is the default factory with both algs', () {
      final factory = SignatureParametersFactory.generateCombinedFactory();
      expect(factory.getAlgs(), [_es256, _hs256]);
      final context = _context(traceIDHeaderName: 'approov-traceid');
      expect(
          _components(factory.build(context)),
          _components(SignatureParametersFactory.generateDefaultFactory()
              .build(context)));
    });

    // spec 3.3: the default covered components include the trace header when present
    test('the trace ID header is covered by default when present', () {
      for (final factory in [
        SignatureParametersFactory.generateDefaultFactory(),
        SignatureParametersFactory.generateCombinedFactory(),
      ]) {
        final params =
            factory.build(_context(traceIDHeaderName: 'approov-traceid'));
        expect(_components(params).sublist(0, 4),
            ['@method', '@target-uri', 'approov-token', 'approov-traceid']);
      }
    });
  });

  group('trace ID header', () {
    test('it is covered after the token header when enabled', () {
      final params = SignatureParametersFactory.generateDefaultFactory()
          .setAddApproovTraceIDHeader(true)
          .build(_context(traceIDHeaderName: 'Approov-TraceID'));
      expect(_components(params).sublist(0, 4),
          ['@method', '@target-uri', 'approov-token', 'approov-traceid']);
    });

    test('it is not covered when the request does not carry it', () {
      final factory = SignatureParametersFactory.generateDefaultFactory()
          .setAddApproovTraceIDHeader(true);
      final noName = factory.build(_context());
      final noHeader = factory
          .build(_context(traceIDHeaderName: 'approov-traceid', headers: const {
        'approov-token': ['token']
      }));
      expect(_components(noName), isNot(contains('approov-traceid')));
      expect(_components(noHeader), isNot(contains('approov-traceid')));
    });
  });

  group('host factories', () {
    test('host keys are not case sensitive', () {
      final hostFactory = SignatureParametersFactory();
      final signing = ApproovMessageSigning()
          .setDefaultFactory(
              SignatureParametersFactory.generateDefaultFactory())
          .putHostFactory('API.Example.COM', hostFactory);
      expect(signing.factoryFor(Uri.parse('https://api.example.com/x')),
          same(hostFactory));
      expect(signing.factoryFor(Uri.parse('https://API.EXAMPLE.com/x')),
          same(hostFactory));
      expect(signing.factoryFor(Uri.parse('https://other.example.com/x')),
          isNot(same(hostFactory)));
    });

    test('a null factory removes the host or default factory', () {
      final signing = ApproovMessageSigning()
          .setDefaultFactory(SignatureParametersFactory())
          .putHostFactory('api.example.com', SignatureParametersFactory());
      signing.putHostFactory('api.example.com', null);
      expect(
          signing.factoryFor(Uri.parse('https://api.example.com/')), isNotNull);
      signing.setDefaultFactory(null);
      expect(signing.factoryFor(Uri.parse('https://api.example.com/')), isNull);
      expect(
          signing.buildParametersFor(
              Uri.parse('https://api.example.com/'), _context()),
          isNull);
    });

    test('algsFor gives the alg of the parameters or of the factory', () {
      final signing = ApproovMessageSigning().setDefaultFactory(
          SignatureParametersFactory.generateCombinedFactory());
      final uri = Uri.parse('https://api.example.com/v1');
      final params = signing.buildParametersFor(uri, _context())!;
      expect(signing.algsFor(uri, params), [_es256, _hs256]);
      expect(
          signing.algsFor(
              uri, SignatureParameters.copy(params)..setAlg(_hs256)),
          [_hs256]);
    });

    test('the Signature-Input value of one alg is unchanged', () {
      final base = SignatureParameters()
        ..addComponentIdentifier('@method')
        ..addComponentIdentifier('@target-uri');
      final params = SignatureParametersFactory()
          .setBaseParameters(base)
          .setUseInstallMessageSigning()
          .build(_context());
      expect(params.serializeComponentValue(),
          '("@method" "@target-uri");alg="$_es256"');
      expect(SfInnerList(params.componentIdentifiers).serialize(),
          '("@method" "@target-uri")');
    });
  });
}
