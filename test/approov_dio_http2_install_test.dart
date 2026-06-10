import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('install assigns and returns adapter', () {
    final dio = Dio();

    final adapter = ApproovDioHttp2.install(dio);

    expect(dio.httpClientAdapter, same(adapter));
    expect(adapter, isA<ApproovDioHttp2Adapter>());
  });
}
