import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'approov_transport_core.dart';
import 'request_mutator.dart';

class ApproovMappedDioRequest {
  const ApproovMappedDioRequest({
    required this.request,
    required this.requestStream,
    required this.replayableBodyBytes,
  });

  final ApproovTransportRequest request;
  final Stream<Uint8List>? requestStream;
  final Uint8List? replayableBodyBytes;
}

class ApproovDioRequestMapper {
  const ApproovDioRequestMapper._();

  static Future<ApproovMappedDioRequest> fromDio(
    RequestOptions options,
    Stream<Uint8List>? requestStream, {
    required int maxBodyBytesForSigning,
    required ApproovBodySigningPolicy bodySigningPolicy,
    ApproovServiceMutator? mutator,
    bool? queryIsAppOwn,
  }) async {
    final headers = headersFromDio(options.headers);

    if (requestStream == null) {
      return ApproovMappedDioRequest(
        request: ApproovTransportRequest(
          method: options.method,
          uri: options.uri,
          headers: headers,
          bodyBytes: null,
          bodyIsStreaming: false,
          mutator: mutator,
          queryIsAppOwn: queryIsAppOwn,
        ),
        requestStream: null,
        replayableBodyBytes: null,
      );
    }

    switch (bodySigningPolicy) {
      case ApproovBodySigningPolicy.skipDigestForStreamingBodies:
        return ApproovMappedDioRequest(
          request: ApproovTransportRequest(
            method: options.method,
            uri: options.uri,
            headers: headers,
            bodyBytes: null,
            bodyIsStreaming: true,
            mutator: mutator,
            queryIsAppOwn: queryIsAppOwn,
          ),
          requestStream: requestStream,
          replayableBodyBytes: null,
        );
      case ApproovBodySigningPolicy.failIfBodyDigestRequiredAndStreaming:
      case ApproovBodySigningPolicy.bufferUpToLimit:
        // dio passes every body as a stream, so the body is buffered up to the limit and only a body over the limit
        // is treated as streaming
        final chunks = <Uint8List>[];
        var total = 0;
        final iterator = StreamIterator<Uint8List>(requestStream);
        while (await iterator.moveNext()) {
          final chunk = iterator.current;
          chunks.add(chunk);
          total += chunk.length;
          if (total > maxBodyBytesForSigning) {
            // a streaming body is rejected before Approov request preparation if the policy requires it
            if (bodySigningPolicy ==
                ApproovBodySigningPolicy.failIfBodyDigestRequiredAndStreaming) {
              await iterator.cancel();
              throw DioException(
                requestOptions: options,
                type: DioExceptionType.unknown,
                message: 'Request body over $maxBodyBytesForSigning bytes is '
                    'not allowed by the Approov body signing policy',
              );
            }
            return ApproovMappedDioRequest(
              request: ApproovTransportRequest(
                method: options.method,
                uri: options.uri,
                headers: headers,
                bodyBytes: null,
                bodyIsStreaming: true,
                mutator: mutator,
                queryIsAppOwn: queryIsAppOwn,
              ),
              requestStream: _streamFromBufferedPrefixAndIterator(
                chunks,
                iterator,
              ),
              replayableBodyBytes: null,
            );
          }
        }
        final bodyBytes = Uint8List(total);
        var offset = 0;
        for (final chunk in chunks) {
          bodyBytes.setRange(offset, offset + chunk.length, chunk);
          offset += chunk.length;
        }
        return ApproovMappedDioRequest(
          request: ApproovTransportRequest(
            method: options.method,
            uri: options.uri,
            headers: headers,
            bodyBytes: bodyBytes,
            bodyIsStreaming: false,
            mutator: mutator,
            queryIsAppOwn: queryIsAppOwn,
          ),
          requestStream: Stream<Uint8List>.fromIterable(chunks),
          replayableBodyBytes: bodyBytes,
        );
    }
  }

  static Stream<Uint8List> _streamFromBufferedPrefixAndIterator(
    List<Uint8List> prefix,
    StreamIterator<Uint8List> iterator,
  ) async* {
    try {
      for (final chunk in prefix) {
        yield chunk;
      }
      while (await iterator.moveNext()) {
        yield iterator.current;
      }
    } finally {
      await iterator.cancel();
    }
  }

  static Map<String, List<String>> headersFromDio(
    Map<String, dynamic> headers,
  ) {
    final result = <String, List<String>>{};
    for (final entry in headers.entries) {
      final value = entry.value;
      if (value == null) continue;
      if (value is Iterable) {
        result[entry.key] = value.map((item) => '$item').toList();
      } else {
        result[entry.key] = ['$value'];
      }
    }
    return result;
  }

  static Map<String, dynamic> headersToDio(
    Map<String, List<String>> headers, {
    bool lowercase = false,
  }) {
    final result = <String, dynamic>{};
    for (final entry in headers.entries) {
      final name = lowercase ? entry.key.toLowerCase() : entry.key;
      if (entry.value.length == 1) {
        result[name] = entry.value.single;
      } else {
        result[name] = List<String>.unmodifiable(entry.value);
      }
    }
    return result;
  }

  static Stream<Uint8List>? streamForPreparedRequest(
    ApproovPreparedRequest prepared,
    Stream<Uint8List>? originalReplayableStream,
  ) {
    if (prepared.bodyStream != null) return prepared.bodyStream;
    if (prepared.bodyBytes != null) {
      return Stream<Uint8List>.value(prepared.bodyBytes!);
    }
    return originalReplayableStream;
  }
}
