import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:collection/collection.dart' show mergeSort;
import 'package:crypto/crypto.dart';

import 'structured_fields.dart';

/// Builds a component identifier item with optional Structured Fields parameters.
SfItem _buildComponentIdentifier(
    String value, Map<String, dynamic>? parameters) {
  return SfItem.string(value, parameters);
}

/// Extracts the string value from a Structured Field component identifier.
String _componentIdentifierValue(SfItem item) {
  final bareItem = item.bareItem;
  if (bareItem.type != SfBareItemType.string) {
    throw StateError('Component identifiers must be sf-string values');
  }
  return bareItem.value as String;
}

/// Thrown when a body digest that is configured as required cannot be made. This error fails the request,
/// while other message signing errors let the request continue without a signature.
class RequiredBodyDigestException extends StateError {
  /// Creates the exception.
  ///
  /// @param message is the reason the digest cannot be made
  RequiredBodyDigestException(String message) : super(message);
}

/// Thrown when the signature algorithm is unknown or missing. This error fails the request, so that a
/// configuration error does not silently stop message signing.
class UnsupportedSignatureAlgorithmException extends StateError {
  /// Creates the exception.
  ///
  /// @param message is the reason the algorithm cannot be used
  UnsupportedSignatureAlgorithmException(String message) : super(message);
}

/// Holds configuration for message signature parameters, mirroring the Swift implementation.
class SignatureParameters {
  /// Creates an empty set of signature parameters.
  SignatureParameters()
      : _componentIdentifiers = <SfItem>[],
        _parameters = LinkedHashMap<String, SfBareItem>();

  /// Creates a deep copy of another `SignatureParameters` instance.
  SignatureParameters.copy(SignatureParameters other)
      : _componentIdentifiers = List<SfItem>.from(other._componentIdentifiers),
        _parameters = LinkedHashMap<String, SfBareItem>.from(other._parameters),
        debugMode = other.debugMode;

  final List<SfItem> _componentIdentifiers;
  final LinkedHashMap<String, SfBareItem> _parameters;

  bool debugMode = false;

  /// Returns the configured signing algorithm identifier (`alg` parameter), if any.
  String? get algorithmIdentifier {
    final algItem = _parameters['alg'];
    if (algItem == null) return null;
    if (algItem.type != SfBareItemType.string) {
      throw StateError('alg parameter must be an sf-string');
    }
    return algItem.value as String;
  }

  /// The ordered list of Structured Field components that will be signed.
  List<SfItem> get componentIdentifiers =>
      List.unmodifiable(_componentIdentifiers);

  /// Adds a component identifier to the signature, avoiding duplicates.
  void addComponentIdentifier(String identifier,
      {Map<String, dynamic>? parameters}) {
    final normalized =
        identifier.startsWith('@') ? identifier : identifier.toLowerCase();
    final candidateParameters = SfParameters(parameters);
    // Skip adding duplicate component identifiers that only differ in letter case or parameter identity.
    if (_componentIdentifiers.any(
      (item) =>
          _componentIdentifierMatches(item, normalized, candidateParameters),
    )) {
      return;
    }
    _componentIdentifiers
        .add(_buildComponentIdentifier(normalized, parameters));
  }

  /// Returns whether the candidate `SfItem` matches an existing component.
  bool _componentIdentifierMatches(
      SfItem item, String value, SfParameters candidate) {
    if (_componentIdentifierValue(item) != value) return false;
    return _parametersMatch(item.parameters, candidate);
  }

  /// Compares two Structured Field parameter sets for equality.
  bool _parametersMatch(SfParameters existing, SfParameters candidate) {
    final existingMap = existing.asMap();
    final candidateMap = candidate.asMap();
    // Structured Field parameters are only equal when both name and serialized value match.
    if (existingMap.length != candidateMap.length) return false;
    for (final entry in candidateMap.entries) {
      final existingValue = existingMap[entry.key];
      if (existingValue == null) return false;
      if (existingValue.serialize() != entry.value.serialize()) return false;
    }
    return true;
  }

  /// Sets the `alg` parameter that advertises the signing algorithm. hmac-sha256 / ecdsa-p256-sha256
  void setAlg(String value) {
    _parameters['alg'] = SfBareItem.string(value);
  }

