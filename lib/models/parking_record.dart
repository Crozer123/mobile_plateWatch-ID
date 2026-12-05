import '../core/constants.dart';
import 'bounding_box.dart';

class DetectFrameResult {
  final bool faceDetected;
  final bool faceCovered;
  final bool plateDetected;
  final bool readyToCapture;
  final String? plateCandidate;
  final List<BoundingBox> boxes;
  final String message;

  DetectFrameResult({
    required this.faceDetected,
    this.faceCovered = false,
    required this.plateDetected,
    required this.readyToCapture,
    required this.plateCandidate,
    required this.boxes,
    required this.message,
  });

  factory DetectFrameResult.fromJson(Map<String, dynamic> json) {
    final boxList = (json['boxes'] as List<dynamic>? ?? [])
        .map((item) => BoundingBox.fromJson(Map<String, dynamic>.from(item as Map)))
        .toList();

    return DetectFrameResult(
      faceDetected: json['face_detected'] == true,
      faceCovered: json['face_covered'] == true,
      plateDetected: json['plate_detected'] == true,
      readyToCapture: json['ready_to_capture'] == true,
      plateCandidate: json['plate_candidate'] as String?,
      boxes: boxList,
      message: (json['message'] ?? '').toString(),
    );
  }
}

class AnalyzeFrameResult {
  final String timestamp;
  final bool faceDetected;
  final bool faceCovered;
  final bool plateDetected;
  final String? plateNumber;
  final double? plateScore;
  final List<double>? faceEmbedding;
  final List<BoundingBox> boxes;
  final String message;
  final double inferenceMs;

  AnalyzeFrameResult({
    required this.timestamp,
    required this.faceDetected,
    this.faceCovered = false,
    required this.plateDetected,
    this.plateNumber,
    this.plateScore,
    this.faceEmbedding,
    required this.boxes,
    this.message = '',
    this.inferenceMs = 0,
  });

  factory AnalyzeFrameResult.fromJson(Map<String, dynamic> json) {
    final boxList = (json['boxes'] as List<dynamic>? ?? [])
        .map((item) => BoundingBox.fromJson(Map<String, dynamic>.from(item as Map)))
        .toList();
    final rawEmb = json['face_embedding'] as List<dynamic>?;
    final emb = rawEmb?.map((e) => (e as num).toDouble()).toList();

    return AnalyzeFrameResult(
      timestamp: (json['timestamp'] ?? DateTime.now().toIso8601String()).toString(),
      faceDetected: json['face_detected'] == true,
      faceCovered: json['face_covered'] == true,
      plateDetected: json['plate_detected'] == true,
      plateNumber: json['plate_number'] as String?,
      plateScore: (json['plate_score'] as num?)?.toDouble(),
      faceEmbedding: emb,
      boxes: boxList,
      message: (json['message'] ?? '').toString(),
      inferenceMs: (json['inference_ms'] as num?)?.toDouble() ?? 0,
    );
  }
}

class ParkingRecord {
  final String timestamp;
  final String gateMode;
  final String status;
  final bool faceCovered;
  final String plateNumber;
  final List<BoundingBox> boxes;
  final String? ticketCode;
  final String? uiState;
  final String? registeredPlate;
  final String? mismatchType;
  final int attempt;
  final int maxAttempt;
  final double? similarityScore;
  final String message;
  final String? imageUrl;
  final String? registeredImageUrl;
  final int? totalMasuk;
  final int? totalKeluar;
  final int? sedangDiDalam;

  ParkingRecord({
    required this.timestamp,
    required this.gateMode,
    required this.status,
    this.faceCovered = false,
    required this.plateNumber,
    required this.boxes,
    this.ticketCode,
    this.uiState,
    this.registeredPlate,
    this.mismatchType,
    this.attempt = 0,
    this.maxAttempt = 3,
    this.similarityScore,
    this.message = '',
    this.imageUrl,
    this.registeredImageUrl,
    this.totalMasuk,
    this.totalKeluar,
    this.sedangDiDalam,
  });

  factory ParkingRecord.fromJson(Map<String, dynamic> json) {
    final boxList = (json['boxes'] as List<dynamic>? ?? [])
        .map((item) => BoundingBox.fromJson(Map<String, dynamic>.from(item as Map)))
        .toList();

    return ParkingRecord(
      timestamp: (json['timestamp'] ?? '-').toString(),
      gateMode: (json['gate_mode'] ?? 'AUTO').toString(),
      status: (json['status'] ?? 'SCANNING').toString(),
      faceCovered: json['face_covered'] == true,
      plateNumber: (json['plate_number'] ?? '-').toString(),
      boxes: boxList,
      ticketCode: json['ticket_code'] as String?,
      uiState: json['ui_state'] as String?,
      registeredPlate: json['registered_plate'] as String?,
      mismatchType: json['mismatch_type'] as String?,
      attempt: (json['attempt'] as num?)?.toInt() ?? 0,
      maxAttempt: (json['max_attempt'] as num?)?.toInt() ?? 3,
      similarityScore: (json['similarity_score'] as num?)?.toDouble(),
      message: (json['message'] ?? '').toString(),
      imageUrl: AppConstants.resolveMediaUrl(json['image_url'] as String?),
      registeredImageUrl: AppConstants.resolveMediaUrl(json['registered_image_url'] as String?),
      totalMasuk: (json['total_masuk'] as num?)?.toInt(),
      totalKeluar: (json['total_keluar'] as num?)?.toInt(),
      sedangDiDalam: (json['sedang_didalam'] as num?)?.toInt(),
    );
  }
}
