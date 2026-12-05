import 'dart:convert';
import 'dart:ui' show Size;
import '../core/constants.dart';
import 'bounding_box.dart';

enum SessionStatus { active, done, rejected }

/// Satu sesi verifikasi kendaraan (dari masuk hingga keluar / alarm).
class ParkingSession {
  ParkingSession({
    required this.id,
    required this.plate,
    required this.entryTime,
    this.status = SessionStatus.active,
  });

  final String id;
  String plate;
  String? detectedPlate;
  String? mismatchType;
  SessionStatus status;
  int seq = 0;

  // Masuk
  DateTime entryTime;
  bool entryKnown = true;
  String? entryImage;
  List<BoundingBox> entryBoxes = const [];
  Size? entrySize;
  double? entryPlateScore;
  List<double>? entryFaceEmbedding;

  // Keluar / insiden alarm
  DateTime? exitTime;
  String? exitImage;
  List<BoundingBox> exitBoxes = const [];
  Size? exitSize;
  double? exitPlateScore;
  double? faceMatch; // 0..1

  bool manual = false;
  String? note;
  bool noteIsError = false;

  Duration? get duration => (exitTime != null && entryKnown) ? exitTime!.difference(entryTime) : null;
  DateTime get closedAt => exitTime ?? entryTime;

  static List<BoundingBox> _parseBoxes(dynamic raw) {
    if (raw == null) return const [];
    try {
      final decoded = raw is String ? jsonDecode(raw) : raw;
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((e) => BoundingBox.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  static DateTime? _parseTime(dynamic raw) {
    if (raw == null) return null;
    final s = raw.toString().trim();
    if (s.isEmpty) return null;
    return DateTime.tryParse(s);
  }

  static SessionStatus _parseStatus(String raw) {
    switch (raw.trim().toUpperCase()) {
      case 'ACTIVE':
        return SessionStatus.active;
      case 'REJECTED':
      case 'ALARM':
        return SessionStatus.rejected;
      default:
        return SessionStatus.done;
    }
  }

  static List<double>? parseEmbedding(dynamic raw) {
    if (raw == null) return null;
    try {
      final decoded = raw is String ? jsonDecode(raw) : raw;
      if (decoded is List) {
        return decoded.whereType<num>().map((e) => e.toDouble()).toList();
      }
    } catch (_) {}
    return null;
  }

  static String? _resolveLocalOrRemotePath(dynamic raw) {
    if (raw == null) return null;
    final s = raw.toString().trim();
    if (s.isEmpty) return null;
    if (AppConstants.isRemoteMediaRef(s)) {
      return AppConstants.resolveMediaUrl(s);
    }
    return s;
  }

  factory ParkingSession.fromDbRow(Map<String, dynamic> row, {int seq = 0}) =>
      ParkingSession.fromServerRow(row, seq: seq);

  factory ParkingSession.fromServerRow(Map<String, dynamic> row, {int seq = 0}) {
    final rawStatus = (row['status'] ?? 'ACTIVE').toString();
    final st = _parseStatus(rawStatus);
    final entryDt = _parseTime(row['entry_time']) ?? _parseTime(row['exit_time']) ?? DateTime.now();
    final exitDt = _parseTime(row['exit_time']);
    final ticketCode = (row['ticket_code'] ?? 'PK-${row['id'] ?? seq}').toString();
    final plate = (row['plate_number'] ?? '-').toString();
    final entryPath = _resolveLocalOrRemotePath(row['entry_image_url'] ?? row['entry_image_path']);
    final exitPath = _resolveLocalOrRemotePath(row['exit_image_url'] ?? row['exit_image_path']);

    return ParkingSession(
      id: ticketCode,
      plate: plate,
      entryTime: entryDt,
      status: st,
    )
      ..seq = seq
      ..mismatchType = row['mismatch_type']?.toString()
      ..entryKnown = row['entry_time'] != null
      ..entryImage = entryPath
      ..entryBoxes = _parseBoxes(row['entry_boxes_json'])
      ..entryPlateScore = (row['entry_plate_score'] as num?)?.toDouble()
      ..entryFaceEmbedding = parseEmbedding(row['entry_face_embedding'])
      ..exitTime = exitDt
      ..exitImage = exitPath
      ..exitBoxes = _parseBoxes(row['exit_boxes_json'])
      ..exitPlateScore = (row['exit_plate_score'] as num?)?.toDouble()
      ..faceMatch = (row['face_similarity'] as num?)?.toDouble()
      ..note = row['note']?.toString()
      ..noteIsError = st == SessionStatus.rejected;
  }
}