  /// Records the `created` timestamp parameter in seconds.
  void setCreated(int timestampSeconds) {
    _parameters['created'] = SfBareItem.integer(timestampSeconds);
  }

  /// Records the `expires` timestamp parameter in seconds.
  void setExpires(int timestampSeconds) {
    _parameters['expires'] = SfBareItem.integer(timestampSeconds);
  }

  /// Sets the `keyid` parameter to identify the signing key.
  void setKeyId(String keyId) {
    _parameters['keyid'] = SfBareItem.string(keyId);
  }

  /// Sets the `nonce` parameter used for replay protection.
  void setNonce(String nonce) {
    _parameters['nonce'] = SfBareItem.string(nonce);
  }

  /// Sets the optional `tag` parameter carried with the signature.
  void setTag(String tag) {
    _parameters['tag'] = SfBareItem.string(tag);
  }

  /// Returns the Structured Field identifier used for the `Signature-Params` entry.
  SfItem signatureParamsIdentifier() =>
      _buildComponentIdentifier('@signature-params', null);

  /// Serializes the signature parameters into the canonical inner list representation.
  String serializeComponentValue() => toInnerList().serialize();

  /// Gets the signature parameters as the Structured Field inner list used for a Signature-Input member.
  ///
  /// @return the inner list of the covered components with the signature parameters
  SfInnerList toInnerList() {
    final parameters = _parameters.isEmpty ? null : _parameters;
    return SfInnerList(_componentIdentifiers, parameters);
  }
}

/// One signature of a request, to be added to the Signature and Signature-Input headers.
class ApproovSignatureEntry {
  /// Creates a signature entry.
  ///
  /// @param label is the signature identifier, such as "install" or "account"
  /// @param parameters is the signature parameters the signature was made with, including its alg
  /// @param signature is the signature bytes
  /// @param signatureBase is the signature base that was signed, or null to leave it out of the
  /// Signature-Base-Digest header
  ApproovSignatureEntry(this.label, this.parameters, this.signature,
      {this.signatureBase});

  final String label;
  final SignatureParameters parameters;
  final Uint8List signature;
  final String? signatureBase;
}

/// The Signature, Signature-Input and Signature-Base-Digest header values of a signed request.
class ApproovSignatureHeaders {
  ApproovSignatureHeaders._(
      this.signature, this.signatureInput, this.signatureBaseDigest);

  // the Signature header value, a dictionary of Byte Sequence members
  final String signature;

  // the Signature-Input header value, a dictionary of inner list members
  final String signatureInput;

  // the Signature-Base-Digest debug header value, a dictionary of the SHA-256 digests of the signature bases,
  // or null if no entry has a signature base
  final String? signatureBaseDigest;

  /// Builds the header values for the signatures of a request. Each signature is a member of the same
  /// Structured Field Dictionaries, with the install signature first and the account signature second.
  ///
  /// @param entries is the signatures of the request
  /// @return the header values
  /// @throws ArgumentError if there is no entry or a label is repeated
  static ApproovSignatureHeaders build(List<ApproovSignatureEntry> entries) {
    if (entries.isEmpty) {
      throw ArgumentError('No signature to add');
    }

    // put the install signature first and the account signature second, keeping any other in its order
    int rank(ApproovSignatureEntry entry) {
      if (entry.label == ApproovMessageSigning.sigIdInstall) return 0;
      if (entry.label == ApproovMessageSigning.sigIdAccount) return 1;
      return 2;
    }

    final ordered = List<ApproovSignatureEntry>.of(entries);
    mergeSort(ordered, compare: (a, b) => rank(a).compareTo(rank(b)));

    // collect the dictionary members of each header
    final signatures = LinkedHashMap<String, SfDictionaryMember>();
    final inputs = LinkedHashMap<String, SfDictionaryMember>();
    final digests = LinkedHashMap<String, SfDictionaryMember>();
    for (final entry in ordered) {
      if (signatures.containsKey(entry.label)) {
        throw ArgumentError('Repeated signature label: ${entry.label}');
      }
      signatures[entry.label] =
          SfDictionaryMember.item(SfItem.byteSequence(entry.signature));
      inputs[entry.label] =
          SfDictionaryMember.innerList(entry.parameters.toInnerList());
      final base = entry.signatureBase;
      if (base != null) {
        final digest = sha256.convert(utf8.encode(base)).bytes;
        digests[entry.label] = SfDictionaryMember.item(
            SfItem.byteSequence(Uint8List.fromList(digest)));
      }
    }
    return ApproovSignatureHeaders._(
        SfDictionary(signatures).serialize(),
        SfDictionary(inputs).serialize(),
        digests.isEmpty ? null : SfDictionary(digests).serialize());
  }
}

