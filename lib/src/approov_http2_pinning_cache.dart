import 'dart:async';
import 'dart:io';

import 'approov_transport_core.dart';

class ApproovHttp2PinningCache {
  ApproovHttp2PinningCache(this._core);

  final ApproovTransportCore _core;
  final _cache = <String, ApproovPinningConfig>{};
  int _seenConfigEpoch = -1;

  Future<ApproovPinningConfig> prepare(
    Uri uri, {
    required bool shouldApplyPinning,
  }) async {
    _clearIfEpochChanged();
    if (!shouldApplyPinning) {
      return ApproovPinningConfig.bypassed(
        configEpoch: _core.currentConfigEpoch,
      );
    }

    final key = _key(uri, shouldApplyPinning: true);
    final cached = _cache[key];
    if (cached != null && cached.configEpoch == _core.currentConfigEpoch) {
      return cached;
    }

    final prepared = await _core.preparePinningForUri(uri);
    if (!prepared.forceNoConnection) {
      _cache[key] = prepared;
    }
    return prepared;
  }

  ApproovPinningConfig? lookup(Uri uri) {
    _clearIfEpochChanged();
    return _cache[_key(uri, shouldApplyPinning: true)];
  }

  void invalidateHost(String host) {
    _core.invalidatePinningForHost(host);
    _cache.removeWhere((key, _) => key.contains('://$host:'));
  }

  bool handleBadCertificate(X509Certificate certificate, String host, int port) {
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
    _seenConfigEpoch = _core.currentConfigEpoch;
  }

  void _clearIfEpochChanged() {
    final epoch = _core.currentConfigEpoch;
    if (_seenConfigEpoch != epoch) {
      _cache.clear();
      _seenConfigEpoch = epoch;
    }
  }

  String _key(Uri uri, {required bool shouldApplyPinning}) {
    final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
    return '${uri.scheme}://${uri.host}:$port|p:${shouldApplyPinning ? 1 : 0}'
        '|e:${_core.currentConfigEpoch}';
  }
}
