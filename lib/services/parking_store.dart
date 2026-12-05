import 'dart:math' as math;
import 'dart:ui' show Size;
import 'package:flutter/foundation.dart';
import '../models/bounding_box.dart';
import '../models/parking_session.dart';
import 'local_parking_db.dart';

/// Penyimpanan state sesi verifikasi sepeda motor masuk/keluar langsung di SQLite HP.
class ParkingStore extends ChangeNotifier {
  ParkingStore._();
  static final ParkingStore instance = ParkingStore._();

  final List<ParkingSession> _active = [];
  final List<ParkingSession> _closed = []; // terbaru di depan
  int _seq = 0;
  int _totalMasuk = 0;
  int _totalKeluar = 0;
  bool _scannerTabActive = true;

  List<ParkingSession> get active => List.unmodifiable(_active);
  List<ParkingSession> get closed => List.unmodifiable(_closed);
  int get activeCount => _active.length;
  int get sedangDiDalam => _active.length;
  int get totalMasuk => _totalMasuk;
  int get totalKeluar => _totalKeluar;
  bool get scannerTabActive => _scannerTabActive;

  void setScannerTabActive(bool active) {
    if (_scannerTabActive == active) return;
    _scannerTabActive = active;
    notifyListeners();
  }

  static String normalizePlateKey(String p) =>
      p.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase();

  ParkingSession? findActive(String plate) {
    final target = normalizePlateKey(plate);
    for (final s in _active) {
      if (normalizePlateKey(s.plate) == target) return s;
    }
    return null;
  }

  static double cosineSimilarity(List<double> a, List<double> b) {
    final len = math.min(a.length, b.length);
    if (len == 0) return 0.0;
    var dot = 0.0;
    var na = 0.0;
    var nb = 0.0;
    for (var i = 0; i < len; i++) {
      final va = a[i];
      final vb = b[i];
      dot += va * vb;
      na += va * va;
      nb += vb * vb;
    }
    final denom = math.sqrt(na) * math.sqrt(nb);
    if (denom < 1e-6) return 0.0;
    return dot / denom;
  }

  (ParkingSession, double)? findBestActiveByFace(
    List<double> probe, {
    required double minCosine,
  }) {
    ParkingSession? bestSession;
    var bestCos = -1.0;
    for (final s in _active) {
      final emb = s.entryFaceEmbedding;
      if (emb == null || emb.isEmpty) continue;
      final cos = cosineSimilarity(probe, emb);
      if (cos > bestCos) {
        bestCos = cos;
        bestSession = s;
      }
    }
    if (bestSession != null && bestCos >= minCosine) {
      return (bestSession, bestCos);
    }
    return null;
  }

