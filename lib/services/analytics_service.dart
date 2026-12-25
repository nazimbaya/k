import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../models/product_model.dart';

/// Télémétrie agrégée par jour (`analytics_daily/{ownerId}_{YYYY-MM-DD}`).
///
/// Enregistre à très faible coût Firestore (`FieldValue.increment(1)`) :
/// - consultations produits & produits en rupture consultés (alerte réassort)
/// - recherches sans résultat (demandes manquées -> aide à la commande grossiste)
/// - impressions publicitaires écran de veille (DOOH)
class AnalyticsService {
  static final AnalyticsService _instance = AnalyticsService._internal();
  factory AnalyticsService() => _instance;
  AnalyticsService._internal();

  Timer? _missedSearchDebounce;
  String _lastLoggedMissedQuery = '';

  static String formatDay(DateTime date) {
    final y = date.year.toString().padLeft(4, '0');
    final m = date.month.toString().padLeft(2, '0');
    final d = date.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  static String dayDocId(String ownerId, {DateTime? now}) {
    final date = (now ?? DateTime.now()).toUtc();
    return '${ownerId.trim()}_${formatDay(date)}';
  }

  /// Nettoie une clé de map Firestore (évite '.', '/', '~', '*', '[', ']').
  static String sanitizeMapKey(String raw, {int maxLength = 40}) {
    var clean = raw
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[./~*\[\]\?\s]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    if (clean.length > maxLength) {
      clean = clean.substring(0, maxLength);
    }
    return clean.isEmpty ? 'unknown' : clean;
  }

  Future<void> trackProductView(String ownerId, Product product) async {
    if (ownerId.isEmpty) return;
    try {
      final now = DateTime.now().toUtc();
      final docId = dayDocId(ownerId, now: now);
      final key = sanitizeMapKey(product.name);
      final updates = <String, dynamic>{
        'ownerId': ownerId,
        'date': formatDay(now),
        'updatedAt': FieldValue.serverTimestamp(),
        'productViews': FieldValue.increment(1),
        'topProducts': {key: FieldValue.increment(1)},
      };
      if (!product.isAvailable) {
        updates['outOfStockClicks'] = FieldValue.increment(1);
        updates['outOfStockProducts'] = {key: FieldValue.increment(1)};
      }
      await FirebaseFirestore.instance
          .collection('analytics_daily')
          .doc(docId)
          .set(updates, SetOptions(merge: true));
    } catch (e) {
      debugPrint('[ANALYTICS] trackProductView ignoré : $e');
    }
  }

  /// Enregistre une recherche sans résultat après un debounce de 1,5 s (>= 3 caractères).
  void scheduleMissedSearch(String ownerId, String query) {
    final normalized = query.trim().toLowerCase();
    _missedSearchDebounce?.cancel();
    if (ownerId.isEmpty || normalized.length < 3 || normalized == _lastLoggedMissedQuery) {
      return;
    }
    _missedSearchDebounce = Timer(const Duration(milliseconds: 1500), () async {
      _lastLoggedMissedQuery = normalized;
      try {
        final now = DateTime.now().toUtc();
        final docId = dayDocId(ownerId, now: now);
        final key = sanitizeMapKey(normalized);
        await FirebaseFirestore.instance
            .collection('analytics_daily')
            .doc(docId)
            .set({
              'ownerId': ownerId,
              'date': formatDay(now),
              'updatedAt': FieldValue.serverTimestamp(),
              'missedSearches': FieldValue.increment(1),
              'missedQueries': {key: FieldValue.increment(1)},
            }, SetOptions(merge: true));
      } catch (e) {
        debugPrint('[ANALYTICS] scheduleMissedSearch ignoré : $e');
      }
    });
  }

  Future<void> trackAdImpression(String ownerId, String adId) async {
    if (ownerId.isEmpty || adId.isEmpty) return;
    try {
      final now = DateTime.now().toUtc();
      final docId = dayDocId(ownerId, now: now);
      final key = sanitizeMapKey(adId);
      await FirebaseFirestore.instance
          .collection('analytics_daily')
          .doc(docId)
          .set({
            'ownerId': ownerId,
            'date': formatDay(now),
            'updatedAt': FieldValue.serverTimestamp(),
            'adImpressions': FieldValue.increment(1),
            'adViews': {key: FieldValue.increment(1)},
          }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('[ANALYTICS] trackAdImpression ignoré : $e');
    }
  }
}
