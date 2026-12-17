import 'package:approov_service_flutter_dio_http2/src/message_signing.dart';
import 'package:approov_service_flutter_dio_http2/src/structured_fields.dart';
import 'package:flutter_test/flutter_test.dart';

ApproovSigningContext _context(Uri uri) => ApproovSigningContext(
      requestMethod: 'get',
      uri: uri,
      headers: const {},
      bodyBytes: null,
      tokenHeaderName: null,
    );

String? _value(Uri uri, String component) =>
    _context(uri).getComponentValue(SfItem.string(component));

String? _of(String url, String component) => _value(Uri.parse(url), component);

void main() {
  group('default port', () {
    test('an explicit https port 443 is left out', () {
      const url = 'https://API.Example.com:443/v1?a=b';
      expect(_of(url, '@target-uri'), 'https://api.example.com/v1?a=b');
      expect(_of(url, '@authority'), 'api.example.com');
    });

    test('an explicit http port 80 is left out', () {
      expect(_of('http://h:80/p', '@target-uri'), 'http://h/p');
      expect(_of('http://h:80/p', '@authority'), 'h');
    });

    test('an upper case scheme with its default port is normalised', () {
      expect(_of('HTTPS://h:443/x', '@target-uri'), 'https://h/x');
      expect(_of('HTTPS://h:443/x', '@scheme'), 'https');
    });

    test('a URI built with the default port leaves it out', () {
      final uri = Uri(scheme: 'https', host: 'h', port: 443, path: '/x');
      expect(_value(uri, '@target-uri'), 'https://h/x');
      expect(_value(uri, '@authority'), 'h');
    });

    test('a URI resolved against a base leaves the default port out', () {
      final uri = Uri.parse('https://h/base').resolve('https://other:443/x');
      expect(_value(uri, '@target-uri'), 'https://other/x');
    });

    test('a default port of the other scheme is kept', () {
      expect(_of('https://h:80/p', '@target-uri'), 'https://h:80/p');
      expect(_of('https://h:80/p', '@authority'), 'h:80');
      expect(_of('http://h:443/p', '@authority'), 'h:443');
    });

    test('a non default port is kept', () {
      expect(_of('https://h:8443/p', '@target-uri'), 'https://h:8443/p');
      expect(_of('https://h:8443/p', '@authority'), 'h:8443');
    });
  });

  group('fragment', () {
    const url = 'https://h/v1?a=b#frag';

    test('the fragment is never part of the target URI', () {
      expect(_of(url, '@target-uri'), 'https://h/v1?a=b');
      expect(_of('https://h/v1#frag', '@target-uri'), 'https://h/v1');
      expect(_of('https://h/v1#', '@target-uri'), 'https://h/v1');
    });

    test('the fragment is never part of the other components', () {
      expect(_of(url, '@request-target'), '/v1?a=b');
      expect(_of(url, '@path'), '/v1');
      expect(_of(url, '@query'), '?a=b');
    });
  });

  group('empty path', () {
    test('an empty path signs as /', () {
      expect(_of('https://h', '@target-uri'), 'https://h/');
      expect(_of('https://h', '@path'), '/');
      expect(_of('https://h', '@request-target'), '/');
      expect(_of('https://h?a=b', '@target-uri'), 'https://h/?a=b');
      expect(_of('https://h?a=b', '@request-target'), '/?a=b');
      expect(_of('https://h:443#f', '@target-uri'), 'https://h/');
    });
  });

  group('IPv6', () {
    test('the authority of an IPv6 host has brackets', () {
      expect(_of('https://[::1]/x', '@authority'), '[::1]');
      expect(_of('https://[::1]:443/x', '@authority'), '[::1]');
      expect(_of('https://[::1]:8443/x', '@authority'), '[::1]:8443');
      expect(_of('https://[2001:DB8::1]/x', '@authority'), '[2001:db8::1]');
    });

    test('the target URI of an IPv6 host has brackets', () {
      expect(_of('https://[::1]:443/x', '@target-uri'), 'https://[::1]/x');
      expect(
          _of('https://[::1]:8443/x', '@target-uri'), 'https://[::1]:8443/x');
    });
  });

  group('query', () {
    test('the query has its leading ?', () {
      expect(_of('https://h/p?a=b&c=d', '@query'), '?a=b&c=d');
    });

    test('no query is a lone ?', () {
      expect(_of('https://h/p', '@query'), '?');
    });

    test('an empty query is a lone ?', () {
      expect(_of('https://h/p?', '@query'), '?');
      expect(_of('https://h/p?', '@request-target'), '/p?');
      expect(_of('https://h/p?', '@target-uri'), 'https://h/p?');
    });

    test('the query keeps its percent-encoding', () {
      expect(_of('https://h/p?q=a%20b+c', '@query'), '?q=a%20b+c');
      expect(
          _of('https://h/p?q=a%20b+c', '@target-uri'), 'https://h/p?q=a%20b+c');
    });
  });

  test('the method is upper case', () {
    expect(_of('https://h/p', '@method'), 'GET');
  });
}
