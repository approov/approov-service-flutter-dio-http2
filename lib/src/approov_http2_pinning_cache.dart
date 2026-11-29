import 'dart:async';
import 'dart:io';

import 'approov_transport_core.dart';

class ApproovHttp2PinningCache {
  ApproovHttp2PinningCache(this._core);

  final ApproovTransportCore _core;
  final _cache = <String, ApproovPinningConfig>{};
  final _activeConfig = <String, ApproovPinningConfig>{};
  int _seenConfigEpoch = -1;

  Future<ApproovPinningConfig> prepare(
    Uri uri, {
    required bool shouldApplyPinning,
  }) async {
    _clearIfEpochChanged();
    if (!shouldApplyPinning) {
      final bypassed = ApproovPinningConfig.bypassed(
        configEpoch: _core.currentConfigEpoch,
      );
      _activeConfig[_originKey(uri)] = bypassed;
      return bypassed;
    }

    final key = _key(uri, shouldApplyPinning: shouldApplyPinning);
    final cached = _cache[key];
    if (cached != null && cached.configEpoch == _core.currentConfigEpoch) {
      _activeConfig[_originKey(uri)] = cached;
      return cached;
    }

    final prepared = await _core.preparePinningForUri(uri);
    _activeConfig[_originKey(uri)] = prepared;
    if (!prepared.forceNoConnection) {
      _cache[key] = prepared;
    }
    return prepared;
  }

  ApproovPinningConfig? lookup(Uri uri) {
    _clearIfEpochChanged();
    return _activeConfig[_originKey(uri)];
  }

  void invalidateHost(String host) {
    // host names are matched regardless of case
    final normalizedHost = host.toLowerCase();
    _core.invalidatePinningForHost(normalizedHost);
    _cache.removeWhere((key, _) => key.contains('://$normalizedHost:'));
    _activeConfig.removeWhere((key, _) => key.contains('://$normalizedHost:'));
  }

  // the config epoch the cached pinning belongs to
  int get configEpoch => _core.currentConfigEpoch;

  bool handleBadCertificate(
      X509Certificate certificate, String host, int port) {
    final callback = lookup(Uri(scheme: 'https', host: host, port: port))
        ?.badCertificateCallback;
    invalidateHost(host);
    if (callback != null) {
      callback(certificate, host, port);
    }
    return false;
  }

  void clear() {
    _cache.clear();
    _activeConfig.clear();
    _seenConfigEpoch = _core.currentConfigEpoch;
  }

  void _clearIfEpochChanged() {
    final epoch = _core.currentConfigEpoch;
    if (_seenConfigEpoch != epoch) {
      _cache.clear();
      _activeConfig.clear();
      _seenConfigEpoch = epoch;
    }
  }

  String _key(Uri uri, {required bool shouldApplyPinning}) {
    return '${_originKey(uri)}|p:${shouldApplyPinning ? 1 : 0}'
        '|e:${_core.currentConfigEpoch}';
  }

  String originKey(Uri uri) => _originKey(uri);

  String _originKey(Uri uri) {
    final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
    return '${uri.scheme}://${uri.host.toLowerCase()}:$port';
  }
}
