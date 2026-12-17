import 'dart:async';
import 'dart:io';

import 'approov_transport_core.dart';

class ApproovHttp2PinningCache {
  ApproovHttp2PinningCache(this._core);

  final ApproovTransportCore _core;
  final _cache = <String, ApproovPinningConfig>{};

  // the newest pinned config prepared for each origin, used for a new pinned connection. It is not cleared when
  // the config epoch changes, so that a request prepared just before the change still finds its pinning. The
  // adapter opens new pinned connections when the epoch changes, so a connection made with older pins is not reused.
  final _activeConfig = <String, ApproovPinningConfig>{};
  int _seenConfigEpoch = -1;

  /// Determines if a pinning config restricts the certificates of its host to a pinning security context.
  ///
  /// @param pinning is the pinning config to check
  /// @return true if the connection must use the pinning security context
  static bool isPinned(ApproovPinningConfig pinning) {
    return !pinning.pinningBypassed &&
        !pinning.forceNoConnection &&
        (pinning.securityContext != null);
  }

  Future<ApproovPinningConfig> prepare(
    Uri uri, {
    required bool shouldApplyPinning,
  }) async {
    _clearIfEpochChanged();

    // a bypassed request never changes the pinning of its origin
    if (!shouldApplyPinning) {
      return ApproovPinningConfig.bypassed(
        configEpoch: _core.currentConfigEpoch,
      );
    }

    final key = _key(uri, shouldApplyPinning: shouldApplyPinning);
    final cached = _cache[key];
    if (cached != null && cached.configEpoch == _core.currentConfigEpoch) {
      if (isPinned(cached)) _setActiveConfig(uri, cached);
      return cached;
    }

    final prepared = await _core.preparePinningForUri(uri);
    if (isPinned(prepared)) _setActiveConfig(uri, prepared);
    if (!prepared.forceNoConnection) {
      _cache[key] = prepared;
    }
    return prepared;
  }

  // sets the pinned config for new connections to the origin of a URI. A config prepared for an older config epoch
  // never replaces one of a newer epoch, as a slow preparation can finish after a faster one that read newer pins.
  void _setActiveConfig(Uri uri, ApproovPinningConfig pinning) {
    final key = _originKey(uri);
    final active = _activeConfig[key];
    if ((active == null) || (pinning.configEpoch >= active.configEpoch)) {
      _activeConfig[key] = pinning;
    }
  }

  /// Gets the newest pinned config prepared for the origin of a URI.
  ///
  /// @param uri is the URI to get the pinning for
  /// @return the pinned config, or null if there is none, for instance after the host was invalidated
  ApproovPinningConfig? lookup(Uri uri) {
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