/// Configures how signature parameters are generated for requests.
class SignatureParametersFactory {
  /// Creates a factory for building `SignatureParameters` instances.
  SignatureParametersFactory();

  SignatureParameters? _baseParameters;
  String? _bodyDigestAlgorithm;
  bool _bodyDigestRequired = false;

  // true to produce the install message signature (ECDSA P-256 with the per installation key)
  bool _useInstallMessageSigning = false;

  // true to produce the account message signature (HMAC-SHA256 with the account key), so that a bare
  // factory produces the account signature only
  bool _useAccountMessageSigning = true;
  bool _addCreated = false;
  int _expiresLifetimeSeconds = 0;
  bool _addApproovTokenHeader = false;

  // true to add the Approov trace ID header to the covered components when the request carries it
  bool _addApproovTraceIDHeader = false;
  final List<String> _optionalHeaders = <String>[];
  bool _debugMode = false;

  /// Seeds the factory with base parameters that are cloned per build.
  SignatureParametersFactory setBaseParameters(SignatureParameters base) {
    _baseParameters = SignatureParameters.copy(base);
    return this;
  }

  /// Configures body digest requirements and the hashing algorithm.
  SignatureParametersFactory setBodyDigestConfig(String? algorithm,
      {required bool required}) {
    if (algorithm != null &&
        algorithm != SignatureDigest.sha256.identifier &&
        algorithm != SignatureDigest.sha512.identifier) {
      throw ArgumentError('Unsupported body digest algorithm: $algorithm');
    }
    _bodyDigestAlgorithm = algorithm;
    _bodyDigestRequired = required;
    return this;
  }

  /// Sets the factory to produce only the install message signature (ECDSA P-256).
  ///
  /// @return this factory for method chaining
  SignatureParametersFactory setUseInstallMessageSigning() {
    _useInstallMessageSigning = true;
    _useAccountMessageSigning = false;
    return this;
  }

  /// Sets the factory to produce only the account message signature (HMAC-SHA256). This is the default of a
  /// newly constructed factory.
  ///
  /// @return this factory for method chaining
  SignatureParametersFactory setUseAccountMessageSigning() {
    _useInstallMessageSigning = false;
    _useAccountMessageSigning = true;
    return this;
  }

  /// Sets the factory to produce both the install and the account message signatures, as the members
  /// "install" and "account" of the same Signature and Signature-Input headers over the same covered
  /// components.
  ///
  /// @return this factory for method chaining
  SignatureParametersFactory setUseInstallAndAccountMessageSigning() {
    _useInstallMessageSigning = true;
    _useAccountMessageSigning = true;
    return this;
  }

  /// Gets the signature algorithms of this factory, in the order the signatures are added to the request.
  ///
  /// @return a new list of the algorithm identifiers
  /// @throws StateError if no signature is enabled
  List<String> getAlgs() {
    final algs = <String>[];
    if (_useInstallMessageSigning) algs.add(ApproovMessageSigning.algES256);
    if (_useAccountMessageSigning) algs.add(ApproovMessageSigning.algHS256);
    if (algs.isEmpty) {
      throw StateError('No message signing algorithm is enabled');
    }
    return algs;
  }

  /// Enables or disables emitting the `created` parameter.
  SignatureParametersFactory setAddCreated(bool addCreated) {
    _addCreated = addCreated;
    return this;
  }

  /// Sets the validity window for the `expires` parameter.
  SignatureParametersFactory setExpiresLifetime(int seconds) {
    _expiresLifetimeSeconds = seconds;
    return this;
  }

  /// Controls whether the Approov token header is added to the component list.
  SignatureParametersFactory setAddApproovTokenHeader(bool add) {
    _addApproovTokenHeader = add;
    return this;
  }

