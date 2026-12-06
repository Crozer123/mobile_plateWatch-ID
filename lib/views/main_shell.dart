import 'package:flutter/material.dart';
import '../services/parking_store.dart';
import '../widgets/app_bottom_nav.dart';
import 'active_parking_screen.dart';
import 'history_screen.dart';
import 'scanner_screen.dart';

class MainShell extends StatefulWidget {
  const MainShell({super.key});
  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  final _scannerNavKey = GlobalKey<NavigatorState>();
  int _index = 0;

  void _onTabChanged(int i) {
    if (i == 0 && _index == 0) {
      _scannerNavKey.currentState?.popUntil((route) => route.isFirst);
      return;
    }
    setState(() => _index = i);
    ParkingStore.instance.setScannerTabActive(i == 0);
    if (i == 1 || i == 2) {
      ParkingStore.instance.initFromLocalDb();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: IndexedStack(index: _index, children: [
          ScannerScreen(navigatorKey: _scannerNavKey),
          const ActiveParkingScreen(),
          const HistoryScreen(),
        ]),
        bottomNavigationBar: ListenableBuilder(
          listenable: ParkingStore.instance,
          builder: (_, _) => AppBottomNav(
            index: _index,
            onTap: _onTabChanged,
            activeCount: ParkingStore.instance.sedangDiDalam,
          ),
        ),
      );
}
