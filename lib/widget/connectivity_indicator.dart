import 'dart:async';
import 'package:catalogue_borne/services/service_health_service.dart';
import 'package:flutter/material.dart';

/// Indicateur temps réel de santé : Borne <-> Firestore <-> KapsulService <-> SQL XpertPharm.
class ConnectivityIndicator extends StatefulWidget {
  final String clientId;
  final Color primaryColor;

  const ConnectivityIndicator({
    super.key,
    required this.clientId,
    required this.primaryColor,
  });

  @override
  State<ConnectivityIndicator> createState() => _ConnectivityIndicatorState();
}

class _ConnectivityIndicatorState extends State<ConnectivityIndicator> {
  final ServiceHealthService _healthService = ServiceHealthService();
  StreamSubscription<ServiceHealthSnapshot>? _subscription;
  ServiceHealthSnapshot _health = const ServiceHealthSnapshot(
    status: PosConnectionStatus.posOffline,
    isFromCache: false,
    sqlHealthy: false,
    serviceStatus: 'unknown',
  );

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(covariant ConnectivityIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clientId != widget.clientId) {
      _subscription?.cancel();
      _subscribe();
    }
  }

  void _subscribe() {
    _subscription = _healthService.watchHealth(widget.clientId).listen((snap) {
      if (mounted) {
        setState(() => _health = snap);
      }
    });
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Color statusColor;
    switch (_health.status) {
      case PosConnectionStatus.online:
        statusColor = Colors.greenAccent.shade400;
        break;
      case PosConnectionStatus.posOffline:
        statusColor = Colors.orangeAccent.shade400;
        break;
      case PosConnectionStatus.networkOffline:
        statusColor = Colors.redAccent.shade200;
        break;
    }

    return Tooltip(
      message: _health.label,
      child: Container(
        width: 22,
        height: 22,
        margin: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: statusColor,
          boxShadow: [
            BoxShadow(
              color: statusColor.withOpacity(0.6),
              blurRadius: 10,
              spreadRadius: 2,
            ),
          ],
          border: Border.all(color: Colors.white, width: 2),
        ),
      ),
    );
  }
}
