import 'dart:convert';
import 'package:http/http.dart' as http;
import '../core/constants.dart';
import '../models/parking_record.dart';

class HealthCheckResult {
  final bool reachable;
  final bool authRequired;
  final bool authenticated;
  final String storage;
  final int? statusCode;
  final String message;

  const HealthCheckResult({
    required this.reachable,
    this.authRequired = true,
    this.authenticated = false,
    this.storage = 'on-device-sqlite',
    this.statusCode,
    required this.message,
  });

  bool get isReady => reachable && (!authRequired || authenticated);
}

class ApiService {
  static String? lastError;
  static bool lastAuthError = false;

  static void _recordResponseStatus(int code) {
    if (code == 401 || code == 403) {
      lastAuthError = true;
      lastError = 'API Key salah atau tidak terisi (HTTP $code).';
    } else if (code == 429) {
      lastAuthError = false;
      lastError = 'Terlalu banyak permintaan, tunggu sebentar (HTTP 429).';
    } else if (code >= 400) {
      lastAuthError = false;
      lastError = 'Respons server error (HTTP $code).';
    } else {
      lastAuthError = false;
      lastError = null;
    }
  }

  Future<DetectFrameResult?> detectFrame(String imagePath) async {
    try {
      final request = http.MultipartRequest('POST', Uri.parse(AppConstants.detectFrameEndpoint))
        ..headers.addAll(AppConstants.authHeaders())
        ..files.add(await http.MultipartFile.fromPath('file', imagePath));

      final streamedRes = await request.send().timeout(const Duration(seconds: 4));
      final response = await http.Response.fromStream(streamedRes);
      _recordResponseStatus(response.statusCode);

      if (response.statusCode == 200) {
        return DetectFrameResult.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
      }
    } catch (e) {
      lastAuthError = false;
      lastError = 'Gagal terhubung ke server: $e';
      return null;
    }
    return null;
  }

  Future<AnalyzeFrameResult?> analyzeFrame(String imagePath) async {
    try {
      final request = http.MultipartRequest('POST', Uri.parse(AppConstants.analyzeFrameEndpoint))
        ..headers.addAll(AppConstants.authHeaders())
        ..files.add(await http.MultipartFile.fromPath('file', imagePath));

      final streamedRes = await request.send().timeout(const Duration(seconds: 10));
      final response = await http.Response.fromStream(streamedRes);
      _recordResponseStatus(response.statusCode);

      if (response.statusCode == 200) {
        return AnalyzeFrameResult.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
      }
    } catch (e) {
      lastAuthError = false;
      lastError = 'Gagal menganalisis frame ke server AI: $e';
      return null;
    }
    return null;
  }

  Future<HealthCheckResult> checkHealthDetailed({
    String? baseUrl,
    String? apiKey,
  }) async {
    final targetBase = baseUrl != null
        ? (AppConstants.normalizeAndValidateUrl(baseUrl) ?? '')
        : AppConstants.baseUrl;
    if (targetBase.isEmpty) {
      return const HealthCheckResult(
        reachable: false,
        message: 'Format URL tidak valid atau HTTP publik ditolak (gunakan LAN/HTTPS).',
      );
    }
    final targetKey = (apiKey ?? AppConstants.apiKey).trim();
    final headers = <String, String>{
      if (targetKey.isNotEmpty) 'X-API-Key': targetKey,
    };

    try {
      final response = await http
          .get(Uri.parse('$targetBase/health'), headers: headers)
          .timeout(const Duration(seconds: 4));
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final authReq = decoded['auth_required'] != false;
        final authed = decoded['authenticated'] == true || !authReq;
        final storage = (decoded['storage'] ?? 'on-device-sqlite').toString();
        if (baseUrl == null && apiKey == null) {
          lastAuthError = !authed;
        }
        if (!authed) {
          return HealthCheckResult(
            reachable: true,
            authRequired: authReq,
            authenticated: false,
            storage: storage,
            statusCode: 200,
            message: 'Server terjangkau, tetapi API Key belum cocok/kosong.',
          );
        }
        return HealthCheckResult(
          reachable: true,
          authRequired: authReq,
          authenticated: true,
          storage: storage,
          statusCode: 200,
          message: 'Server AI aktif & terautentikasi (SQLite di HP)!',
        );
      }
      _recordResponseStatus(response.statusCode);
      return HealthCheckResult(
        reachable: true,
        statusCode: response.statusCode,
        message: lastError ?? 'Server membalas HTTP ${response.statusCode}.',
      );
    } catch (_) {
      if (baseUrl == null && apiKey == null) {
        lastAuthError = false;
      }
      return HealthCheckResult(
        reachable: false,
        message: 'Tidak terjangkau ($targetBase): pastikan WiFi sama & port 8001 terbuka.',
      );
    }
  }

  Future<bool> checkHealth() async {
    final res = await checkHealthDetailed();
    return res.isReady;
  }
}