  Future<void> initFromLocalDb() async {
    final data = await LocalParkingDb.instance.loadAll();
    if (data == null) return;
    final activeRaw = (data['active'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final historyRaw = (data['history'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    syncFromServer(
      dashboard: {
        'total_masuk': data['total_masuk'],
        'total_keluar': data['total_keluar'],
      },
      activeRows: activeRaw,
      historyRows: historyRaw,
    );
  }

  ParkingSession _create(String plate, DateTime t, {String? ticketCode}) {
    _seq++;
    return ParkingSession(
      id: (ticketCode != null && ticketCode.isNotEmpty) ? ticketCode : 'PK-${1000 + _seq}',
      plate: plate,
      entryTime: t,
    )..seq = _seq;
  }

  Future<ParkingSession> persistAndRecordEntry({
    required String plate,
    required DateTime time,
    String? imagePath,
    List<double>? faceEmbedding,
    List<BoundingBox> boxes = const [],
    Size? size,
    double? plateScore,
    bool manual = false,
    String? note,
  }) async {
    final dbRes = await LocalParkingDb.instance.insertEntry(
      plateNumber: plate,
      entryTimeIso: time.toIso8601String(),
      entryImagePath: imagePath,
      entryFaceEmbedding: faceEmbedding,
      boxes: boxes,
      entryPlateScore: plateScore,
      note: note,
    );
    return recordEntry(
      plate: plate,
      time: time,
      ticketCode: dbRes?['ticket_code'] as String?,
      imagePath: (dbRes?['entry_image_path'] as String?) ?? imagePath,
      faceEmbedding: faceEmbedding,
      boxes: boxes,
      size: size,
      plateScore: plateScore,
      manual: manual,
      note: note,
      serverTotalMasuk: (dbRes?['total_masuk'] as num?)?.toInt(),
      serverTotalKeluar: (dbRes?['total_keluar'] as num?)?.toInt(),
    );
  }

  ParkingSession recordEntry({
    required String plate,
    required DateTime time,
    String? ticketCode,
    String? imagePath,
    List<double>? faceEmbedding,
    List<BoundingBox> boxes = const [],
    Size? size,
    double? plateScore,
    bool manual = false,
    String? note,
    int? serverTotalMasuk,
    int? serverTotalKeluar,
  }) {
    final old = findActive(plate);
    if (old != null) _active.remove(old);
    final s = _create(plate, time, ticketCode: ticketCode)
      ..entryImage = imagePath
      ..entryFaceEmbedding = faceEmbedding
      ..entryBoxes = boxes
      ..entrySize = size
      ..entryPlateScore = plateScore
      ..manual = manual
      ..note = note;
    _active.insert(0, s);

    if (serverTotalMasuk != null) {
      _totalMasuk = serverTotalMasuk;
    } else {
      _totalMasuk++;
    }
    if (serverTotalKeluar != null) {
      _totalKeluar = serverTotalKeluar;
    }

    notifyListeners();
    return s;
  }

  Future<ParkingSession> persistAndRecordExit({
    required String plate,
    required DateTime time,
    String? ticketCode,
    String? imagePath,
    List<BoundingBox> boxes = const [],
    Size? size,
    double? plateScore,
    double? faceMatch,
    double? rawCosine,
    bool manual = false,
    String? note,
  }) async {
    final reg = findActive(plate);
    final effectiveTicket = ticketCode ?? reg?.id ?? '';
    final dbRes = await LocalParkingDb.instance.completeExit(
      ticketCode: effectiveTicket,
      plateNumber: plate,
      exitTimeIso: time.toIso8601String(),
      exitImagePath: imagePath,
      boxes: boxes,
      exitPlateScore: plateScore,
      faceSimilarity: faceMatch,
      rawCosine: rawCosine,
      note: note,
    );
    return recordExit(
      plate: plate,
      time: time,
      ticketCode: (dbRes?['ticket_code'] as String?) ?? effectiveTicket,
      imagePath: (dbRes?['exit_image_path'] as String?) ?? imagePath,
      boxes: boxes,
      size: size,
      plateScore: plateScore,
      faceMatch: faceMatch,
      manual: manual,
      note: note,
      serverTotalMasuk: (dbRes?['total_masuk'] as num?)?.toInt(),
      serverTotalKeluar: (dbRes?['total_keluar'] as num?)?.toInt(),
    );
  }

  ParkingSession recordExit({
    required String plate,
    required DateTime time,
    String? ticketCode,
    String? imagePath,
    List<BoundingBox> boxes = const [],
    Size? size,
    double? plateScore,
    double? faceMatch,
    bool manual = false,
    String? note,
    int? serverTotalMasuk,
    int? serverTotalKeluar,
  }) {
    var s = findActive(plate);
    if (s != null) {
      _active.remove(s);
    } else {
      s = _create(plate, time, ticketCode: ticketCode)
        ..entryKnown = false
        ..note = 'Data masuk tercatat di database lokal';
    }
    s
      ..exitTime = time
      ..status = SessionStatus.done
      ..exitImage = imagePath
      ..exitBoxes = boxes
      ..exitSize = size
      ..exitPlateScore = plateScore
      ..faceMatch = faceMatch
      ..manual = manual;
    if (note != null) {
      s
        ..note = note
        ..noteIsError = false;
    }
    _closed.insert(0, s);

    if (serverTotalMasuk != null) {
      _totalMasuk = serverTotalMasuk;
    }
    if (serverTotalKeluar != null) {
      _totalKeluar = serverTotalKeluar;
    } else {
      _totalKeluar++;
    }

    notifyListeners();
    return s;
  }

  Future<ParkingSession> persistAndRecordRejected({
    required String plate,
    String? detectedPlate,
    String? mismatchType,
    required DateTime time,
    String? imagePath,
    String? registeredImageUrl,
    List<BoundingBox> boxes = const [],
    Size? size,
    double? plateScore,
    double? faceMatch,
    double? rawCosine,
    required String note,
  }) async {
    final reg = findActive(plate);
    final dbRes = await LocalParkingDb.instance.insertRejected(
      plateNumber: reg?.plate ?? plate,
      entryTimeIso: reg?.entryTime.toIso8601String(),
      exitTimeIso: time.toIso8601String(),
      entryImagePath: reg?.entryImage ?? registeredImageUrl,
      exitImagePath: imagePath,
      entryBoxes: reg?.entryBoxes ?? const [],
      exitBoxes: boxes,
      exitPlateScore: plateScore,
      faceSimilarity: faceMatch,
      rawCosine: rawCosine,
      mismatchType: mismatchType ?? 'FACE_MISMATCH',
      note: note,
    );
    return recordRejected(
      plate: plate,
      detectedPlate: detectedPlate,
      mismatchType: mismatchType,
      time: time,
      ticketCode: dbRes?['ticket_code'] as String?,
      imagePath: (dbRes?['exit_image_path'] as String?) ?? imagePath,
      registeredImageUrl: registeredImageUrl,
      boxes: boxes,
      size: size,
      plateScore: plateScore,
      faceMatch: faceMatch,
      note: note,
      serverTotalMasuk: (dbRes?['total_masuk'] as num?)?.toInt(),
      serverTotalKeluar: (dbRes?['total_keluar'] as num?)?.toInt(),
    );
  }

  /// Percobaan keluar gagal sampai 3x (wajah / plat berbeda) -> catat insiden alarm.
  /// Sepeda asli yang terdaftar tetap berada di daftar sedang di dalam.
  ParkingSession recordRejected({
    required String plate,
    String? detectedPlate,
    String? mismatchType,
    required DateTime time,
    String? ticketCode,
    String? imagePath,
    String? registeredImageUrl,
    List<BoundingBox> boxes = const [],
    Size? size,
    double? plateScore,
    double? faceMatch,
    required String note,
    int? serverTotalMasuk,
    int? serverTotalKeluar,
  }) {
    final reg = findActive(plate);
    final s = _create(reg?.plate ?? plate, reg?.entryTime ?? time, ticketCode: ticketCode)
      ..detectedPlate = detectedPlate
      ..mismatchType = mismatchType
      ..entryKnown = reg != null
      ..entryImage = reg?.entryImage ?? registeredImageUrl
      ..entryBoxes = reg?.entryBoxes ?? const []
      ..entrySize = reg?.entrySize
      ..entryPlateScore = reg?.entryPlateScore
      ..exitTime = time
      ..exitImage = imagePath
      ..exitBoxes = boxes
      ..exitSize = size
      ..exitPlateScore = plateScore
      ..faceMatch = faceMatch
      ..status = SessionStatus.rejected
      ..note = note
      ..noteIsError = true;
    _closed.insert(0, s);

    if (serverTotalMasuk != null) _totalMasuk = serverTotalMasuk;
    if (serverTotalKeluar != null) _totalKeluar = serverTotalKeluar;

    notifyListeners();
    return s;
  }

  void syncFromDashboard(Map<String, dynamic> data) {
    final m = (data['total_masuk'] as num?)?.toInt();
    final k = (data['total_keluar'] as num?)?.toInt();
    var changed = false;
    if (m != null && m != _totalMasuk) {
      _totalMasuk = m;
      changed = true;
    }
    if (k != null && k != _totalKeluar) {
      _totalKeluar = k;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  void syncFromServer({
    Map<String, dynamic>? dashboard,
    List<Map<String, dynamic>>? activeRows,
    List<Map<String, dynamic>>? historyRows,
  }) {
    var changed = false;

    if (dashboard != null) {
      final m = (dashboard['total_masuk'] as num?)?.toInt();
      final k = (dashboard['total_keluar'] as num?)?.toInt();
      if (m != null && m != _totalMasuk) {
        _totalMasuk = m;
        changed = true;
      }
      if (k != null && k != _totalKeluar) {
        _totalKeluar = k;
        changed = true;
      }
    }

    final localById = <String, ParkingSession>{
      for (final s in _active) s.id: s,
      for (final s in _closed) s.id: s,
    };

    if (activeRows != null) {
      final parsed = <ParkingSession>[];
      for (var i = 0; i < activeRows.length; i++) {
        final s = ParkingSession.fromDbRow(activeRows[i], seq: activeRows.length - i);
        final prev = localById[s.id];
        if (prev != null) {
          s.entryImage ??= prev.entryImage;
          s.entrySize ??= prev.entrySize;
          s.entryFaceEmbedding ??= prev.entryFaceEmbedding;
          if (s.entryBoxes.isEmpty && prev.entryBoxes.isNotEmpty) s.entryBoxes = prev.entryBoxes;
        }
        parsed.add(s);
      }
      _active
        ..clear()
        ..addAll(parsed);
      changed = true;
    }

    if (historyRows != null) {
      final parsed = <ParkingSession>[];
      for (var i = 0; i < historyRows.length; i++) {
        final s = ParkingSession.fromDbRow(historyRows[i], seq: historyRows.length - i);
        final prev = localById[s.id];
        if (prev != null) {
          s.entryImage ??= prev.entryImage;
          s.entrySize ??= prev.entrySize;
          s.exitImage ??= prev.exitImage;
          s.exitSize ??= prev.exitSize;
          if (s.entryBoxes.isEmpty && prev.entryBoxes.isNotEmpty) s.entryBoxes = prev.entryBoxes;
          if (s.exitBoxes.isEmpty && prev.exitBoxes.isNotEmpty) s.exitBoxes = prev.exitBoxes;
        }
        parsed.add(s);
      }
      _closed
        ..clear()
        ..addAll(parsed);
      changed = true;
    }

    if (changed) notifyListeners();
  }

  void loadDemo({required List<ParkingSession> active, required List<ParkingSession> closed}) {
    _active
      ..clear()
      ..addAll(active);
    _closed
      ..clear()
      ..addAll(closed);
    final doneCount = closed.where((s) => s.status == SessionStatus.done).length;
    _totalMasuk = active.length + doneCount;
    _totalKeluar = doneCount;
    _seq = 100;
    notifyListeners();
  }

  Future<void> clearAllPersisted() async {
    await LocalParkingDb.instance.clearAll();
    clearAll();
  }

  void clearAll() {
    _active.clear();
    _closed.clear();
    _totalMasuk = 0;
    _totalKeluar = 0;
    _seq = 0;
    notifyListeners();
  }

  // ---- statistik ----
  static bool _today(DateTime t) {
    final n = DateTime.now();
    return t.year == n.year && t.month == n.month && t.day == n.day;
  }

  int get doneToday => _closed.where((s) => s.status == SessionStatus.done && _today(s.closedAt)).length;
  int get rejectedToday => _closed.where((s) => s.status == SessionStatus.rejected && _today(s.closedAt)).length;

  // ---- format ----
  static String _two(int n) => n.toString().padLeft(2, '0');
  static String hhmm(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';
  static String hhmmss(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';
  static String hm(DateTime t) => '${hhmm(t)} WIB';

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'Mei', 'Jun', 'Jul', 'Agu', 'Sep', 'Okt', 'Nov', 'Des'];
  static String dateTime(DateTime t) => '${t.day} ${_months[t.month - 1]} ${t.year}, ${hm(t)}';

  static String durationText(Duration d) => '${d.inHours} j ${d.inMinutes % 60} m';
  static String durationShort(Duration d) => '${d.inHours}j ${d.inMinutes % 60}m';
  static String durationLong(Duration d) => '${d.inHours} Jam ${d.inMinutes % 60} Menit';
  static String durationWords(Duration d) => '${d.inHours} jam ${d.inMinutes % 60} menit';
}
