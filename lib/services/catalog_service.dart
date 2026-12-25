import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/product_model.dart';

/// Service catalogue unique hybride **CDN Snapshot + Delta temps réel**.
///
/// 1. Écoute `settings/{ownerId}` (1 seul document) pour obtenir `catalogSnapshotUrl`.
/// 2. Télécharge le snapshot JSON compressé depuis Firebase Storage CDN en 1 requête HTTP
///    (0 lecture Firestore sur la collection `products`) + mise en cache locale `SharedPreferences`.
/// 3. Complète avec un listener Firestore **delta uniquement** (`last_updated > generatedAt`)
///    pour les mises à jour de stocks/prix en temps réel.
/// 4. Si aucun snapshot n'est encore publié pour l'officine, bascule automatiquement sur le flux
///    `products` complet (zéro régression pour les pharmacies existantes).
class CatalogService extends ChangeNotifier {
  static final CatalogService _instance = CatalogService._internal();
  factory CatalogService() => _instance;
  CatalogService._internal();

  static const String _cachePrefix = 'apotech_catalog_snapshot_v2_';

  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _settingsSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _productsSub;
  String? _boundOwnerId;
  String? _loadedSnapshotVersion;

  final Map<String, Product> _productsById = <String, Product>{};
  List<Product> _products = const [];
  List<String> _availableCategories = const [];
  bool _isLoading = false;
  bool _usingCdnSnapshot = false;
  Object? _lastError;

  List<Product> get products => _products;
  List<String> get availableCategories => _availableCategories;
  bool get isLoading => _isLoading;
  bool get usingCdnSnapshot => _usingCdnSnapshot;
  Object? get lastError => _lastError;
  String? get boundOwnerId => _boundOwnerId;

  /// Parse un snapshot JSON (CDN ou cache local) en liste de [Product].
  static List<Product> parseSnapshotJson(String rawJson) {
    final dynamic decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) return const [];
    final dynamic rawList = decoded['products'];
    if (rawList is! List) return const [];

