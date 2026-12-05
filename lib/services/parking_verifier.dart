import 'dart:ui' show Size;
import '../models/parking_record.dart';
import '../models/parking_session.dart';
import 'parking_store.dart';

class VerificationOutcome {
  final ParkingRecord record;
  final ParkingSession? session;
  final String displayImagePath;

  const VerificationOutcome({
    required this.record,
    required this.session,
    required this.displayImagePath,
  });
}

/// Mesin pencocokan masuk/keluar & pelacakan alarm 3x langsung di HP memakai SQLite lokal.
class ParkingVerifier {
  ParkingVerifier._();
  static final ParkingVerifier instance = ParkingVerifier._();

  static const double sfaceCosineThreshold = 0.363;
  static const double plateMismatchFaceCosineThreshold = 0.45;
  static const int maxMismatchAttempts = 3;
  static const Duration mismatchWindow = Duration(seconds: 30);

  int _attempt = 0;
  DateTime? _lastMismatchAt;
  String? _regPlate;
  String? _regImagePath;

  static double cosineToUiScore(double cosSim) {
    if (cosSim >= sfaceCosineThreshold) {
      final ratio = ((cosSim - sfaceCosineThreshold) / (1.0 - sfaceCosineThreshold)).clamp(0.0, 1.0);
      return double.parse((0.75 + 0.25 * ratio).toStringAsFixed(4));
    }
    final ratio = (cosSim <= 0 ? 0.0 : cosSim) / sfaceCosineThreshold;
    return double.parse((0.74 * ratio).toStringAsFixed(4));
  }

  void resetMismatch() {
    _attempt = 0;
    _lastMismatchAt = null;
    _regPlate = null;
    _regImagePath = null;
  }

  Future<VerificationOutcome> evaluateAndPersist({
    required AnalyzeFrameResult analysis,
    required String imagePath,
    Size? imageSize,
    String gateMode = 'AUTO',
    DateTime? now,
  }) async {
    final ts = now ?? DateTime.now();
    final tsIso = ts.toIso8601String();
    final store = ParkingStore.instance;
    final modeNorm = gateMode.trim().toUpperCase();

    final emb = analysis.faceEmbedding;
    final plate = analysis.plateNumber?.trim();
    if (!analysis.faceDetected || !analysis.plateDetected || emb == null || plate == null || plate.isEmpty) {
      final missing = <String>[
        if (!analysis.faceDetected || emb == null) 'wajah',
        if (!analysis.plateDetected || plate == null || plate.isEmpty) 'plat nomor',
      ];
      return VerificationOutcome(
        record: ParkingRecord(
          timestamp: tsIso,
          gateMode: modeNorm,
          status: analysis.faceCovered ? 'FACE_COVERED' : 'SCANNING',
          uiState: analysis.faceCovered ? 'Wajah Tertutup' : 'Wajah / Plat Belum Terbaca',
          faceCovered: analysis.faceCovered,
          plateNumber: plate ?? '-',
          attempt: _attempt,
          maxAttempt: maxMismatchAttempts,
          message: analysis.faceCovered
              ? 'Wajah anda tertutup, mohon untuk diperlihatkan wajahnya.'
              : 'Tidak dapat membaca ${missing.join(' dan ')}. Arahkan kamera dengan jelas.',
          totalMasuk: store.totalMasuk,
          totalKeluar: store.totalKeluar,
          sedangDiDalam: store.sedangDiDalam,
          boxes: analysis.boxes,
        ),
        session: null,
        displayImagePath: imagePath,
      );
    }

    if (_attempt > 0 && _lastMismatchAt != null && ts.difference(_lastMismatchAt!) > mismatchWindow) {
      resetMismatch();
    }

    final activeByPlate = store.findActive(plate);

    // Kasus 1: Plat sudah aktif tercatat di SQLite HP -> cek biometrik wajah
    if (activeByPlate != null && modeNorm != 'IN') {
      final refEmb = activeByPlate.entryFaceEmbedding ?? const <double>[];
      final rawCos = ParkingStore.cosineSimilarity(emb, refEmb);
      final simScore = cosineToUiScore(rawCos);

      if (rawCos >= sfaceCosineThreshold) {
        resetMismatch();
        final completed = await store.persistAndRecordExit(
          plate: activeByPlate.plate,
          time: ts,
          ticketCode: activeByPlate.id,
          imagePath: imagePath,
          boxes: analysis.boxes,
          size: imageSize,
          plateScore: analysis.plateScore,
          faceMatch: simScore,
          rawCosine: rawCos,
          note: 'Wajah dan plat nomor cocok dengan data masuk.',
        );
        return VerificationOutcome(
          record: ParkingRecord(
            timestamp: tsIso,
            gateMode: 'OUT',
            ticketCode: completed.id,
            status: 'EXIT_SUCCESS',
            uiState: 'Keluar Cocok',
            plateNumber: plate,
            registeredPlate: activeByPlate.plate,
            similarityScore: simScore,
            message: 'Wajah dan plat nomor cocok dengan data masuk.',
            totalMasuk: store.totalMasuk,
            totalKeluar: store.totalKeluar,
            sedangDiDalam: store.sedangDiDalam,
            boxes: analysis.boxes,
          ),
          session: completed,
          displayImagePath: completed.exitImage ?? imagePath,
        );
      }

      return _handleMismatch(
        store: store,
        ts: ts,
        tsIso: tsIso,
        plateNumber: plate,
        imagePath: imagePath,
        imageSize: imageSize,
        analysis: analysis,
        simScore: simScore,
        rawCos: rawCos,
        mismatchType: 'FACE_MISMATCH',
        regSession: activeByPlate,
      );
    }

    // Kasus 2: Plat belum terdaftar aktif, namun wajah cocok kuat dengan pengendara yang masih di dalam
    if (modeNorm != 'IN') {
      final matched = store.findBestActiveByFace(
        emb,
        minCosine: plateMismatchFaceCosineThreshold,
      );
      if (matched != null) {
        final (regSession, faceCos) = matched;
        final simScore = cosineToUiScore(faceCos);
        return _handleMismatch(
          store: store,
          ts: ts,
          tsIso: tsIso,
          plateNumber: plate,
          imagePath: imagePath,
          imageSize: imageSize,
          analysis: analysis,
          simScore: simScore,
          rawCos: faceCos,
          mismatchType: 'PLATE_MISMATCH',
          regSession: regSession,
        );
      }

      // Kasus 3: Rangkaian percobaan gagal berlanjut (attempt 1 atau 2)
      if (_attempt >= 1) {
        return _handleMismatch(
          store: store,
          ts: ts,
          tsIso: tsIso,
          plateNumber: plate,
          imagePath: imagePath,
          imageSize: imageSize,
          analysis: analysis,
          simScore: 0.0,
          rawCos: 0.0,
          mismatchType: 'FACE_AND_PLATE_MISMATCH',
          regSession: null,
        );
      }
    }

    // Kasus 4: Kendaraan baru masuk -> simpan ke SQLite + folder snapshot HP
    resetMismatch();
    final created = await store.persistAndRecordEntry(
      plate: plate,
      time: ts,
      imagePath: imagePath,
      faceEmbedding: emb,
      boxes: analysis.boxes,
      size: imageSize,
      plateScore: analysis.plateScore,
      note: 'Sepeda motor & wajah pengendara berhasil dicatat di HP.',
    );

    return VerificationOutcome(
      record: ParkingRecord(
        timestamp: tsIso,
        gateMode: 'IN',
        ticketCode: created.id,
        status: 'ENTRY_SUCCESS',
        uiState: 'Masuk Berhasil',
        plateNumber: plate,
        message: 'Sepeda motor & wajah pengendara berhasil dicatat masuk.',
        totalMasuk: store.totalMasuk,
        totalKeluar: store.totalKeluar,
        sedangDiDalam: store.sedangDiDalam,
        boxes: analysis.boxes,
      ),
      session: created,
      displayImagePath: created.entryImage ?? imagePath,
    );
  }

