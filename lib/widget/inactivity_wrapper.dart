import 'dart:async';
import 'package:catalogue_borne/services/panier_service.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../screens/screensaver_screen.dart';

class InactivityWrapper extends StatefulWidget {
  final Widget child;

  const InactivityWrapper({super.key, required this.child});

  @override
  State<InactivityWrapper> createState() => _InactivityWrapperState();
}

class _InactivityWrapperState extends State<InactivityWrapper> {
  Timer? _timer;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _configSubscription;

  int _timeoutSeconds = 60;
  bool _isEnabled = true;
  bool _isScreensaverVisible = false;

  @override
  void initState() {
    super.initState();
    _listenToConfig();
    _startTimer();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _configSubscription?.cancel();
    super.dispose();
  }

  void _listenToConfig() {
    _configSubscription = FirebaseFirestore.instance
        .collection('config')
        .doc('general')
        .snapshots()
        .listen(
          (snapshot) {
            if (!snapshot.exists || snapshot.data() == null) return;
            final data = snapshot.data()!;
            bool configChanged = false;

            final rawTimeout = data['inactivityTimeout'];
            if (rawTimeout is num) {
              final newTimeout = rawTimeout.toInt().clamp(10, 3600);
              if (_timeoutSeconds != newTimeout) {
                _timeoutSeconds = newTimeout;
                configChanged = true;
              }
            }

            final rawEnabled = data['isScreensaverEnabled'];
            if (rawEnabled is bool && _isEnabled != rawEnabled) {
              _isEnabled = rawEnabled;
              configChanged = true;
            }

            if (configChanged) {
              if (!_isEnabled) {
                _timer?.cancel();
              } else if (!_isScreensaverVisible) {
                _resetTimer();
              }
            }
          },
          onError: (Object error) {
            debugPrint('[INACTIVITY] Erreur lecture config veille : $error');
          },
        );
  }

  void _startTimer() {
    _timer?.cancel();
    if (!_isEnabled || _isScreensaverVisible) return;
    _timer = Timer(Duration(seconds: _timeoutSeconds), _navigateToScreensaver);
  }

  void _resetTimer() {
    if (_isEnabled && !_isScreensaverVisible) {
      _startTimer();
    } else {
      _timer?.cancel();
    }
  }

  Future<void> _navigateToScreensaver() async {
    _timer?.cancel();
    if (!mounted || !_isEnabled || _isScreensaverVisible) return;

    _isScreensaverVisible = true;

    // 1. Vide le panier ET réinitialise toute la pile d'écrans (panier, fiche produit, ticket patient précédent)
    CartService().clearCart();
    final navigator = Navigator.of(context);
    navigator.popUntil((route) => route.isFirst);

    try {
      await navigator.push(
        MaterialPageRoute(
          builder: (screenCtx) => ScreensaverScreen(
            onWakeUp: () => Navigator.of(screenCtx).pop(),
          ),
        ),
      );
    } finally {
      _isScreensaverVisible = false;
      if (mounted) {
        _resetTimer();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetTimer(),
      onPointerMove: (_) => _resetTimer(),
      onPointerUp: (_) => _resetTimer(),
      child: widget.child,
    );
  }
}
