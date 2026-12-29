import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Thin wrapper over flutter_secure_storage (Android Keystore-backed).
///
/// Only API keys are stored here; everything else lives in SQLite.
class SecureKeyStore {
  SecureKeyStore([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  /// Restored configuration whose credential must be entered locally.
  static const unboundProviderKey = 'unbound';

  /// Key name for a provider's API key.
  static String keyForProvider(String providerId, {String? revision}) =>
      revision == null ? 'llm_api_key_$providerId' : 'llm_api_key_$providerId:$revision';

  static String? boundProviderKey(String providerId, String reference) {
    if (reference == unboundProviderKey) return null;
    final legacyKey = keyForProvider(providerId);
    return reference.startsWith('$legacyKey:') ? reference : legacyKey;
  }

  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  Future<String?> read(String key) => _storage.read(key: key);

  Future<void> delete(String key) => _storage.delete(key: key);
}