  Future<VerificationOutcome> _handleMismatch({
    required ParkingStore store,
    required DateTime ts,
    required String tsIso,
    required String plateNumber,
    required String imagePath,
    required Size? imageSize,
    required AnalyzeFrameResult analysis,
    required double simScore,
    required double rawCos,
    required String mismatchType,
    required ParkingSession? regSession,
  }) async {
    _attempt += 1;
    _lastMismatchAt = ts;

    if (regSession != null) {
      _regPlate = regSession.plate;
      _regImagePath = regSession.entryImage;
    }

    final attempt = _attempt;
    final regPlate = _regPlate ?? plateNumber;
    final regImage = regSession?.entryImage ?? _regImagePath;

    final String desc;
    if (mismatchType == 'PLATE_MISMATCH') {
      desc = 'Plat nomor berbeda! Terdaftar $regPlate, terdeteksi $plateNumber';
    } else if (mismatchType == 'FACE_AND_PLATE_MISMATCH') {
      desc = 'Wajah dan plat nomor tidak cocok (terdaftar $regPlate)';
    } else {
      desc = 'Wajah tidak cocok dengan data masuk plat $regPlate (Skor ${(simScore * 100).round()}%)';
    }

    if (attempt < maxMismatchAttempts) {
      return VerificationOutcome(
        record: ParkingRecord(
          timestamp: tsIso,
          gateMode: 'OUT',
          status: 'MISMATCH_RETRY',
          uiState: 'Peringatan $attempt/$maxMismatchAttempts',
          plateNumber: plateNumber,
          registeredPlate: regPlate,
          mismatchType: mismatchType,
          attempt: attempt,
          maxAttempt: maxMismatchAttempts,
          similarityScore: simScore,
          message: '$desc. Percobaan $attempt dari $maxMismatchAttempts.',
          registeredImageUrl: regImage,
          totalMasuk: store.totalMasuk,
          totalKeluar: store.totalKeluar,
          sedangDiDalam: store.sedangDiDalam,
          boxes: analysis.boxes,
        ),
        session: null,
        displayImagePath: imagePath,
      );
    }

    final rejected = await store.persistAndRecordRejected(
      plate: regPlate,
      detectedPlate: plateNumber,
      mismatchType: mismatchType,
      time: ts,
      imagePath: imagePath,
      registeredImageUrl: regImage,
      boxes: analysis.boxes,
      size: imageSize,
      plateScore: analysis.plateScore,
      faceMatch: simScore,
      rawCosine: rawCos,
      note: 'Alarm 3x verifikasi gagal: $desc',
    );
    resetMismatch();

    return VerificationOutcome(
      record: ParkingRecord(
        timestamp: tsIso,
        gateMode: 'OUT',
        ticketCode: rejected.id,
        status: 'ALARM',
        uiState: 'Alarm Aktif (3x Tidak Cocok)',
        plateNumber: plateNumber,
        registeredPlate: regPlate,
        mismatchType: mismatchType,
        attempt: maxMismatchAttempts,
        maxAttempt: maxMismatchAttempts,
        similarityScore: simScore,
        message: 'ALARM! 3x deteksi tidak cocok: $desc.',
        registeredImageUrl: regImage,
        totalMasuk: store.totalMasuk,
        totalKeluar: store.totalKeluar,
        sedangDiDalam: store.sedangDiDalam,
        boxes: analysis.boxes,
      ),
      session: rejected,
      displayImagePath: rejected.exitImage ?? imagePath,
    );
  }
}
