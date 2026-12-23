import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';

/// État consolidé de connectivité : Internet borne + service KapsulSync + SQL XpertPharm.
enum PosConnectionStatus {
  online,
  posOffline,
  networkOffline,
}

class ServiceHealthSnapshot {
  final PosConnectionStatus status;
  final bool isFromCache;
  final bool sqlHealthy;
  final String serviceStatus;
  final DateTime? lastSyncPing;
  final String? serviceVersion;

  const ServiceHealthSnapshot({
    required this.status,
    required this.isFromCache,
    required this.sqlHealthy,
    required this.serviceStatus,
    this.lastSyncPing,
    this.serviceVersion,
  });

  /// Seules les bornes avec Internet actif ET service SQL local sain peuvent envoyer des commandes.
  bool get canAcceptOrders => status == PosConnectionStatus.online;

  String get label {
    switch (status) {
      case PosConnectionStatus.online:
        return 'Caisse connectée';
      case PosConnectionStatus.posOffline:
        return 'Caisse locale hors ligne (mode consultation)';
      case PosConnectionStatus.networkOffline:
        return 'Borne hors ligne (aucun réseau)';
    }
  }

  static const Duration maxHeartbeatAge = Duration(minutes: 4);

  factory ServiceHealthSnapshot.fromDocument(
    DocumentSnapshot<Map<String, dynamic>>? doc, {
    required bool isFromCache,
    DateTime? now,
  }) {
    final current = now ?? DateTime.now();
    if (isFromCache) {
      return const ServiceHealthSnapshot(
        status: PosConnectionStatus.networkOffline,
        isFromCache: true,
        sqlHealthy: false,
        serviceStatus: 'unknown',
      );
    }

    final data = doc?.data();
    if (data == null) {
      return const ServiceHealthSnapshot(
        status: PosConnectionStatus.posOffline,
        isFromCache: false,
        sqlHealthy: false,
        serviceStatus: 'unknown',
      );
    }

    final rawStatus = (data['service_status'] ?? 'offline').toString().toLowerCase();
    final bool sqlHealthy = data['sql_healthy'] is bool ? (data['sql_healthy'] as bool) : true;
    final dynamic rawPing = data['last_sync_ping'];
    final DateTime? pingDate = rawPing is Timestamp ? rawPing.toDate() : null;
    final String? version = data['service_version']?.toString();

    final bool pingFresh = pingDate != null && current.difference(pingDate).abs() <= maxHeartbeatAge;
    final bool isOnline = rawStatus == 'online' && sqlHealthy && pingFresh;

    return ServiceHealthSnapshot(
      status: isOnline ? PosConnectionStatus.online : PosConnectionStatus.posOffline,
      isFromCache: false,
      sqlHealthy: sqlHealthy,
      serviceStatus: rawStatus,
      lastSyncPing: pingDate,
      serviceVersion: version,
    );
  }
}

/// Observe `settings/{ownerId}` et réévalue périodiquement la fraîcheur du heartbeat.
class ServiceHealthService {
  Stream<ServiceHealthSnapshot> watchHealth(String ownerId) {
    final controller = StreamController<ServiceHealthSnapshot>.broadcast();
    DocumentSnapshot<Map<String, dynamic>>? lastDoc;
    bool lastFromCache = false;
    StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? sub;
    Timer? freshnessTimer;

    void emitCurrent() {
      if (controller.isClosed) return;
      controller.add(
        ServiceHealthSnapshot.fromDocument(lastDoc, isFromCache: lastFromCache),
      );
    }

    controller.onListen = () {
      sub = FirebaseFirestore.instance
          .collection('settings')
          .doc(ownerId)
          .snapshots(includeMetadataChanges: true)
          .listen(
            (snapshot) {
              lastDoc = snapshot;
              lastFromCache = snapshot.metadata.isFromCache;
              emitCurrent();
            },
            onError: (_) {
              lastFromCache = true;
              emitCurrent();
            },
          );

      freshnessTimer = Timer.periodic(const Duration(seconds: 30), (_) => emitCurrent());
    };

    controller.onCancel = () async {
      freshnessTimer?.cancel();
      await sub?.cancel();
      await controller.close();
    };

    return controller.stream;
  }
}