  /// Sets whether the Approov trace ID header is added to the covered components when the request carries it.
  /// This is off by default.
  ///
  /// @param add is true to cover the Approov trace ID header
  /// @return this factory for method chaining
  SignatureParametersFactory setAddApproovTraceIDHeader(bool add) {
    _addApproovTraceIDHeader = add;
    return this;
  }

  /// Adds additional headers to sign when present on the request.
  SignatureParametersFactory addOptionalHeaders(List<String> headers) {
    for (final header in headers) {
      final normalized = header.toLowerCase();
      if (!_optionalHeaders.contains(normalized)) {
        _optionalHeaders.add(normalized);
      }
    }
    return this;
  }

  /// Enables or disables debug mode on the produced parameters.
  SignatureParametersFactory setDebugMode(bool debugMode) {
    _debugMode = debugMode;
    return this;
  }

  /// Builds the signature parameters for a request. If the base parameters carry an algorithm then the
  /// parameters keep it. Otherwise, if the factory has one algorithm then the parameters carry it, and if the
  /// factory has both algorithms then the parameters carry no algorithm, and the caller makes a copy for each
  /// algorithm of getAlgs() with SignatureParameters.copy and setAlg, so that each signature covers the same
  /// components.
  ///
  /// @param context is the request to be signed
  /// @param alg is the algorithm to set on the parameters, or null to use the algorithm of the factory
  /// @return the signature parameters
  /// @throws UnsupportedSignatureAlgorithmException if alg is not a supported algorithm
  /// @throws RequiredBodyDigestException if a body digest configured as required cannot be made
  SignatureParameters build(ApproovSigningContext context, {String? alg}) {
    final params = _baseParameters != null
        ? SignatureParameters.copy(_baseParameters!)
        : SignatureParameters();
    params.debugMode = _debugMode;
    if (alg != null) {
      // check the algorithm is supported before it is used
      ApproovMessageSigning.signatureIdForAlg(alg);
      params.setAlg(alg);
    } else if ((params.algorithmIdentifier == null) &&
        (_useInstallMessageSigning != _useAccountMessageSigning)) {
      // a single algorithm is set on the parameters unless the base parameters carry one, while both
      // algorithms leave it to the caller
      params.setAlg(_useAccountMessageSigning
          ? ApproovMessageSigning.algHS256
          : ApproovMessageSigning.algES256);
    }

    final now = (context.signatureTimeMs ??
            DateTime.now().toUtc().millisecondsSinceEpoch) ~/
        1000;
    if (_addCreated) params.setCreated(now);
    if (_expiresLifetimeSeconds > 0)
      params.setExpires(now + _expiresLifetimeSeconds);

    if (_addApproovTokenHeader) {
      final tokenHeader = context.tokenHeaderName;
      if (tokenHeader != null && context.hasField(tokenHeader)) {
        params.addComponentIdentifier(tokenHeader);
      }
    }

    if (_addApproovTraceIDHeader) {
      final traceIDHeader = context.traceIDHeaderName;
      if ((traceIDHeader != null) && context.hasField(traceIDHeader)) {
        params.addComponentIdentifier(traceIDHeader);
      }
    }

    for (final header in _optionalHeaders) {
      if (!context.hasField(header)) continue;
      if (header == 'content-length') {
        final hasBodyBytes =
            context.bodyBytes != null && context.bodyBytes!.isNotEmpty;
        final contentLengthValue =
            context.getComponentValue(SfItem.string('content-length'));
        // Avoid signing Content-Length: 0 to mirror how Dart's HttpClient elides that header on the wire.
        final shouldIncludeContentLength = hasBodyBytes ||
            (contentLengthValue != null && contentLengthValue.trim() != '0');
        if (!shouldIncludeContentLength) {
          // Dart's HttpClient drops an automatic "Content-Length: 0" header for GETs,
          // so skip signing it to keep the canonical representation aligned with the
          // transmitted request.
          continue;
        }
      }
      params.addComponentIdentifier(header);
    }

    if (_bodyDigestAlgorithm != null) {
      final digestHeader = context.ensureContentDigest(
          SignatureDigest.fromIdentifier(_bodyDigestAlgorithm!),
          required: _bodyDigestRequired);
      if (digestHeader != null) {
        params.addComponentIdentifier('content-digest');
      }
    }

    return params;
  }

