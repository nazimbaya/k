import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../models/product_model.dart';

/// Service catalogue unique pour toute la session borne.
///
/// Remplace les multiples `StreamBuilder` recréés dans `build()` (HomeScreen,
/// GuideConseilScreen, ProductDetailScreen, CartScreen) par **un seul** listener
/// Firestore persistant par `ownerId` -> divise les lectures Firestore par 10x-50x.
class CatalogService extends ChangeNotifier {
  static final CatalogService _instance = CatalogService._internal();
  factory CatalogService() => _instance;
  CatalogService._internal();

  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _subscription;
  String? _boundOwnerId;

  List<Product> _products = const [];
  List<String> _availableCategories = const [];
  bool _isLoading = false;
  Object? _lastError;

  List<Product> get products => _products;
  List<String> get availableCategories => _availableCategories;
  bool get isLoading => _isLoading;
  Object? get lastError => _lastError;
  String? get boundOwnerId => _boundOwnerId;

  /// Attache l'unique flux produits pour [ownerId] (sans ré-abonnement inutile).
  void bindOwner(String ownerId) {
    if (ownerId.isEmpty) return;
    if (_boundOwnerId == ownerId && _subscription != null) return;

    _subscription?.cancel();
    _boundOwnerId = ownerId;
    _isLoading = true;
    _lastError = null;
    notifyListeners();

    _subscription = FirebaseFirestore.instance
        .collection('products')
        .where('ownerId', isEqualTo: ownerId)
        .snapshots()
        .listen(
          (snapshot) {
            final parsed = <Product>[];
            final categories = <String>{};

            for (final doc in snapshot.docs) {
              final product = Product.fromMap(doc.data(), doc.id);
              parsed.add(product);
              if (product.isAvailable && product.category.isNotEmpty) {
                categories.add(product.category);
              }
            }

            final sortedCats = categories.toList()..sort();
            _products = List<Product>.unmodifiable(parsed);
            _availableCategories = List<String>.unmodifiable(sortedCats);
            _isLoading = false;
            _lastError = null;
            notifyListeners();
          },
          onError: (Object error) {
            debugPrint('[CATALOG] Erreur flux produits : $error');
            _lastError = error;
            _isLoading = false;
            notifyListeners();
          },
        );
  }

  /// Filtre localement le catalogue (aucune lecture Firestore supplémentaire).
  List<Product> filtered({String searchQuery = '', String? selectedCategory}) {
    final query = searchQuery.trim().toLowerCase();
    Iterable<Product> list = _products;

    if (query.isNotEmpty) {
      list = list.where(
        (p) =>
            p.name.toLowerCase().contains(query) ||
            p.refCode.toLowerCase().contains(query),
      );
    } else {
      list = list.where((p) => p.isAvailable);
    }

    if (selectedCategory != null) {
      list = list.where((p) => p.category == selectedCategory);
    }

    final result = list.toList();
    result.sort((a, b) {
      if (a.isAvailable != b.isAvailable) {
        return a.isAvailable ? -1 : 1;
      }
      if (a.isPromo != b.isPromo) {
        return a.isPromo ? -1 : 1;
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return result;
  }

  /// Produits de la même catégorie (cross-selling / suggestions) sans requête réseau.
  List<Product> byCategory(
    String category, {
    Set<String> excludeIds = const {},
    int limit = 8,
    bool onlyAvailable = false,
  }) {
    final matches = _products.where((p) {
      if (p.category != category) return false;
      if (excludeIds.contains(p.id)) return false;
      if (onlyAvailable && !p.isAvailable) return false;
      return true;
    });
    return matches.take(limit).toList();
  }

  /// Recommandations pour le Guide de Choix (filtrage mémoire instantané).
  List<Product> recommendationsFor(List<String> keywords, {int limit = 4}) {
    final available = _products.where((p) => p.isAvailable).toList();
    if (available.isEmpty) return const [];

    final matched = available.where((p) {
      final text = '${p.name} ${p.description}'.toLowerCase();
      return keywords.any((kw) => text.contains(kw));
    }).take(limit).toList();

    return matched.isNotEmpty ? matched : available.take(limit).toList();
  }

  /// Libère le listener lors de la dissociation de la borne.
  void clear() {
    _subscription?.cancel();
    _subscription = null;
    _boundOwnerId = null;
    _products = const [];
    _availableCategories = const [];
    _isLoading = false;
    _lastError = null;
    notifyListeners();
  }
}
