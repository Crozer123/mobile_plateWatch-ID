import 'dart:convert';
import 'package:flutter/services.dart';
import '../models/bounding_box.dart';

/// Bridge ke database SQLite & penyimpanan snapshot lokal tertanam di perangkat Android (HP).
class LocalParkingDb {
  LocalParkingDb._();
  static final LocalParkingDb instance = LocalParkingDb._();

  static const MethodChannel _channel = MethodChannel('com.example.platewatch/local_db');

  Future<Map<String, dynamic>?> loadAll() async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('loadAll');
      return raw;
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> insertEntry({
    String? ticketCode,
    required String plateNumber,
    required String entryTimeIso,
    required String? entryImagePath,
    required List<double>? entryFaceEmbedding,
    required List<BoundingBox> boxes,
    double? entryPlateScore,
    String? note,
  }) async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('insertEntry', {
        'ticket_code': ticketCode,
        'plate_number': plateNumber,
        'entry_time': entryTimeIso,
        'entry_image_path': entryImagePath,
        'entry_face_embedding': entryFaceEmbedding != null ? jsonEncode(entryFaceEmbedding) : null,
        'entry_boxes_json': jsonEncode(boxes.map((b) => b.toJson()).toList()),
        'entry_plate_score': entryPlateScore,
        'note': note,
      });
      return raw;
    } on MissingPluginException {
      return null;
    }
  }

  Future<Map<String, dynamic>?> completeExit({
    required String ticketCode,
    required String plateNumber,
    required String exitTimeIso,
    required String? exitImagePath,
    required List<BoundingBox> boxes,
    double? exitPlateScore,
    double? faceSimilarity,
    double? rawCosine,
    String? note,
  }) async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('completeExit', {
        'ticket_code': ticketCode,
        'plate_number': plateNumber,
        'exit_time': exitTimeIso,
        'exit_image_path': exitImagePath,
        'exit_boxes_json': jsonEncode(boxes.map((b) => b.toJson()).toList()),
        'exit_plate_score': exitPlateScore,
        'face_similarity': faceSimilarity,
        'raw_cosine': rawCosine,
        'note': note,
      });
      return raw;
    } on MissingPluginException {
      return null;
    }
  }

  Future<Map<String, dynamic>?> insertRejected({
    required String plateNumber,
    required String? entryTimeIso,
    required String exitTimeIso,
    required String? entryImagePath,
    required String? exitImagePath,
    required List<BoundingBox> entryBoxes,
    required List<BoundingBox> exitBoxes,
    double? exitPlateScore,
    double? faceSimilarity,
    double? rawCosine,
    required String mismatchType,
    required String note,
  }) async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('insertRejected', {
        'plate_number': plateNumber,
        'entry_time': entryTimeIso,
        'exit_time': exitTimeIso,
        'entry_image_path': entryImagePath,
        'exit_image_path': exitImagePath,
        'entry_boxes_json': jsonEncode(entryBoxes.map((b) => b.toJson()).toList()),
        'exit_boxes_json': jsonEncode(exitBoxes.map((b) => b.toJson()).toList()),
        'exit_plate_score': exitPlateScore,
        'face_similarity': faceSimilarity,
        'raw_cosine': rawCosine,
        'mismatch_type': mismatchType,
        'note': note,
      });
      return raw;
    } on MissingPluginException {
      return null;
    }
  }

  Future<void> clearAll() async {
    try {
      await _channel.invokeMethod('clearAll');
    } on MissingPluginException {
      // Abaikan pada widget test / platform non-Android.
    }
  }
}
