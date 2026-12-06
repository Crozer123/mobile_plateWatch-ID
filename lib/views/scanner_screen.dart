import 'package:flutter/material.dart';
import 'camera_screen.dart';

/// Tab "Scanner". Memakai Navigator sendiri supaya halaman hasil
/// (Masuk/Keluar, Konfirmasi Petugas, Alarm) tampil DI DALAM tab,
/// dengan navigasi bawah tetap terlihat.
class ScannerScreen extends StatefulWidget {
  final GlobalKey<NavigatorState>? navigatorKey;
  const ScannerScreen({super.key, this.navigatorKey});
  @override
  State<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<ScannerScreen> {
  late final GlobalKey<NavigatorState> _navKey =
      widget.navigatorKey ?? GlobalKey<NavigatorState>();

  @override
  Widget build(BuildContext context) {
    return NavigatorPopHandler(
      onPopWithResult: (_) => _navKey.currentState?.maybePop(),
      child: Navigator(
        key: _navKey,
        onGenerateRoute: (_) => MaterialPageRoute(builder: (_) => const CameraScreen()),
      ),
    );
  }
}