  /// Generates the default Approov configuration, optionally layering on an override base.
  static SignatureParametersFactory generateDefaultFactory(
      {SignatureParameters? overrideBase}) {
    final base = overrideBase ??
        (SignatureParameters()
          ..addComponentIdentifier('@method')
          ..addComponentIdentifier('@target-uri'));
    return SignatureParametersFactory()
        .setBaseParameters(base)
        .setUseInstallMessageSigning()
        .setAddCreated(true)
        .setExpiresLifetime(15)
        .setAddApproovTokenHeader(true)
        .setAddApproovTraceIDHeader(true)
        .addOptionalHeaders(const [
      'authorization',
      'content-length',
      'content-type'
    ]).setBodyDigestConfig(SignatureDigest.sha256.identifier, required: false);
  }

  /// Generates the default Approov configuration set to produce both the install and the account message
  /// signatures. This is generateDefaultFactory().setUseInstallAndAccountMessageSigning().
  ///
  /// @param overrideBase is the base parameters to use, or null for the default covered components
  /// @return a new factory
  static SignatureParametersFactory generateCombinedFactory(
      {SignatureParameters? overrideBase}) {
    return generateDefaultFactory(overrideBase: overrideBase)
        .setUseInstallAndAccountMessageSigning();
  }
}

/// Builds canonical signature base strings from parameters and request context.
class SignatureBaseBuilder {
  /// Creates a builder that canonicalizes the parameters for signing.
  SignatureBaseBuilder(this.params, this.context);

  final SignatureParameters params;
  final ApproovSigningContext context;

  /// Produces the canonical signature base string for the configured context.
  String createSignatureBase() {
    // Serialize each signed component and the signature parameters into the canonical signature base string.
    final buffer = StringBuffer();
    for (final component in params.componentIdentifiers) {
      final value = context.getComponentValue(component);
      if (value == null) {
        throw StateError(
            'Missing component value for ${_componentIdentifierValue(component)}');
      }
      buffer.write(component.serialize());
      buffer.write(': ');
      buffer.writeln(value);
    }
    final signatureParamsItem = params.signatureParamsIdentifier();
    buffer.write(signatureParamsItem.serialize());
    buffer.write(': ');
    buffer.write(params.serializeComponentValue());
    return buffer.toString();
  }
}

enum SignatureDigest {
  sha256('sha-256'),
  sha512('sha-512');

  const SignatureDigest(this.identifier);
  final String identifier;

  /// Looks up a digest configuration by its HTTP identifier.
  static SignatureDigest fromIdentifier(String id) {
    return SignatureDigest.values.firstWhere(
      (value) => value.identifier == id,
      orElse: () => throw ArgumentError('Unsupported digest identifier: $id'),
    );
  }
}

/// Holds the HTTP request data required for canonical signing.
class ApproovSigningContext {
  /// Captures the request metadata and header snapshot for signing.
  ApproovSigningContext({
    required this.requestMethod,
    required this.uri,
    required Map<String, List<String>> headers,
    required this.bodyBytes,
    required this.tokenHeaderName,
    this.traceIDHeaderName,
    this.signatureTimeMs,
    this.onSetHeader,
    this.onAddHeader,
  }) : _headers = LinkedHashMap<String, List<String>>.fromEntries(
            headers.entries.map((entry) => MapEntry(
                entry.key.toLowerCase(), List<String>.from(entry.value))));

  final String requestMethod;
  final Uri uri;
  final Uint8List? bodyBytes;
  final String? tokenHeaderName;

  // the name of the Approov trace ID header added to the request, or null if there is none
  final String? traceIDHeaderName;

  // the time of signing in milliseconds since the epoch, used for the created and expires parameters,
  // normally the server adjusted time, or null to use the device clock
  final int? signatureTimeMs;
  final LinkedHashMap<String, List<String>> _headers;

  final void Function(String name, String value)? onSetHeader;
  final void Function(String name, String value)? onAddHeader;

  /// Returns true when a header with the provided name is present.
  bool hasField(String name) => _headers.containsKey(name.toLowerCase());

  /// Sets a header to a single canonical value, replacing any previous entry.
  void setHeader(String name, String value) {
    _headers[name.toLowerCase()] = <String>[value];
    onSetHeader?.call(name, value);
  }

