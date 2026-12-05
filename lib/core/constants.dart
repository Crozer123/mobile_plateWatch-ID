import 'package:flutter/services.dart';

class AppConstants {
  static const String _envBaseUrl = String.fromEnvironment(
    'PLATEWATCH_BASE_URL',
    defaultValue: 'http://192.168.27.97:8001',
  );
  static const String _envApiKey = String.fromEnvironment(
    'PLATEWATCH_API_KEY',
    defaultValue: '',
  );

  static const MethodChannel _configChannel = MethodChannel(
    'com.example.platewatch/secure_config',
  );

  /// Alamat base URL server FastAPI di laptop (ganti lewat tombol Setting di kamera jika IP berubah).
  static String baseUrl =
      normalizeAndValidateUrl(_envBaseUrl) ?? 'http://192.168.27.97:8001';

  /// API key untuk autentikasi header X-API-Key ke server FastAPI.
  static String apiKey = _envApiKey.trim();

  static bool get hasApiKey => apiKey.isNotEmpty;

  /// Validasi URL server: HTTPS selalu diizinkan; HTTP cleartext hanya diizinkan
  /// untuk localhost / loopback / jaringan privat LAN (RFC 1918).
  static String? normalizeAndValidateUrl(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      trimmed = 'http://$trimmed';
    }
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return null;
    if (uri.userInfo.isNotEmpty) return null;
    if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) return null;

    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'https') {
      return uri.toString();
    }
    if (scheme == 'http' && isPrivateOrLoopbackHost(uri.host)) {
      return uri.toString();
    }
    return null;
  }

  static bool isAllowedServerUrl(String raw) =>
      normalizeAndValidateUrl(raw) != null;

  static bool isPrivateOrLoopbackHost(String host) {
    final h = host.trim().toLowerCase();
    if (h == 'localhost' || h == '::1' || h == '[::1]') return true;

    final parts = h.split('.');
    if (parts.length != 4) return false;
    final octets = <int>[];
    for (final p in parts) {
      final n = int.tryParse(p);
      if (n == null || n < 0 || n > 255) return false;
      octets.add(n);
    }
    final a = octets[0];
    final b = octets[1];
    if (a == 127) return true; // Loopback 127.0.0.0/8
    if (a == 10) return true; // RFC1918 10.0.0.0/8
    if (a == 172 && b >= 16 && b <= 31) return true; // RFC1918 172.16.0.0/12
    if (a == 192 && b == 168) return true; // RFC1918 192.168.0.0/16
    return false;
  }

  static bool setBaseUrl(String raw) {
    final normalized = normalizeAndValidateUrl(raw);
    if (normalized == null) return false;
    baseUrl = normalized;
    return true;
  }

  static void setApiKey(String raw) {
    apiKey = raw.trim();
  }

  static Map<String, String> authHeaders([Map<String, String>? extra]) {
    final headers = <String, String>{};
    if (extra != null) headers.addAll(extra);
    if (apiKey.isNotEmpty) {
      headers['X-API-Key'] = apiKey;
    }
    return headers;
  }

  static Future<void> loadSavedConfig() async {
    try {
      final saved = await _configChannel.invokeMapMethod<String, dynamic>(
        'loadConfig',
      );
      if (saved == null) return;
      final savedUrl = saved['baseUrl'] as String?;
      if (savedUrl != null && savedUrl.trim().isNotEmpty) {
        setBaseUrl(savedUrl);
      }
      final savedKey = saved['apiKey'] as String?;
      if (savedKey != null && savedKey.trim().isNotEmpty) {
        setApiKey(savedKey);
      }
    } on MissingPluginException {
      // Abaikan pada platform non-Android / widget test.
    } catch (_) {
      // Fallback ke nilai bawaan jika keystore gagal dibaca.
    }
  }

  static Future<String?> saveConfig({
    required String url,
    required String key,
  }) async {
    final normalized = normalizeAndValidateUrl(url);
    if (normalized == null) {
      return 'URL tidak valid. Gunakan HTTPS untuk host publik atau HTTP hanya untuk IP LAN privat (misal http://192.168.x.x:8001).';
    }
    final cleanKey = key.trim();
    try {
      await _configChannel.invokeMethod('saveConfig', {
        'baseUrl': normalized,
        'apiKey': cleanKey,
      });
    } on MissingPluginException {
      // Tetap perbarui di memori pada lingkungan test.
    } on PlatformException catch (e) {
      return 'Gagal menyimpan konfigurasi terenkripsi: ${e.message ?? e.code}';
    }
    baseUrl = normalized;
    apiKey = cleanKey;
    return null;
  }

  static bool isRemoteMediaRef(String? value) {
    if (value == null) return false;
    final t = value.trim();
    return t.startsWith('http://') ||
        t.startsWith('https://') ||
        t.startsWith('/snapshots/') ||
        t.startsWith('snapshots/');
  }

  static String? resolveMediaUrl(String? value) {
    if (value == null) return null;
    final t = value.trim();
    if (t.isEmpty) return null;
    if (t.startsWith('http://') || t.startsWith('https://')) {
      return isAllowedServerUrl(t) ? t : null;
    }
    if (t.startsWith('/snapshots/')) return '$baseUrl$t';
    if (t.startsWith('snapshots/')) return '$baseUrl/$t';
    return null;
  }

  static String get healthEndpoint => '$baseUrl/health';
  static String get detectFrameEndpoint => '$baseUrl/detect-frame';
  static String get analyzeFrameEndpoint => '$baseUrl/analyze-frame';
}
