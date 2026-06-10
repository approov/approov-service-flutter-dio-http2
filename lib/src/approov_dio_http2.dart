import 'package:dio/dio.dart';

import 'approov_dio_http2_adapter.dart';
import 'approov_transport_core.dart';

class ApproovDioHttp2 {
  const ApproovDioHttp2._();

  static ApproovDioHttp2Adapter install(
    Dio dio, {
    ApproovTransportCore? core,
    ApproovHttp2FallbackPolicy fallbackPolicy =
        ApproovHttp2FallbackPolicy.protectedHttp1,
    ApproovRedirectPolicy redirectPolicy = ApproovRedirectPolicy.manual,
    ApproovBodySigningPolicy bodySigningPolicy =
        ApproovBodySigningPolicy.bufferUpToLimit,
    int maxBodyBytesForSigning = 1024 * 1024,
    Duration idleTimeout = const Duration(seconds: 15),
    Duration handshakeTimeout = const Duration(seconds: 15),
  }) {
    final adapter = ApproovDioHttp2Adapter(
      core: core,
      fallbackPolicy: fallbackPolicy,
      redirectPolicy: redirectPolicy,
      bodySigningPolicy: bodySigningPolicy,
      maxBodyBytesForSigning: maxBodyBytesForSigning,
      idleTimeout: idleTimeout,
      handshakeTimeout: handshakeTimeout,
    );
    dio.httpClientAdapter = adapter;
    return adapter;
  }
}