  /// Adds an additional header value while keeping existing ones intact.
  void addHeader(String name, String value) {
    _headers.putIfAbsent(name.toLowerCase(), () => <String>[]).add(value);
    onAddHeader?.call(name, value);
  }

  /// Resolves the canonical value for a Structured Field component.
  String? getComponentValue(SfItem component) {
    final identifier = _componentIdentifierValue(component);
    if (identifier.startsWith('@')) {
      switch (identifier) {
        case '@method':
          return requestMethod.toUpperCase();
        case '@authority':
          return _authority();
        case '@scheme':
          return uri.scheme;
        case '@target-uri':
          return _targetUri();
        case '@request-target':
          return _requestTarget();
        case '@path':
          return uri.path.isEmpty ? '/' : uri.path;
        case '@query':
          return '?${uri.query}';
        case '@query-param':
          final paramValue = component.parameters.asMap()['name'];
          if (paramValue == null) {
            throw StateError('Missing name parameter for @query-param');
          }
          if (paramValue.type != SfBareItemType.string) {
            throw StateError(
                'name parameter for @query-param must be an sf-string');
          }
          return _queryParameterValue(paramValue.value as String);
        default:
          throw StateError('Unknown derived component: $identifier');
      }
    } else {
      final values = _headers[identifier.toLowerCase()];
      if (values == null || values.isEmpty) return null;
      return _combineFieldValues(values);
    }
  }

  /// Ensures the `Content-Digest` header exists by hashing the request body.
  ///
  /// @param digest is the digest algorithm to use
  /// @param required is true if the request must fail when no digest can be made
  /// @return the Content-Digest header value, or null if there is no body to hash
  /// @throws RequiredBodyDigestException if the digest is required and there is no body to hash
  String? ensureContentDigest(SignatureDigest digest,
      {required bool required}) {
    if (bodyBytes == null) {
      if (required) {
        throw RequiredBodyDigestException(
            'Message signing: required body digest not generated');
      }
      return null;
    }
    // RFC-compliant digest header uses base64-encoded hash surrounded by colons, e.g. sha-256=:...:
    final bytes = switch (digest) {
      SignatureDigest.sha256 => sha256.convert(bodyBytes!).bytes,
      SignatureDigest.sha512 => sha512.convert(bodyBytes!).bytes,
    };
    final headerValue = '${digest.identifier}=:${base64Encode(bytes)}:';
    setHeader('Content-Digest', headerValue);
    return headerValue;
  }

  /// Gets the @authority derived component, which is the lowercase host, in brackets for an IPv6 address,
  /// followed by the port only if it is not the default port of the scheme.
  ///
  /// @return the authority of the request
  String _authority() {
    final host = uri.host.toLowerCase();
    final authority = host.contains(':') ? '[$host]' : host;
    if (((uri.scheme == 'http') && (uri.port == 80)) ||
        ((uri.scheme == 'https') && (uri.port == 443)) ||
        (uri.port == 0)) {
      return authority;
    }
    return '$authority:${uri.port}';
  }

  /// Gets the @target-uri derived component, which is the URI as it is sent: without the fragment, without
  /// an explicit default port and with "/" as an empty path. Note that Dart's Uri already leaves out the
  /// default port of the scheme.
  ///
  /// @return the target URI of the request
  String _targetUri() {
    var target = uri.removeFragment();
    if (target.hasAuthority && target.path.isEmpty) {
      target = target.replace(path: '/');
    }
    return target.toString();
  }

  /// Builds the request-target pseudo-component used by HTTP signatures.
  String _requestTarget() {
    final path = uri.path.isEmpty ? '/' : uri.path;
    if (!uri.hasQuery) return path;
    return '$path?${uri.query}';
  }

  /// Extracts a single query parameter value, returning null when ambiguous.
  String? _queryParameterValue(String name) {
    final values = uri.queryParametersAll[name];
    if (values == null) return null;
    if (values.length > 1) return null;
    return values.isEmpty ? '' : values.first;
  }

  /// Collapses folded header lines into a single comma-separated value.
  String _combineFieldValues(List<String> values) {
    final cleaned = values.map((value) {
      final trimmed = value.trim();
      // Collapse line folding and excess whitespace to keep a stable canonical field value.
      return trimmed.replaceAll(RegExp(r'\s*\r\n\s*'), ' ');
    }).toList();
    return cleaned.join(', ');
  }

