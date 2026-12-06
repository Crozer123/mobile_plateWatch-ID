import 'dart:convert';
import 'package:http/http.dart' as http;
import '../core/constants.dart';
import '../models/parking_record.dart';

class HealthCheckResult {
  final bool reachable;
  final bool authRequired;
  final bool authenticated;
  final String storage;
  final Map<String, bool> models;
  final int? statusCode;
  final String message;

  const HealthCheckResult({
    required this.reachable,
    this.authRequired = true,
    this.authenticated = false,
    this.storage = 'on-device-sqlite',
    this.models = const {},
    this.statusCode,
    required this.message,
  });

  bool get isReady => reachable && (!authRequired || authenticated);

  String get modelsSummary {
    if (models.isEmpty) return '';
    final active = <String>[];
    if (models['yunet'] == true) active.add('YuNet');
    if (models['sface'] == true) active.add('SFace');
    if (models['face_yolo'] == true) active.add('Face YOLO');
    if (models['plate_yolo'] == true) active.add('Plate YOLO');
    if (models['easyocr'] == true) active.add('EasyOCR');
    return active.join(', ');
  }
}

class ApiService {
  static String? lastError;
  static bool lastAuthError = false;
  static int? lastStatusCode;

  static String? _extractDetail(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['detail'] != null) {
        return decoded['detail'].toString();
      }
    } catch (_) {}
    return null;
  }

  static void _recordResponseStatus(int code, {String? body}) {
    lastStatusCode = code;
    final detail = body != null ? _extractDetail(body) : null;
    if (code == 401 || code == 403) {
      lastAuthError = true;
      lastError = detail ?? 'API Key salah atau tidak terisi (HTTP $code).';
    } else if (code == 429) {
      lastError = detail ?? 'Terlalu banyak permintaan, tunggu sebentar (HTTP 429).';
    } else if (code >= 400) {
      lastAuthError = false;
      lastError = detail ?? 'Respons server error (HTTP $code).';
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

      final streamedRes = await request.send().timeout(const Duration(seconds: 8));
      final response = await http.Response.fromStream(streamedRes);
      _recordResponseStatus(response.statusCode, body: response.body);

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

      final streamedRes = await request.send().timeout(const Duration(seconds: 20));
      final response = await http.Response.fromStream(streamedRes);
      _recordResponseStatus(response.statusCode, body: response.body);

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
          .timeout(const Duration(seconds: 5));
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final authReq = decoded['auth_required'] != false;
        final authed = decoded['authenticated'] == true || !authReq;
        final storage = (decoded['storage'] ?? 'on-device-sqlite').toString();
        final rawModels = decoded['models'];
        final modelsMap = <String, bool>{};
        if (rawModels is Map) {
          for (final entry in rawModels.entries) {
            modelsMap[entry.key.toString()] = entry.value == true;
          }
        }
        if (baseUrl == null && apiKey == null) {
          lastAuthError = !authed;
        }
        if (!authed) {
          return HealthCheckResult(
            reachable: true,
            authRequired: authReq,
            authenticated: false,
            storage: storage,
            models: modelsMap,
            statusCode: 200,
            message: 'Server terjangkau, tetapi API Key belum cocok/kosong.',
          );
        }
        final res = HealthCheckResult(
          reachable: true,
          authRequired: authReq,
          authenticated: true,
          storage: storage,
          models: modelsMap,
          statusCode: 200,
          message: 'Server AI aktif & terautentikasi!',
        );
        final summary = res.modelsSummary;
        return HealthCheckResult(
          reachable: res.reachable,
          authRequired: res.authRequired,
          authenticated: res.authenticated,
          storage: res.storage,
          models: res.models,
          statusCode: res.statusCode,
          message: summary.isEmpty
              ? 'Server AI aktif & terautentikasi (SQLite di HP)!'
              : 'Server AI aktif & terautentikasi!\nModel aktif: $summary',
        );
      }
      _recordResponseStatus(response.statusCode, body: response.body);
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
