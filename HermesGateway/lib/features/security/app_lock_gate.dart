import 'package:flutter/material.dart';

import '../../core/security/biometric_gate.dart';
import '../../core/storage/app_lock_settings.dart';

class AppLockGate extends StatefulWidget {
  final Widget child;
  const AppLockGate({super.key, required this.child});

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate>
    with WidgetsBindingObserver {
  bool _checking = true;
  bool _locked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _init() async {
    final enabled = await AppLockSettings().enabled();
    final can = enabled && await BiometricGate.canUse();
    if (!mounted) return;
    setState(() {
      _locked = can;
      _checking = false;
    });
    if (_locked) _unlock();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _locked) _unlock();
  }

  Future<void> _unlock() async {
    final ok = await BiometricGate.authorize('Hermes Gateway kilidini aç');
    if (!mounted) return;
    if (ok) setState(() => _locked = false);
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_locked) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.lock_outline, size: 48),
              const SizedBox(height: 12),
              const Text('Hermes Gateway kilitli'),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _unlock,
                icon: const Icon(Icons.fingerprint),
                label: const Text('Kilidi aç'),
              ),
            ],
          ),
        ),
      );
    }
    return widget.child;
  }
}