  /// Returns a copy of the tracked headers map for inspection or replay.
  Map<String, List<String>> snapshotHeaders() => LinkedHashMap.of(_headers);
}

/// Coordinates signature parameter factories across different hosts.
class ApproovMessageSigning {
  // the algorithm identifier of the install message signature
  static const String algES256 = 'ecdsa-p256-sha256';

  // the algorithm identifier of the account message signature
  static const String algHS256 = 'hmac-sha256';

  // the signature identifier (dictionary member name) of the install message signature
  static const String sigIdInstall = 'install';

  // the signature identifier (dictionary member name) of the account message signature
  static const String sigIdAccount = 'account';

  SignatureParametersFactory? _defaultFactory;

  // factories for individual hosts, keyed by the lowercase host name without any port
  final Map<String, SignatureParametersFactory> _hostFactories = {};

  /// Gets the signature identifier used as the Signature and Signature-Input member name for an algorithm.
  ///
  /// @param alg is the algorithm identifier
  /// @return "install" for ecdsa-p256-sha256 or "account" for hmac-sha256
  /// @throws UnsupportedSignatureAlgorithmException if alg is not a supported algorithm
  static String signatureIdForAlg(String alg) {
    switch (alg) {
      case algES256:
        return sigIdInstall;
      case algHS256:
        return sigIdAccount;
      default:
        throw UnsupportedSignatureAlgorithmException(
            'Message signing: unsupported algorithm identifier: $alg');
    }
  }

  /// Sets the factory used for every host without a factory of its own.
  ///
  /// @param factory is the factory to use, or null to sign nothing for such hosts
  /// @return this object for method chaining
  ApproovMessageSigning setDefaultFactory(SignatureParametersFactory? factory) {
    _defaultFactory = factory;
    return this;
  }

  /// Sets the factory for a specific host. The host name is not case sensitive.
  ///
  /// @param host is the host name without any port
  /// @param factory is the factory to use, or null to remove the factory for the host
  /// @return this object for method chaining
  ApproovMessageSigning putHostFactory(
      String host, SignatureParametersFactory? factory) {
    final key = host.toLowerCase();
    if (factory == null) {
      _hostFactories.remove(key);
    } else {
      _hostFactories[key] = factory;
    }
    return this;
  }

  /// Gets the factory to use for a request.
  ///
  /// @param uri is the URI of the request
  /// @return the factory for the host of the URI, the default factory, or null if there is neither
  SignatureParametersFactory? factoryFor(Uri uri) {
    return _hostFactories[uri.host.toLowerCase()] ?? _defaultFactory;
  }

  /// Builds signature parameters for the supplied URI if a factory is configured.
  ///
  /// @param uri is the URI of the request
  /// @param context is the request to be signed
  /// @return the signature parameters, or null if the request is not to be signed
  /// @throws RequiredBodyDigestException if a body digest configured as required cannot be made
  SignatureParameters? buildParametersFor(
      Uri uri, ApproovSigningContext context) {
    final factory = factoryFor(uri);
    if (factory == null) return null;
    return factory.build(context);
  }

  /// Gets the algorithms to sign a request with. This is the algorithm of the parameters if they have one,
  /// otherwise the algorithms of the factory for the request.
  ///
  /// @param uri is the URI of the request
  /// @param params is the signature parameters built for the request
  /// @return the algorithm identifiers, in the order the signatures are added to the request
  /// @throws StateError if the factory has no algorithm enabled
  List<String> algsFor(Uri uri, SignatureParameters params) {
    final alg = params.algorithmIdentifier;
    if (alg != null) return <String>[alg];
    return factoryFor(uri)?.getAlgs() ?? <String>[algES256];
  }
}

