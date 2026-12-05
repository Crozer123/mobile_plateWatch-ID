import 'dart:async';
import 'dart:io';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../core/app_colors.dart';
import '../core/app_theme.dart';
import '../core/constants.dart';
import '../core/demo_data.dart';
import '../core/scan_status.dart';
import '../models/bounding_box.dart';
import '../models/parking_record.dart';
import '../models/parking_session.dart';
import '../services/alarm_sound_service.dart';
import '../services/api_service.dart';
import '../services/mock_scan_service.dart';
import '../services/parking_store.dart';
import '../services/parking_verifier.dart';
import '../widgets/app_card.dart';
import '../widgets/bbox_pointer.dart';
import '../widgets/camera_panel.dart';
import '../widgets/kawaii_decorations.dart';
import '../widgets/scanner_status_banner.dart';
import 'alarm_screen.dart';
import 'scan_success_screen.dart';

/// HALAMAN KAMERA AUTO-CAPTURE (Gaya Kawaii Polaroid Smart Viewfinder):
/// - Kamera berjalan otomatis memeriksa setiap frame untuk mendeteksi WAJAH & PLAT.
/// - Tidak ada tombol foto manual: saat wajah & plat sama-sama terlihat, kamera
///   langsung memotret & mencocokkan data Masuk / Keluar otomatis.
/// - Jika keluar berbeda wajah atau plat hingga 3x deteksi, alarm berbunyi.
class CameraScreen extends StatefulWidget {
  const CameraScreen({super.key});
  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen> with WidgetsBindingObserver {
  final _api = ApiService();
  final _store = ParkingStore.instance;

  CameraController? _cam;
  String? _camError;
  int _camEpoch = 0;
  bool _camInitializing = false;
  bool _camReinitPending = false;
  bool _pickingGallery = false;
  Future<void>? _disposeFuture;
  AppLifecycleState _appLifecycle = AppLifecycleState.resumed;
  bool _wasScannerActive = true;

  Timer? _autoTimer;
  bool _autoScanEnabled = true;
  bool _checkingFrame = false;
  bool _busy = false;
  bool _serverError = false;
  DateTime _cooldownUntil = DateTime.fromMillisecondsSinceEpoch(0);

  List<BoundingBox> _liveBoxes = const [];
  bool _faceDetected = false;
  bool _faceCovered = false;
  bool _plateDetected = false;
  String? _plateCandidate;
  String _liveMessage = 'Arahkan wajah & plat motor ke bingkai manis ini ya~';

  ParkingRecord? _mismatchBanner;
  int _mismatchAttempt = 0;

  @override
  void initState() {
    super.initState();
    _wasScannerActive = _store.scannerTabActive;
    _store.addListener(_onStoreChanged);
    WidgetsBinding.instance.addObserver(this);
    if (_wasScannerActive) {
      _ensureCameraReady();
    }
    _syncDashboard();
    _autoTimer = Timer.periodic(const Duration(milliseconds: 1100), (_) => _autoTick());
  }

  @override
  void dispose() {
    _store.removeListener(_onStoreChanged);
    WidgetsBinding.instance.removeObserver(this);
    _autoTimer?.cancel();
    _camEpoch++;
    _cam?.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    final nowActive = _store.scannerTabActive;
    if (nowActive == _wasScannerActive) return;
    _wasScannerActive = nowActive;
    if (!nowActive) {
      _releaseCamera();
    } else if (mounted && _appLifecycle == AppLifecycleState.resumed && !_pickingGallery) {
      _ensureCameraReady();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appLifecycle = state;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _releaseCamera();
    } else if (state == AppLifecycleState.resumed) {
      if (!_pickingGallery && _store.scannerTabActive) {
        _ensureCameraReady();
      }
    }
  }

  Future<void> _syncDashboard() async {
    await _store.initFromLocalDb();
    final health = await _api.checkHealthDetailed();
    if (!mounted) return;
    if (health.isReady && _serverError) {
      setState(() => _serverError = false);
    }
  }

  Future<void> _releaseCamera() async {
    _camEpoch++;
    final old = _cam;
    if (mounted) {
      setState(() => _cam = null);
    } else {
      _cam = null;
    }
    if (old != null) {
      final f = old.dispose();
      _disposeFuture = f;
      try {
        await f;
      } catch (_) {
      } finally {
        if (identical(_disposeFuture, f)) _disposeFuture = null;
      }
    }
  }

  Future<void> _ensureCameraReady() async {
    if (!mounted || !_store.scannerTabActive) return;
    if (_pickingGallery || _appLifecycle != AppLifecycleState.resumed) return;
    final existing = _cam;
    if (existing != null && existing.value.isInitialized && !existing.value.hasError) {
      return;
    }
    if (_camInitializing) {
      _camReinitPending = true;
      return;
    }

    _camInitializing = true;
    final epoch = ++_camEpoch;
    if (mounted && _camError != null) {
      setState(() => _camError = null);
    }

    try {
      final pendingDispose = _disposeFuture;
      if (pendingDispose != null) {
        await pendingDispose;
      }
      if (!mounted ||
          epoch != _camEpoch ||
          !_store.scannerTabActive ||
          _appLifecycle != AppLifecycleState.resumed ||
          _pickingGallery) {
        return;
      }

      final cams = await availableCameras();
      if (!mounted ||
          epoch != _camEpoch ||
          !_store.scannerTabActive ||
          _appLifecycle != AppLifecycleState.resumed ||
          _pickingGallery) {
        return;
      }
      if (cams.isEmpty) {
        setState(() => _camError = 'Kamera tidak ditemukan.\nCoba pakai tombol galeri di atas ya!');
        return;
      }

      final cam = cams.firstWhere((c) => c.lensDirection == CameraLensDirection.back, orElse: () => cams.first);
      CameraController? created;
      Object? lastErr;
      for (var attempt = 0; attempt < 2; attempt++) {
        if (!mounted ||
            epoch != _camEpoch ||
            !_store.scannerTabActive ||
            _appLifecycle != AppLifecycleState.resumed ||
            _pickingGallery) {
          return;
        }
        final ctrl = CameraController(cam, ResolutionPreset.medium, enableAudio: false);
        try {
          await ctrl.initialize();
          created = ctrl;
          lastErr = null;
          break;
        } catch (e) {
          lastErr = e;
          try {
            await ctrl.dispose();
          } catch (_) {}
          if (attempt == 0) {
            await Future.delayed(const Duration(milliseconds: 350));
          }
        }
      }

      if (created == null) {
        if (mounted && epoch == _camEpoch) {
          final isPerm = lastErr is CameraException &&
              (lastErr.code.toLowerCase().contains('access') || lastErr.code.toLowerCase().contains('permission'));
          setState(() {
            _camError = isPerm
                ? 'Izin kamera belum diberikan.\nIzinkan kamera lalu ketuk Buka Ulang Kamera.'
                : 'Kamera belum bisa dibuka.\nKetuk Buka Ulang Kamera atau pakai Galeri.';
          });
        }
        return;
      }

      if (!mounted ||
          epoch != _camEpoch ||
          !_store.scannerTabActive ||
          _appLifecycle != AppLifecycleState.resumed ||
          _pickingGallery) {
        try {
          await created.dispose();
        } catch (_) {}
        return;
      }

      try {
        await created.setFlashMode(FlashMode.off);
      } catch (_) {}

      if (!mounted ||
          epoch != _camEpoch ||
          !_store.scannerTabActive ||
          _appLifecycle != AppLifecycleState.resumed ||
          _pickingGallery) {
        try {
          await created.dispose();
        } catch (_) {}
        return;
      }

      setState(() {
        _cam = created;
        _camError = null;
      });
    } catch (_) {
      if (mounted && epoch == _camEpoch) {
        setState(() => _camError = 'Kamera belum bisa dibuka.\nCek izin kamera di setelan HP yuk!');
      }
    } finally {
      _camInitializing = false;
      final wantRetry = _camReinitPending;
      _camReinitPending = false;
      if (wantRetry &&
          mounted &&
          _store.scannerTabActive &&
          _appLifecycle == AppLifecycleState.resumed &&
          !_pickingGallery &&
          _cam == null) {
        scheduleMicrotask(_ensureCameraReady);
      }
    }
  }

  Future<void> _autoTick() async {
    if (!mounted) return;
    if (!_autoScanEnabled || _busy || _checkingFrame || _pickingGallery) return;
    if (_appLifecycle != AppLifecycleState.resumed) return;
    if (!_store.scannerTabActive) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    if (DateTime.now().isBefore(_cooldownUntil)) return;

    final c = _cam;
    if (c == null || !c.value.isInitialized || c.value.hasError || c.value.isTakingPicture) return;

    _checkingFrame = true;
    File? frameFile;
    try {
      final x = await c.takePicture();
      frameFile = File(x.path);

      if (kUseMockScan) {
        await _processCaptured(frameFile);
        frameFile = null;
        return;
      }

      final det = await _api.detectFrame(frameFile.path);
      if (!mounted) return;

      if (det == null) {
        setState(() {
          _serverError = true;
          _faceDetected = false;
          _faceCovered = false;
          _plateDetected = false;
          _plateCandidate = null;
          _liveBoxes = const [];
        });
        return;
      }

      setState(() {
        _serverError = false;
        _liveBoxes = det.boxes;
        _faceDetected = det.faceDetected;
        _faceCovered = det.faceCovered;
        _plateDetected = det.plateDetected;
        _plateCandidate = det.plateCandidate;
        _liveMessage = det.message;
      });

      if (det.faceCovered && !det.readyToCapture) {
        await AlarmSoundService.instance.speakFaceCoveredWarning();
      } else if (det.faceDetected) {
        await AlarmSoundService.instance.stopSpeaking();
      }

      if (det.readyToCapture) {
        final captured = frameFile;
        frameFile = null;
        await _processCaptured(captured);
      }
    } catch (_) {
      // Abaikan frame error sesaat; loop akan lanjut di tick berikutnya
    } finally {
      if (frameFile != null) {
        try {
          if (await frameFile.exists()) await frameFile.delete();
        } catch (_) {}
      }
      _checkingFrame = false;
    }
  }

  Future<void> _pickGallery() async {
    if (_busy || _pickingGallery) return;
    _pickingGallery = true;
    await _releaseCamera();
    try {
      final x = await ImagePicker().pickImage(source: ImageSource.gallery);
      if (x != null && mounted) {
        await _processCaptured(File(x.path), keepFileOnNonTerminal: true);
      }
    } finally {
      _pickingGallery = false;
      if (mounted && _store.scannerTabActive && _appLifecycle == AppLifecycleState.resumed) {
        await _ensureCameraReady();
      }
    }
  }

  Future<Size?> _readSize(File f) async {
    try {
      final img = await decodeImageFromList(await f.readAsBytes());
      return Size(img.width.toDouble(), img.height.toDouble());
    } catch (_) {
      return null;
    }
  }

  Future<void> _processCaptured(File image, {bool keepFileOnNonTerminal = false}) async {
    var keepFile = keepFileOnNonTerminal;
    setState(() {
      _busy = true;
      _serverError = false;
    });

    try {
      final size = await _readSize(image);
      late final ParkingRecord rec;
      ParkingSession? persistedSession;
      String displayImagePath = image.path;
      var persistedInVerifier = false;

      if (kUseMockScan) {
        final mock = await MockScanService.scan(image.path);
        if (!mounted) return;
        if (mock == null) {
          _cooldownUntil = DateTime.now().add(const Duration(seconds: 2));
          return;
        }
        rec = mock;
      } else {
        final analysis = await _api.analyzeFrame(image.path);
        if (!mounted) return;
        if (analysis == null) {
          setState(() => _serverError = true);
          _cooldownUntil = DateTime.now().add(const Duration(seconds: 2));
          return;
        }
        final outcome = await ParkingVerifier.instance.evaluateAndPersist(
          analysis: analysis,
          imagePath: image.path,
          imageSize: size,
          gateMode: 'AUTO',
        );
        if (!mounted) return;
        rec = outcome.record;
        persistedSession = outcome.session;
        displayImagePath = outcome.displayImagePath;
        persistedInVerifier = true;
      }

      final phase = rec.phase;
      setState(() {
        _busy = false;
        _liveBoxes = rec.boxes;
      });

      switch (phase) {
        case ScanPhase.success:
          if (displayImagePath == image.path) {
            keepFile = true;
          }
          await AlarmSoundService.instance.stopSpeaking();
          if (!mounted) return;
          setState(() {
            _mismatchBanner = null;
            _mismatchAttempt = 0;
            _faceCovered = false;
          });
          final entry = rec.isEntryResult;
          final session = persistedInVerifier
              ? persistedSession
              : (entry
                  ? _store.recordEntry(
                      plate: rec.plateNumber,
                      time: rec.time,
                      ticketCode: rec.ticketCode,
                      imagePath: displayImagePath,
                      boxes: rec.boxes,
                      size: size,
                      plateScore: rec.plateScore,
                      serverTotalMasuk: rec.totalMasuk,
                      serverTotalKeluar: rec.totalKeluar,
                    )
                  : _store.recordExit(
                      plate: rec.plateNumber,
                      time: rec.time,
                      ticketCode: rec.ticketCode,
                      imagePath: displayImagePath,
                      boxes: rec.boxes,
                      size: size,
                      plateScore: rec.plateScore,
                      faceMatch: rec.faceScore,
                      serverTotalMasuk: rec.totalMasuk,
                      serverTotalKeluar: rec.totalKeluar,
                    ));
          await Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => ScanSuccessScreen(
              record: rec,
              session: session,
              imagePath: displayImagePath,
              imageSize: size,
              isEntry: entry,
            ),
          ));
          _cooldownUntil = DateTime.now().add(const Duration(seconds: 2));
          if (mounted) {
            setState(() {
              _liveBoxes = const [];
              _faceDetected = false;
              _plateDetected = false;
              _plateCandidate = null;
            });
            if (_store.scannerTabActive && _appLifecycle == AppLifecycleState.resumed) {
              await _ensureCameraReady();
            }
          }
          break;

        case ScanPhase.mismatchRetry:
          await AlarmSoundService.instance.playWarningBeep();
          if (!mounted) return;
          setState(() {
            _mismatchBanner = rec;
            _mismatchAttempt = rec.attempt;
          });
          _cooldownUntil = DateTime.now().add(const Duration(milliseconds: 2200));
          break;

        case ScanPhase.alarm:
          if (displayImagePath == image.path) {
            keepFile = true;
          }
          await AlarmSoundService.instance.stopSpeaking();
          if (!mounted) return;
          setState(() {
            _mismatchBanner = null;
            _mismatchAttempt = 0;
            _faceCovered = false;
          });
          final regPlate = rec.registeredPlate ?? rec.plateNumber;
          final registered = _store.findActive(regPlate);
          if (!persistedInVerifier) {
            _store.recordRejected(
              plate: regPlate,
              detectedPlate: rec.plateNumber,
              mismatchType: rec.mismatchType,
              time: rec.time,
              ticketCode: rec.ticketCode,
              imagePath: displayImagePath,
              registeredImageUrl: rec.registeredImageUrl,
              boxes: rec.boxes,
              size: size,
              plateScore: rec.plateScore,
              faceMatch: rec.faceScore,
              note: rec.message.isNotEmpty ? rec.message : 'Alarm 3x verifikasi berbeda',
              serverTotalMasuk: rec.totalMasuk,
              serverTotalKeluar: rec.totalKeluar,
            );
          }
          await Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => AlarmScreen(
              record: rec,
              registered: registered,
              imagePath: displayImagePath,
              imageSize: size,
            ),
          ));
          _cooldownUntil = DateTime.now().add(const Duration(seconds: 3));
          if (mounted && _store.scannerTabActive && _appLifecycle == AppLifecycleState.resumed) {
            await _ensureCameraReady();
          }
          break;

