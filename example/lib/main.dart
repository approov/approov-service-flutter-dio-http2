import 'dart:async';

import 'package:approov_service_flutter_dio_http2/approov_service_flutter_dio_http2.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

void main() {
  runApp(const ExampleApp());
}

class ExampleApp extends StatefulWidget {
  const ExampleApp({super.key});

  @override
  State<ExampleApp> createState() => _ExampleAppState();
}

class _ExampleAppState extends State<ExampleApp> {
  final _dio = Dio();
  String _status = 'Idle';

  @override
  void initState() {
    super.initState();
    _dio.httpClientAdapter = ApproovDioHttp2Adapter(
      fallbackPolicy: ApproovHttp2FallbackPolicy.protectedHttp1,
      redirectPolicy: ApproovRedirectPolicy.manual,
      bodySigningPolicy: ApproovBodySigningPolicy.bufferUpToLimit,
    );
  }

  Future<void> _initializeAndFetch() async {
    setState(() => _status = 'Initializing');
    try {
      await ApproovService.initialize('<initial-config>');
      final response = await _dio.get('https://api.example.com/v1/data');
      setState(() => _status = 'GET ${response.statusCode}');
    } catch (error) {
      setState(() => _status = '$error');
    }
  }

  Future<void> _post() async {
    setState(() => _status = 'Posting');
    try {
      final response = await _dio.post(
        'https://api.example.com/v1/data',
        data: {'hello': 'world'},
      );
      setState(() => _status = 'POST ${response.statusCode}');
    } catch (error) {
      setState(() => _status = '$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('Approov Dio HTTP/2')),
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilledButton(
                onPressed: _initializeAndFetch,
                child: const Text('Initialize and GET'),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: _post,
                child: const Text('POST'),
              ),
              const SizedBox(height: 24),
              Text(_status),
            ],
          ),
        ),
      ),
    );
  }
}
