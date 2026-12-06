import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:platewatch/core/app_colors.dart';
import 'package:platewatch/core/constants.dart';
import 'package:platewatch/main.dart';
import 'package:platewatch/models/bounding_box.dart';
import 'package:platewatch/models/parking_record.dart';
import 'package:platewatch/models/parking_session.dart';
import 'package:platewatch/services/alarm_sound_service.dart';
import 'package:platewatch/services/api_service.dart';
import 'package:platewatch/services/parking_store.dart';
import 'package:platewatch/services/parking_verifier.dart';
import 'package:platewatch/views/active_parking_screen.dart';
import 'package:platewatch/views/camera_screen.dart';
import 'package:platewatch/views/main_shell.dart';
import 'package:platewatch/widgets/camera_panel.dart';

void main() {
  testWidgets('PlateWatchApp memakai palet Kawaii Soft-Pink (Anti-AI Slop)', (WidgetTester tester) async {
    expect(AppColors.bg, const Color(0xFFFFF8FA));
    expect(AppColors.textDark, const Color(0xFF4A2C36));
    expect(AppColors.primary, const Color(0xFFF4729B));
    expect(
      AlarmSoundService.faceCoveredSpeech,
      'Wajah anda tertutup, mohon untuk diperlihatkan wajahnya',
    );

    final det = DetectFrameResult.fromJson({
      'face_detected': false,
      'face_covered': true,
      'plate_detected': true,
      'ready_to_capture': false,
      'plate_candidate': 'B 4821 SKA',
      'boxes': [],
      'message': AlarmSoundService.faceCoveredSpeech,
    });
    expect(det.faceCovered, isTrue);
    expect(det.readyToCapture, isFalse);

    await tester.pumpWidget(const PlateWatchApp());
    expect(find.byType(PlateWatchApp), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 4600));
  });

  testWidgets('Dashboard menampilkan Total Sepeda Masuk dan Total Sepeda Keluar tanpa tarif', (WidgetTester tester) async {
    final store = ParkingStore.instance..clearAll();
    store.recordEntry(plate: 'B 4821 SKA', time: DateTime(2026, 11, 25, 8, 0));
    store.recordEntry(plate: 'D 3920 KL', time: DateTime(2026, 11, 25, 8, 10));
    store.recordExit(plate: 'D 3920 KL', time: DateTime(2026, 11, 25, 9, 15));

    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: ActiveParkingScreen())));

    expect(find.text('Total Sepeda Masuk'), findsOneWidget);
    expect(find.text('Total Sepeda Keluar'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('B 4821 SKA'), findsOneWidget);
    expect(find.textContaining('Omzet'), findsNothing);
    expect(find.textContaining('Tarif'), findsNothing);

    store.clearAll();
  });

  test('AppConstants enforces RFC1918/HTTPS URL security and local/remote media paths', () {
    expect(AppConstants.isAllowedServerUrl('http://192.168.27.97:8001'), isTrue);
    expect(AppConstants.isAllowedServerUrl('http://10.0.2.2:8001'), isTrue);
    expect(AppConstants.isAllowedServerUrl('http://172.16.5.4:8001'), isTrue);
    expect(AppConstants.isAllowedServerUrl('http://localhost:8001'), isTrue);
    expect(AppConstants.isAllowedServerUrl('https://parking.example.com'), isTrue);

    expect(AppConstants.isAllowedServerUrl('http://8.8.8.8:8001'), isFalse);
    expect(AppConstants.isAllowedServerUrl('http://parking.example.com:8001'), isFalse);
    expect(AppConstants.isAllowedServerUrl('http://user:pass@192.168.1.1:8001'), isFalse);
    expect(AppConstants.isAllowedServerUrl(''), isFalse);

    AppConstants.setBaseUrl('http://192.168.27.97:8001/');
    expect(AppConstants.baseUrl, 'http://192.168.27.97:8001');
    expect(AppConstants.analyzeFrameEndpoint, 'http://192.168.27.97:8001/analyze-frame');
    AppConstants.setApiKey('secret_test_key');
    expect(AppConstants.authHeaders()['X-API-Key'], 'secret_test_key');
    expect(AppConstants.isRemoteMediaRef('/data/user/0/com.example.platewatch/files/platewatch_snapshots/snap_1.jpg'), isFalse);
  });

  test('ParkingVerifier runs on-device entry, exit, 3x mismatch alarm, and SQLite row parsing', () async {
    final store = ParkingStore.instance..clearAll();
    final verifier = ParkingVerifier.instance..resetMismatch();

    final boxes = [BoundingBox(label: 'face', confidence: 0.95, x1: 0.1, y1: 0.1, x2: 0.4, y2: 0.4)];
    final embOwner = [1.0, 0.0, 0.0, 0.0];
    final embStranger = [0.0, 1.0, 0.0, 0.0];

    // 1. Entry baru
    final entryRes = await verifier.evaluateAndPersist(
      analysis: AnalyzeFrameResult(
        timestamp: '2026-12-06T08:00:00',
        faceDetected: true,
        plateDetected: true,
        plateNumber: 'P 1234 AB',
        plateScore: 0.92,
        faceEmbedding: embOwner,
        boxes: boxes,
      ),
      imagePath: '/data/user/0/com.example.platewatch/files/snap_entry.jpg',
      now: DateTime(2026, 12, 6, 8, 0, 0),
    );
    expect(entryRes.record.status, 'ENTRY_SUCCESS');
    expect(store.sedangDiDalam, 1);
    expect(store.active.first.entryFaceEmbedding, embOwner);

    // 2. Percobaan keluar orang asing 1x & 2x -> MISMATCH_RETRY, ke-3 -> ALARM
    for (var i = 1; i <= 2; i++) {
      final retryRes = await verifier.evaluateAndPersist(
        analysis: AnalyzeFrameResult(
          timestamp: '2026-12-06T08:05:0$i',
          faceDetected: true,
          plateDetected: true,
          plateNumber: 'P1234AB',
          plateScore: 0.90,
          faceEmbedding: embStranger,
          boxes: boxes,
        ),
        imagePath: '/tmp/retry_$i.jpg',
        now: DateTime(2026, 12, 6, 8, 5, i),
      );
      expect(retryRes.record.status, 'MISMATCH_RETRY');
      expect(retryRes.record.attempt, i);
    }

    final alarmRes = await verifier.evaluateAndPersist(
      analysis: AnalyzeFrameResult(
        timestamp: '2026-12-06T08:05:03',
        faceDetected: true,
        plateDetected: true,
        plateNumber: 'P 1234 AB',
        plateScore: 0.90,
        faceEmbedding: embStranger,
        boxes: boxes,
      ),
      imagePath: '/data/user/0/com.example.platewatch/files/snap_alarm.jpg',
      now: DateTime(2026, 12, 6, 8, 5, 3),
    );
    expect(alarmRes.record.status, 'ALARM');
    expect(alarmRes.record.mismatchType, 'FACE_MISMATCH');
    expect(store.sedangDiDalam, 1);
    expect(store.closed.length, 1);
    expect(store.closed.first.status, SessionStatus.rejected);

    // 3. Pemilik asli keluar -> EXIT_SUCCESS
    final exitRes = await verifier.evaluateAndPersist(
      analysis: AnalyzeFrameResult(
        timestamp: '2026-12-06T08:10:00',
        faceDetected: true,
        plateDetected: true,
        plateNumber: 'P 1234 AB',
        plateScore: 0.94,
        faceEmbedding: embOwner,
        boxes: boxes,
      ),
      imagePath: '/data/user/0/com.example.platewatch/files/snap_exit.jpg',
      now: DateTime(2026, 12, 6, 8, 10, 0),
    );
    expect(exitRes.record.status, 'EXIT_SUCCESS');
    expect(store.sedangDiDalam, 0);
    expect(store.totalKeluar, 1);

    // 4. Reload row format SQLite HP menjaga embedding & path lokal
    store.syncFromServer(
      dashboard: {'total_masuk': 1, 'total_keluar': 0},
      activeRows: [
        {
          'id': 9,
          'ticket_code': 'PK-LOCAL01',
          'plate_number': 'P 5555 XY',
          'status': 'ACTIVE',
          'entry_time': '2026-12-06T09:00:00',
          'entry_image_path': '/data/user/0/com.example.platewatch/files/platewatch_snapshots/snap_a.jpg',
          'entry_face_embedding': '[0.5, 0.5, 0.5, 0.5]',
          'entry_boxes_json': '[{"label":"face","confidence":0.95,"x1":0.1,"y1":0.1,"x2":0.4,"y2":0.4}]',
        },
      ],
      historyRows: [],
    );
    expect(store.active.first.entryImage, '/data/user/0/com.example.platewatch/files/platewatch_snapshots/snap_a.jpg');
    expect(store.active.first.entryFaceEmbedding, [0.5, 0.5, 0.5, 0.5]);

    verifier.resetMismatch();
    store.clearAll();
  });

  testWidgets('CameraView retry button works and CameraScreen survives pause/resume lifecycle', (WidgetTester tester) async {
    var retried = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CameraView(
            controller: null,
            error: 'Kamera error sementara',
            onRetry: () => retried = true,
          ),
        ),
      ),
    );
    expect(find.text('Buka Ulang Kamera'), findsOneWidget);
    await tester.tap(find.text('Buka Ulang Kamera'));
    expect(retried, isTrue);

    await tester.pumpWidget(const MaterialApp(home: CameraScreen()));
    await tester.pump(const Duration(milliseconds: 50));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(const Duration(milliseconds: 20));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(milliseconds: 20));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(CameraScreen), findsOneWidget);
  });

  testWidgets('MainShell survives rapid tab switching Scanner -> Dashboard -> Riwayat -> Scanner', (WidgetTester tester) async {
    ParkingStore.instance.setScannerTabActive(true);
    await tester.pumpWidget(const MaterialApp(home: MainShell()));
    await tester.pump(const Duration(milliseconds: 80));

    await tester.tap(find.text('Dashboard'));
    await tester.pump(const Duration(milliseconds: 80));
    expect(ParkingStore.instance.scannerTabActive, isFalse);

    await tester.tap(find.text('Riwayat'));
    await tester.pump(const Duration(milliseconds: 80));
    expect(ParkingStore.instance.scannerTabActive, isFalse);

    await tester.tap(find.text('Scanner'));
    await tester.pump(const Duration(milliseconds: 120));
    expect(ParkingStore.instance.scannerTabActive, isTrue);

    await tester.tap(find.text('Dashboard'));
    await tester.pump(const Duration(milliseconds: 40));
    await tester.tap(find.text('Scanner'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(ParkingStore.instance.scannerTabActive, isTrue);
    expect(find.byType(CameraScreen), findsOneWidget);
  });

  test('HealthCheckResult formats active backend models summary cleanly', () {
    const h = HealthCheckResult(
      reachable: true,
      authRequired: true,
      authenticated: true,
      models: {
        'yunet': true,
        'sface': true,
        'face_yolo': true,
        'plate_yolo': false,
        'easyocr': true,
      },
      message: 'OK',
    );
    expect(h.isReady, isTrue);
    expect(h.modelsSummary, 'YuNet, SFace, Face YOLO, EasyOCR');
  });
}
