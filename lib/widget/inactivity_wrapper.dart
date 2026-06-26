import 'dart:async';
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
  StreamSubscription? _configSubscription;

  // Par défaut : Activé et 60 secondes (sécurité si pas d'internet)
  int _timeoutSeconds = 60;
  bool _isEnabled = true;

  @override
  void initState() {
    super.initState();
    _listenToConfig();
    _startTimer(); // Lance le premier timer
  }

  @override
  void dispose() {
    _timer?.cancel();
    _configSubscription?.cancel();
    super.dispose();
  }

  // --- Écoute temps réel ---
  void _listenToConfig() {
    _configSubscription = FirebaseFirestore.instance
        .collection('config')
        .doc('general')
        .snapshots()
        .listen(
          (snapshot) {
            if (snapshot.exists && snapshot.data() != null) {
              final data = snapshot.data()!;

              bool configChanged = false;

              // 1. Mise à jour du Temps
              if (data.containsKey('inactivityTimeout')) {
                final newTimeout = data['inactivityTimeout'];
                if (_timeoutSeconds != newTimeout) {
                  _timeoutSeconds = newTimeout;
                  configChanged = true;
                }
              }

              // 2. Mise à jour de l'activation (Toggle)
              if (data.containsKey('isScreensaverEnabled')) {
                final newStatus = data['isScreensaverEnabled'];
                if (_isEnabled != newStatus) {
                  _isEnabled = newStatus;
                  configChanged = true;
                }
              }

              // 3. ACTION IMMÉDIATE
              if (configChanged) {
                if (mounted) setState(() {});

                if (!_isEnabled) {
                  // SI DÉSACTIVÉ : On tue le timer tout de suite !
                  _timer?.cancel();
                  print("🛑 Mode veille DÉSACTIVÉ en temps réel");
                } else {
                  // SI ACTIVÉ ou CHANGEMENT DE TEMPS : On redémarre le compte à rebours
                  _resetTimer();
                  print("✅ Mode veille ACTIVÉ pour $_timeoutSeconds sec");
                }
              }
            }
          },
          onError: (error) {
            print("❌ ERREUR PERMISSION CONFIG : $error");
            // En cas d'erreur (ex: pas internet, pas de droit),
            // on peut choisir de désactiver la veille par sécurité :
            // setState(() => _isEnabled = false);
          },
        );
  }

  void _startTimer() {
    // Toujours nettoyer l'ancien timer avant d'en créer un nouveau
    _timer?.cancel();

    // 🛑 SÉCURITÉ ABSOLUE : Si désactivé, on ne lance RIEN.
    if (!_isEnabled) return;

    _timer = Timer(Duration(seconds: _timeoutSeconds), _navigateToScreensaver);
  }

  void _resetTimer() {
    // On ne relance le timer que si la fonctionnalité est activée
    if (_isEnabled) {
      _startTimer();
    } else {
      _timer
          ?.cancel(); // Si on touche l'écran mais que c'est désactivé, on s'assure que rien ne tourne
    }
  }

  Future<void> _navigateToScreensaver() async {
    _timer?.cancel();

    // 🛑 DERNIÈRE BARRIÈRE DE SÉCURITÉ
    // Si entre temps l'option a été désactivée, on n'affiche pas l'écran
    if (!mounted || !_isEnabled) return;

    print("💤 Lancement de l'écran de veille...");

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ScreensaverScreen(
          onWakeUp: () {
            Navigator.pop(context);
          },
        ),
      ),
    );

    // Au retour (quand l'utilisateur touche l'écran), on relance le timer
    if (mounted) {
      _resetTimer();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      // À chaque interaction, on reset le timer
      onPointerDown: (_) => _resetTimer(),
      onPointerMove: (_) => _resetTimer(),
      onPointerUp: (_) => _resetTimer(),
      child: widget.child,
    );
  }
}