        case ScanPhase.manual:
        case ScanPhase.retrying:
          if (rec.faceCovered) {
            await AlarmSoundService.instance.speakFaceCoveredWarning();
          }
          if (!mounted) return;
          setState(() {
            _faceCovered = rec.faceCovered;
            if (rec.message.isNotEmpty) _liveMessage = rec.message;
          });
          _cooldownUntil = DateTime.now().add(const Duration(milliseconds: 1500));
          break;
      }
    } finally {
      if (mounted && _busy) {
        setState(() => _busy = false);
      }
      if (!keepFile) {
        try {
          if (await image.exists()) await image.delete();
        } catch (_) {}
      }
    }
  }

  Future<void> _resetMismatch() async {
    ParkingVerifier.instance.resetMismatch();
    if (!mounted) return;
    setState(() {
      _mismatchBanner = null;
      _mismatchAttempt = 0;
    });
  }

  Future<void> _showServerDialog() async {
    final urlCtrl = TextEditingController(text: AppConstants.baseUrl);
    final keyCtrl = TextEditingController(text: AppConstants.apiKey);
    String? testMsg;
    bool testOk = false;
    bool testing = false;
    bool hideKey = true;

    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDlgState) => AlertDialog(
            title: Row(children: [
              const KawaiiSparkle(size: 18, color: AppColors.primary),
              const SizedBox(width: 8),
              Text('Koneksi Server AI', style: AppTheme.heading(size: 19, color: AppColors.textDark)),
            ]),
            content: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(
                  'Pastikan HP dan laptop satu WiFi ya. Isi IP laptop, port FastAPI, serta API Key server:',
                  style: AppTheme.body(size: 12.5, color: AppColors.textMuted, height: 1.5),
                ),
                const SizedBox(height: 12),
                Text('URL Server (LAN / HTTPS)', style: AppTheme.body(size: 11.5, w: FontWeight.w700, color: AppColors.textDark)),
                const SizedBox(height: 4),
                TextField(
                  controller: urlCtrl,
                  keyboardType: TextInputType.url,
                  style: AppTheme.mono(size: 13, color: AppColors.textDark),
                  decoration: const InputDecoration(hintText: 'http://192.168.27.97:8001'),
                ),
                const SizedBox(height: 10),
                Text('API Key (X-API-Key)', style: AppTheme.body(size: 11.5, w: FontWeight.w700, color: AppColors.textDark)),
                const SizedBox(height: 4),
                TextField(
                  controller: keyCtrl,
                  obscureText: hideKey,
                  enableSuggestions: false,
                  autocorrect: false,
                  style: AppTheme.mono(size: 12.5, color: AppColors.textDark),
                  decoration: InputDecoration(
                    hintText: 'Salin dari .platewatch_secret',
                    suffixIcon: IconButton(
                      icon: Icon(hideKey ? Icons.visibility_rounded : Icons.visibility_off_rounded, size: 18),
                      onPressed: () => setDlgState(() => hideKey = !hideKey),
                    ),
                  ),
                ),
                if (testMsg != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                    decoration: BoxDecoration(
                      color: testOk ? AppColors.successBg : AppColors.dangerBg,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: testOk ? AppColors.successBorder : AppColors.dangerBorder,
                      ),
                    ),
                    child: Text(
                      testMsg!,
                      style: AppTheme.body(
                        size: 11.5,
                        w: FontWeight.w700,
                        color: testOk ? AppColors.success : AppColors.danger,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: testing
                        ? null
                        : () async {
                            await _store.clearAllPersisted();
                            ParkingVerifier.instance.resetMismatch();
                            if (!ctx.mounted) return;
                            setDlgState(() {
                              testOk = true;
                              testMsg = 'Database SQLite HP & foto snapshot lokal berhasil direset.';
                            });
                          },
                    icon: const Icon(Icons.delete_outline_rounded, size: 17, color: AppColors.danger),
                    label: Text(
                      'Reset Data Parkir (SQLite HP)',
                      style: AppTheme.body(size: 11.5, w: FontWeight.w700, color: AppColors.danger),
                    ),
                  ),
                ),
              ]),
            ),
            actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            actions: [
              Row(children: [
                Expanded(
                  child: SquishyButton(
                    label: testing ? 'Mengecek...' : 'Tes Koneksi',
                    variant: SquishyVariant.secondary,
                    compact: true,
                    onPressed: testing
                        ? null
                        : () async {
                            setDlgState(() {
                              testing = true;
                              testMsg = null;
                            });
                            final res = await _api.checkHealthDetailed(
                              baseUrl: urlCtrl.text,
                              apiKey: keyCtrl.text,
                            );
                            if (!ctx.mounted) return;
                            setDlgState(() {
                              testing = false;
                              testOk = res.isReady;
                              testMsg = res.message;
                            });
                          },
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: SquishyButton(
                    label: 'Simpan ✨',
                    variant: SquishyVariant.primary,
                    compact: true,
                    onPressed: testing
                        ? null
                        : () async {
                            final err = await AppConstants.saveConfig(
                              url: urlCtrl.text,
                              key: keyCtrl.text,
                            );
                            if (!ctx.mounted) return;
                            if (err != null) {
                              setDlgState(() {
                                testOk = false;
                                testMsg = err;
                              });
                              return;
                            }
                            Navigator.pop(ctx);
                            _syncDashboard();
                            if (mounted) setState(() => _serverError = false);
                          },
                  ),
                ),
              ]),
            ],
          ),
        ),
      );
    } finally {
      urlCtrl.dispose();
      keyCtrl.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasMismatch = _mismatchBanner != null;
    final bothReady = _faceDetected && _plateDetected;

    return Scaffold(
      body: KawaiiBackground(
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: Column(children: [
              // Bar atas: Galeri | Pill Auto-Capture | Setting Server
              Row(children: [
                _iconCircleBtn(
                  icon: Icons.photo_library_outlined,
                  tooltip: 'Uji foto dari galeri',
                  onTap: _busy ? null : _pickGallery,
                ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
                  decoration: BoxDecoration(
                    color: AppColors.elevated,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: AppColors.border, width: 2),
                    boxShadow: const [BoxShadow(color: AppColors.cardShadow, offset: Offset(0, 2), blurRadius: 0)],
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(
                      Icons.circle,
                      size: 9,
                      color: _serverError
                          ? AppColors.danger
                          : _autoScanEnabled
                              ? AppColors.success
                              : AppColors.warning,
                    ),
                    const SizedBox(width: 7),
                    Text(
                      _autoScanEnabled ? 'Auto-Capture Aktif' : 'Auto-Capture Jeda',
                      style: AppTheme.heading(size: 12.5, color: AppColors.textDark),
                    ),
                    const SizedBox(width: 4),
                    const KawaiiSparkle(size: 13, color: AppColors.primary),
                  ]),
                ),
                const Spacer(),
                _iconCircleBtn(
                  icon: Icons.settings_rounded,
                  tooltip: 'Atur URL Server AI',
                  onTap: _showServerDialog,
                ),
              ]),
              const SizedBox(height: 10),

              // Indikator sensor Wajah & Plat (Bento asimetris kecil)
              Row(children: [
                Expanded(
                  flex: 10,
                  child: _sensorChip(
                    'Wajah',
                    _faceCovered ? 'Tertutup!' : (_faceDetected ? 'Terlihat!' : 'Mencari...'),
                    _faceDetected,
                    warn: _faceCovered,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 11,
                  child: _sensorChip(
                    'Plat',
                    _plateDetected ? (_plateCandidate ?? 'Terbaca!') : 'Mencari...',
                    _plateDetected,
                  ),
                ),
              ]),
              const SizedBox(height: 12),

              // Bingkai Kamera bergaya Kawaii Polaroid / Purikura
              Expanded(
                child: AppCard(
                  color: AppColors.elevated,
                  radius: 24,
                  padding: const EdgeInsets.all(10),
                  borderColor: hasMismatch ? AppColors.dangerBorder : AppColors.border,
                  shadowColor: hasMismatch ? AppColors.dangerBorder : AppColors.cardShadow,
                  shadowOffset: 5,
                  child: Stack(fit: StackFit.expand, children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: Stack(fit: StackFit.expand, children: [
                        CameraView(controller: _cam, error: _camError, onRetry: _ensureCameraReady),
                        if (_liveBoxes.isNotEmpty) BBoxPointer(boxes: _liveBoxes),
                        CustomPaint(
                          painter: BracketPainter(
                            color: hasMismatch
                                ? AppColors.danger
                                : bothReady
                                    ? AppColors.successBorder
                                    : AppColors.elevated.withValues(alpha: .88),
                            inset: 24,
                            len: 28,
                          ),
                        ),
                        if (_busy)
                          Container(
                            color: AppColors.cameraBg.withValues(alpha: .82),
                            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                              const CircularProgressIndicator(color: AppColors.primary),
                              const SizedBox(height: 14),
                              Text(
                                'Sebentar ya, lagi mencocokkan wajah & plat...',
                                textAlign: TextAlign.center,
                                style: AppTheme.heading(size: 15, color: Colors.white),
                              ),
                            ]),
                          ),
                      ]),
                    ),
                    const Positioned(
                      top: 10,
                      left: 10,
                      child: StickerTag('Cam Pos 01 ✦', angle: -0.05),
                    ),
                  ]),
                ),
              ),
              const SizedBox(height: 12),

              // Banner status / Peringatan Mismatch 1-2x / Error server
              if (_serverError)
                const ScannerStatusBanner(
                  phase: null,
                  isEntry: true,
                  attempt: 1,
                  maxAttempt: 3,
                  message: '',
                  serverError: true,
                )
              else if (hasMismatch)
                ScannerStatusBanner(
                  phase: ScanPhase.mismatchRetry,
                  isEntry: false,
                  attempt: _mismatchBanner!.attempt,
                  maxAttempt: _mismatchBanner!.maxAttempt,
                  title: 'Ups! Deteksi ${_mismatchBanner!.attempt}/${_mismatchBanner!.maxAttempt} Tidak Cocok',
                  message: _mismatchBanner!.message,
                  serverError: false,
                )
              else if (_faceCovered)
                AppCard(
                  color: AppColors.warningBg,
                  borderColor: AppColors.warningBorder,
                  shadowColor: AppColors.warningBorder,
                  radius: 18,
                  shadowOffset: 3,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Row(children: [
                    const Icon(Icons.volume_up_rounded, size: 20, color: AppColors.warning),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('Wajah Anda Tertutup!', style: AppTheme.heading(size: 13.5, color: AppColors.warning)),
                        Text(
                          AlarmSoundService.faceCoveredSpeech,
                          style: AppTheme.body(size: 12, color: AppColors.warning, height: 1.35),
                        ),
                      ]),
                    ),
                    const SizedBox(width: 8),
                    SquishyButton(
                      label: 'Ulangi',
                      icon: Icons.campaign_rounded,
                      variant: SquishyVariant.butter,
                      fullWidth: false,
                      compact: true,
                      onPressed: () => AlarmSoundService.instance.speakFaceCoveredWarning(force: true),
                    ),
                  ]),
                )
              else
                AppCard(
                  color: bothReady ? AppColors.successBg : AppColors.card,
                  borderColor: bothReady ? AppColors.successBorder : AppColors.border,
                  shadowColor: bothReady ? AppColors.successBorder : AppColors.cardShadow,
                  radius: 18,
                  shadowOffset: 3,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Row(children: [
                    Icon(
                      bothReady ? Icons.camera_enhance_rounded : Icons.center_focus_weak_rounded,
                      size: 18,
                      color: bothReady ? AppColors.success : AppColors.primaryDark,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _liveMessage,
                        style: AppTheme.body(
                          size: 12,
                          w: FontWeight.w600,
                          color: bothReady ? AppColors.success : AppColors.textDark,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ]),
                ),
              const SizedBox(height: 10),

              // Tombol kontrol auto-scan squishy (tanpa tombol foto manual)
              Row(children: [
                Expanded(
                  child: SquishyButton(
                    label: _autoScanEnabled ? 'Jeda Auto-Scan' : 'Lanjut Auto-Scan',
                    icon: _autoScanEnabled ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    variant: _autoScanEnabled ? SquishyVariant.secondary : SquishyVariant.primary,
                    compact: true,
                    onPressed: () => setState(() => _autoScanEnabled = !_autoScanEnabled),
                  ),
                ),
                if (_mismatchAttempt > 0) ...[
                  const SizedBox(width: 10),
                  SquishyButton(
                    label: 'Reset ($_mismatchAttempt/3)',
                    icon: Icons.refresh_rounded,
                    variant: SquishyVariant.danger,
                    fullWidth: false,
                    compact: true,
                    onPressed: _resetMismatch,
                  ),
                ],
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _iconCircleBtn({required IconData icon, required String tooltip, required VoidCallback? onTap}) {
    return SquishyTap(
      onTap: onTap,
      child: Tooltip(
        message: tooltip,
        child: Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: AppColors.elevated,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: AppColors.border, width: 2),
            boxShadow: const [BoxShadow(color: AppColors.cardShadow, offset: Offset(0, 3), blurRadius: 0)],
          ),
          child: Icon(icon, size: 20, color: onTap == null ? AppColors.textMuted : AppColors.primaryDark),
        ),
      ),
    );
  }

  Widget _sensorChip(String label, String value, bool ok, {bool warn = false}) {
    final bg = warn ? AppColors.warningBg : (ok ? AppColors.successBg : AppColors.card);
    final br = warn ? AppColors.warningBorder : (ok ? AppColors.successBorder : AppColors.border);
    final fg = warn ? AppColors.warning : (ok ? AppColors.success : AppColors.textDark);
    final ic = warn
        ? Icons.visibility_off_rounded
        : (ok ? Icons.check_circle_rounded : Icons.search_rounded);
    return AnimatedContainer(
      duration: AppTheme.bouncyDuration,
      curve: AppTheme.bouncyCurve,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: br, width: 2),
        boxShadow: [BoxShadow(color: br, offset: const Offset(0, 2), blurRadius: 0)],
      ),
      child: Row(children: [
        Icon(ic, size: 15, color: warn || ok ? fg : AppColors.primaryDark),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            '$label: $value',
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: fg),
          ),
        ),
      ]),
    );
  }
}