/// Converts an ASN.1 DER encoded ECDSA P-256 signature, as the SDK returns the install message signature, to
/// the raw 64 byte r||s form that ecdsa-p256-sha256 requires. Only the canonical DER encoding is accepted: a
/// SEQUENCE with a short form length of exactly two minimal positive INTEGERs, each at most 32 bytes after
/// any sign byte, and nothing after the SEQUENCE.
///
/// @param der is the DER encoded signature
/// @return the raw r||s signature, or null if der is not a canonical DER ES256 signature
Uint8List? es256DerToRaw(Uint8List der) {
  // the SEQUENCE header, where the content is never longer than 70 bytes so only the short form is minimal
  if ((der.length < 2) ||
      (der[0] != 0x30) ||
      (der[1] >= 0x80) ||
      (der[1] != der.length - 2)) {
    return null;
  }
  final raw = Uint8List(64);
  var offset = 2;
  for (var i = 0; i < 2; i++) {
    // the INTEGER header, with a short form length of at least one byte
    if ((offset + 2 > der.length) || (der[offset] != 0x02)) return null;
    final length = der[offset + 1];
    offset += 2;
    if ((length == 0) || (length >= 0x80) || (offset + length > der.length)) {
      return null;
    }

    // the value must be positive and minimal, so a leading zero byte is only present to clear the sign bit
    var start = offset;
    final end = offset + length;
    if ((der[start] & 0x80) != 0) return null;
    if (der[start] == 0) {
      if ((length > 1) && ((der[start + 1] & 0x80) == 0)) return null;
      if (length > 1) start++;
    }
    if (end - start > 32) return null;

    // place the value right aligned in its 32 byte half
    final half = i * 32;
    raw.setRange(half + 32 - (end - start), half + 32, der, start);
    offset = end;
  }
  if (offset != der.length) return null;
  return raw;
}

/// The level to log a missing signature line at.
enum ApproovMissingSignatureLogLevel { debug, warning, error }

/// A missing signature line to log, with the level to log it at.
class ApproovMissingSignatureLogLine {
  /// Creates a log line.
  ///
  /// @param level is the level to log the line at
  /// @param message is the text to log
  const ApproovMissingSignatureLogLine(this.level, this.message);

  final ApproovMissingSignatureLogLevel level;
  final String message;
}

/// Decides how to log a signature that cannot be produced. Each kind is logged at a visible level once per
/// isolate, and at debug level after that: a missing install signature and a missing account signature as a
/// warning, and a request sent unsigned because no signature was produced as an error. This class does not
/// log anything itself.
class ApproovMissingSignatureLog {
  // true once a missing install signature, a missing account signature, and a request left unsigned for want
  // of any signature have been logged at a visible level
  static bool _installMissingLogged = false;
  static bool _accountMissingLogged = false;
  static bool _unsignedLogged = false;

  /// Gets the lines to log for the signatures of a request that could not be produced.
  ///
  /// @param missing is the reason each signature is missing, keyed by signature identifier in signing order
  /// @param signed is true if at least one signature was produced, so the request is signed
  /// @return the lines to log, which is empty if nothing is to be logged
  static List<ApproovMissingSignatureLogLine> linesFor(
      Map<String, String> missing,
      {required bool signed}) {
    // no signature at all leaves the request unsigned, logged as one line with every reason
    if (!signed) {
      final line = StringBuffer(
          'Message signing: no signature produced, proceeding unsigned');
      missing.forEach((sigId, reason) {
        line.write(': $sigId signature $reason');
      });
      final level = _unsignedLogged
          ? ApproovMissingSignatureLogLevel.debug
          : ApproovMissingSignatureLogLevel.error;
      _unsignedLogged = true;
      return <ApproovMissingSignatureLogLine>[
        ApproovMissingSignatureLogLine(level, line.toString())
      ];
    }

    // each signature that is missing from a signed request is logged on its own line
    final lines = <ApproovMissingSignatureLogLine>[];
    missing.forEach((sigId, reason) {
      final message =
          'Message signing: $sigId signature $reason, signed without it';
      final bool logged;
      if (sigId == ApproovMessageSigning.sigIdInstall) {
        logged = _installMissingLogged;
        _installMissingLogged = true;
      } else {
        logged = _accountMissingLogged;
        _accountMissingLogged = true;
      }
      lines.add(ApproovMissingSignatureLogLine(
          logged
              ? ApproovMissingSignatureLogLevel.debug
              : ApproovMissingSignatureLogLevel.warning,
          message));
    });
    return lines;
  }

  /// Clears the once per isolate flags, so that the next missing signature is logged at a visible level
  /// again. This is for tests only.
  static void resetForTesting() {
    _installMissingLogged = false;
    _accountMissingLogged = false;
    _unsignedLogged = false;
  }
}