    final parsed = <Product>[];
    for (final entry in rawList) {
      if (entry is! Map) continue;
      final map = Map<String, dynamic>.from(entry);
      final id = (map['id'] ?? '').toString().trim();
      if (id.isEmpty) continue;
      parsed.add(Product.fromMap(map, id));
    }
    return parsed;
  }

  /// Attache l'unique flux catalogue pour [ownerId] (sans ré-abonnement inutile).
  void bindOwner(String ownerId) {
    if (ownerId.isEmpty) return;
    if (_boundOwnerId == ownerId && (_settingsSub != null || _productsSub != null)) {
      return;
    }

    _settingsSub?.cancel();
    _productsSub?.cancel();
    _boundOwnerId = ownerId;
    _loadedSnapshotVersion = null;
    _usingCdnSnapshot = false;
    _productsById.clear();
    _isLoading = true;
    _lastError = null;
    notifyListeners();

    // 1. Hydratation instantanée depuis le cache local si disponible
    _hydrateFromLocalCache(ownerId);

    // 2. Surveillance de settings/{ownerId} pour détecter le snapshot CDN Storage
    _settingsSub = FirebaseFirestore.instance
        .collection('settings')
        .doc(ownerId)
        .snapshots()
        .listen(
          (snap) {
            final data = snap.data() ?? const <String, dynamic>{};
            final snapshotUrl = (data['catalogSnapshotUrl'] ?? '').toString().trim();
            final snapshotVersion = (data['catalogSnapshotVersion'] ?? '').toString().trim();
            final generatedAtStr = (data['catalogSnapshotGeneratedAt'] ?? '').toString().trim();

            if (snapshotUrl.isNotEmpty) {
              if (_loadedSnapshotVersion != snapshotVersion || !_usingCdnSnapshot) {
                _loadCdnSnapshotAndBindDelta(
                  ownerId: ownerId,
                  snapshotUrl: snapshotUrl,
                  snapshotVersion: snapshotVersion,
                  generatedAtIso: generatedAtStr,
                );
              }
            } else if (_productsSub == null) {
              // Aucun snapshot CDN publié -> fallback transparent vers le flux complet
              _bindFullFirestoreStream(ownerId);
            }
          },
          onError: (Object error) {
            debugPrint('[CATALOG] Erreur lecture settings snapshot : $error');
            if (_productsSub == null) {
              _bindFullFirestoreStream(ownerId);
            }
          },
        );
  }

  Future<void> _hydrateFromLocalCache(String ownerId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cached = prefs.getString('$_cachePrefix$ownerId');
      if (cached == null || cached.isEmpty || _boundOwnerId != ownerId) return;
      final parsed = parseSnapshotJson(cached);
      if (parsed.isEmpty || _productsById.isNotEmpty) return;
      for (final p in parsed) {
        _productsById[p.id] = p;
      }
      _rebuildPublicLists();
    } catch (e) {
      debugPrint('[CATALOG] Cache local ignoré : $e');
    }
  }

  Future<void> _loadCdnSnapshotAndBindDelta({
    required String ownerId,
    required String snapshotUrl,
    required String snapshotVersion,
    required String generatedAtIso,
  }) async {
    try {
      final response = await http
          .get(Uri.parse(snapshotUrl))
          .timeout(const Duration(seconds: 15));
      if (_boundOwnerId != ownerId) return;

      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode}');
      }

      final parsed = parseSnapshotJson(response.body);
      _productsById
        ..clear()
        ..addEntries(parsed.map((p) => MapEntry(p.id, p)));
      _loadedSnapshotVersion = snapshotVersion;
      _usingCdnSnapshot = true;
      _isLoading = false;
      _lastError = null;
      _rebuildPublicLists();

      // Mise en cache locale asynchrone
      SharedPreferences.getInstance().then((prefs) {
        prefs.setString('$_cachePrefix$ownerId', response.body);
      }).catchError((_) {});

      // Attache le listener Firestore DELTA uniquement (postérieur au snapshot)
      final DateTime? parsedDate = DateTime.tryParse(generatedAtIso);
      final Timestamp sinceTs = Timestamp.fromDate(
        (parsedDate ?? DateTime.now().toUtc()).subtract(const Duration(minutes: 2)),
      );
      _bindDeltaFirestoreStream(ownerId, sinceTs);
    } catch (e) {
      debugPrint('[CATALOG] Echec chargement snapshot CDN ($e) -> fallback Firestore complet.');
      if (_boundOwnerId == ownerId && _productsSub == null) {
        _bindFullFirestoreStream(ownerId);
      }
    }
  }

  void _bindDeltaFirestoreStream(String ownerId, Timestamp sinceTs) {
    _productsSub?.cancel();
    _productsSub = FirebaseFirestore.instance
        .collection('products')
        .where('ownerId', isEqualTo: ownerId)
        .where('last_updated', isGreaterThan: sinceTs)
        .snapshots()
        .listen(
          (snapshot) {
            if (_boundOwnerId != ownerId) return;
            bool changed = false;
            for (final change in snapshot.docChanges) {
              if (change.type == DocumentChangeType.removed) {
                changed = _productsById.remove(change.doc.id) != null || changed;
              } else {
                final data = change.doc.data();
                if (data != null) {
                  _productsById[change.doc.id] = Product.fromMap(data, change.doc.id);
                  changed = true;
                }
              }
            }
            if (changed) {
              _rebuildPublicLists();
            }
          },
          onError: (Object error) {
            debugPrint('[CATALOG] Erreur flux delta produits : $error');
          },
        );
  }

  void _bindFullFirestoreStream(String ownerId) {
    _productsSub?.cancel();
    _usingCdnSnapshot = false;
    _productsSub = FirebaseFirestore.instance
        .collection('products')
        .where('ownerId', isEqualTo: ownerId)
        .snapshots()
        .listen(
          (snapshot) {
            if (_boundOwnerId != ownerId) return;
            _productsById.clear();
            for (final doc in snapshot.docs) {
              _productsById[doc.id] = Product.fromMap(doc.data(), doc.id);
            }
            _isLoading = false;
            _lastError = null;
            _rebuildPublicLists();
          },
          onError: (Object error) {
            debugPrint('[CATALOG] Erreur flux produits : $error');
            _lastError = error;
            _isLoading = false;
            notifyListeners();
          },
        );
  }

  void _rebuildPublicLists() {
    final parsed = _productsById.values.toList();
    final categories = <String>{};
    for (final product in parsed) {
      if (product.isAvailable && product.category.isNotEmpty) {
        categories.add(product.category);
      }
    }
    final sortedCats = categories.toList()..sort();
    _products = List<Product>.unmodifiable(parsed);
    _availableCategories = List<String>.unmodifiable(sortedCats);
    _isLoading = false;
    notifyListeners();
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

  /// Moteur de routines / ventes additionnelles parapharmacie (100 % mémoire, 0 lecture Firestore).
  static List<Product> computeRoutineSuggestions({
    required Iterable<Product> catalog,
    required Iterable<Product> seedProducts,
    int limit = 4,
  }) {
    final seedList = seedProducts.toList();
    if (seedList.isEmpty) return const [];

    final excludeIds = seedList.map((p) => p.id).toSet();
    final seedCategories = seedList.map((p) => p.category).toSet();
    final seedText = seedList
        .map((p) => '${p.name} ${p.description} ${p.category}'.toLowerCase())
        .join(' ');

    // Règles métier routines parapharmacie (déclencheur -> mots-clés complémentaires)
    const routineRules = <List<String>, List<String>>{
      ['solaire', 'spf', 'ecran', 'soleil']: ['apres', 'hydrat', 'lait', 'brume', 'baume', 'apais'],
      ['nettoy', 'gel', 'mouss', 'micell', 'savon']: ['creme', 'hydrat', 'serum', 'spf', 'ecran', 'lotion'],
      ['creme', 'serum', 'hydrat']: ['nettoy', 'gel', 'micell', 'spf', 'ecran', 'contour'],
      ['shamp', 'cheveu', 'chute']: ['masque', 'apres', 'serum', 'lotion', 'fortif', 'vitam'],
      ['bebe', 'bébé', 'bain', 'lavant']: ['change', 'creme', 'lingette', 'lait', 'coton', 'serum'],
      ['vitam', 'magnes', 'fer', 'zinc', 'tonus']: ['vitam', 'immunit', 'omega', 'magnes', 'sommeil', 'energie'],
    };

    final targetKeywords = <String>{};
    routineRules.forEach((triggers, complements) {
      if (triggers.any((t) => seedText.contains(t))) {
        targetKeywords.addAll(complements);
      }
    });

    final candidates = catalog
        .where((p) => p.isAvailable && !excludeIds.contains(p.id))
        .toList();
    if (candidates.isEmpty) return const [];

    int scoreOf(Product p) {
      int score = 0;
      final txt = '${p.name} ${p.description}'.toLowerCase();
      for (final kw in targetKeywords) {
        if (txt.contains(kw)) score += 10;
      }
      if (seedCategories.contains(p.category)) score += 4;
      if (p.isPromo) score += 3;
      return score;
    }

    candidates.sort((a, b) {
      final diff = scoreOf(b).compareTo(scoreOf(a));
      if (diff != 0) return diff;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return candidates.take(limit).toList();
  }

  List<Product> routineSuggestionsFor(Product product, {int limit = 4}) {
    return computeRoutineSuggestions(
      catalog: _products,
      seedProducts: [product],
      limit: limit,
    );
  }

  List<Product> cartRoutineSuggestions(Iterable<Product> cartProducts, {int limit = 4}) {
    return computeRoutineSuggestions(
      catalog: _products,
      seedProducts: cartProducts,
      limit: limit,
    );
  }

  /// Force un rechargement complet du catalogue (CDN Snapshot ou Firestore) pour le support terrain.
  void forceRefresh() {
    final ownerId = _boundOwnerId;
    if (ownerId == null || ownerId.isEmpty) return;
    _settingsSub?.cancel();
    _settingsSub = null;
    _productsSub?.cancel();
    _productsSub = null;
    _loadedSnapshotVersion = null;
    _usingCdnSnapshot = false;
    _boundOwnerId = null;
    bindOwner(ownerId);
  }

  /// Libère les listeners lors de la dissociation de la borne.
  void clear() {
    _settingsSub?.cancel();
    _settingsSub = null;
    _productsSub?.cancel();
    _productsSub = null;
    _boundOwnerId = null;
    _loadedSnapshotVersion = null;
    _usingCdnSnapshot = false;
    _productsById.clear();
    _products = const [];
    _availableCategories = const [];
    _isLoading = false;
    _lastError = null;
    notifyListeners();
  }
}
