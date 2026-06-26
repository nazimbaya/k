import 'dart:async'; // 👈 IMPORTANT pour StreamSubscription

import 'package:catalogue_borne/widget/custom_keyboard.dart';
import 'package:catalogue_borne/widget/product_item_card.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:catalogue_borne/screens/product_detail_screen.dart';
import 'package:catalogue_borne/screens/setup_screen.dart';
import '../models/product_model.dart';
import '../services/activation_service.dart';

class HomeScreen extends StatefulWidget {
  final String clientId;
  const HomeScreen({super.key, required this.clientId});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late String _clientId;
  final ActivationService _activationService = ActivationService();

  // 👇 GESTION PROPRE DES LISTENERS
  StreamSubscription<QuerySnapshot>? _brandLogosSubscription;
  Map<String, String> _dynamicCategoryLogos = {};

  String _pharmacyName = "Chargement...";
  Color? _overrideColor;
  String _searchQuery = "";
  final TextEditingController _searchController = TextEditingController();
  String? _selectedCategory;
  bool _showKeyboard = false;
  bool _isRefreshing = false; // 👈 POUR LE FEEDBACK VISUEL

  final Color kInnovationPink = const Color(0xFFFE63EF);

  @override
  void initState() {
    super.initState();
    _clientId = widget.clientId;
    _loadBrandingOnly();
    _listenToBrandLogos();
  }

  @override
  void dispose() {
    // 👇 ANNULE LES LISTENERS FIREBASE
    _brandLogosSubscription?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _refreshData() async {
    if (_isRefreshing) return; // Évite les doubles clics

    setState(() => _isRefreshing = true);

    final currentColor = _overrideColor ?? Theme.of(context).primaryColor;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          "Actualisation du catalogue...",
          style: GoogleFonts.montserrat(),
        ),
        backgroundColor: currentColor,
        duration: const Duration(seconds: 1),
      ),
    );

    await _loadBrandingOnly();

    // 👇 PETIT DÉLAI POUR QUE L'UTILISATEUR VOIE LE SPINNER
    await Future.delayed(const Duration(milliseconds: 500));

    if (mounted) {
      setState(() {
        _searchQuery = "";
        _searchController.clear();
        _selectedCategory = null;
        _isRefreshing = false;
      });
    }
  }

  Color _parseColor(dynamic value) {
    if (value is int) return Color(value);
    if (value is String) {
      String hex = value.replaceFirst('#', '');
      if (hex.length == 6) hex = "FF$hex";
      return Color(int.parse(hex, radix: 16));
    }
    return Theme.of(context).primaryColor;
  }

  Future<void> _loadBrandingOnly() async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('settings')
          .doc(_clientId)
          .get();
      if (doc.exists && mounted) {
        final data = doc.data() as Map<String, dynamic>;
        setState(() {
          _pharmacyName = data['name'] ?? "Ma Pharmacie";
          if (data['primaryColor'] != null) {
            _overrideColor = _parseColor(data['primaryColor']);
          }
        });
      }
    } catch (e) {
      debugPrint("❌ Erreur chargement branding: $e");
    }
  }

  void _logout() async {
    await _activationService.resetKiosk();
    if (mounted) {
      Navigator.of(
        context,
      ).pushReplacement(MaterialPageRoute(builder: (_) => const SetupScreen()));
    }
  }

  Color _lighten(Color color, [double amount = .15]) {
    final hsl = HSLColor.fromColor(color);
    final hslLight = hsl.withLightness(
      (hsl.lightness + amount).clamp(0.0, 1.0),
    );
    return hslLight.toColor();
  }

  String _capitalize(String input) {
    if (input.isEmpty) return input;
    return input[0].toUpperCase() + input.substring(1).toLowerCase();
  }

  // 👇 ÉCOUTE DYNAMIQUE DES LOGOS (avec gestion propre)
  void _listenToBrandLogos() {
    _brandLogosSubscription = FirebaseFirestore.instance
        .collection('category_branding')
        .snapshots()
        .listen(
          (snapshot) {
            final newMap = <String, String>{};
            for (var doc in snapshot.docs) {
              final data = doc.data();
              if (data['category'] != null && data['logoUrl'] != null) {
                newMap[data['category'].toString().toUpperCase()] =
                    data['logoUrl'];
              }
            }

            if (mounted) {
              setState(() {
                _dynamicCategoryLogos = newMap;
              });
            }
          },
          onError: (error) {
            debugPrint("❌ Erreur listener logos: $error");
          },
        );
  }

  @override
  Widget build(BuildContext context) {
    final primaryColor = _overrideColor ?? Theme.of(context).primaryColor;
    final lightPrimary = _lighten(primaryColor);

    // 👇 SUPPRESSION DU STREAMBUILDER ACTIVATIONS (Déjà géré dans main.dart)
    return Scaffold(
      backgroundColor: const Color(0xFFEDEDED),
      appBar: AppBar(
        toolbarHeight: 0,
        elevation: 0,
        backgroundColor: primaryColor,
      ),
      body: Column(
        children: [
          // --- HEADER ---
          Container(
            padding: const EdgeInsets.fromLTRB(25, 20, 25, 30),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [primaryColor, lightPrimary],
              ),
              borderRadius: const BorderRadius.vertical(
                bottom: Radius.circular(30),
              ),
              boxShadow: [
                BoxShadow(
                  color: primaryColor.withOpacity(0.3),
                  blurRadius: 15,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _pharmacyName.toUpperCase(),
                        style: GoogleFonts.montserrat(
                          fontWeight: FontWeight.w900,
                          fontSize: 26,
                          color: Colors.white,
                          letterSpacing: 1.0,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),

                    // 👇 BOUTON REFRESH AMÉLIORÉ
                    IconButton(
                      icon: _isRefreshing
                          ? const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 3,
                              ),
                            )
                          : const Icon(
                              Icons.refresh_rounded,
                              color: Colors.white,
                              size: 30,
                            ),
                      onPressed: _isRefreshing ? null : _refreshData,
                    ),

                    IconButton(
                      icon: const Icon(
                        Icons.power_settings_new_rounded,
                        color: Colors.white,
                        size: 30,
                      ),
                      onPressed: _logout,
                    ),
                  ],
                ),
                const SizedBox(height: 20),

                // --- BARRE DE RECHERCHE ---
                ClipRRect(
                  borderRadius: BorderRadius.circular(30),
                  child: Container(
                    height: 60,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(30),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.08),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        const SizedBox(width: 20),
                        Icon(
                          Icons.search_rounded,
                          color: primaryColor,
                          size: 28,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextField(
                            controller: _searchController,
                            readOnly: true, // Bloque le clavier Windows
                            showCursor: true, // Garde le curseur visible
                            onTap: () {
                              setState(() => _showKeyboard = true);
                            },
                            style: GoogleFonts.montserrat(
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                              color: Colors.black87,
                            ),
                            decoration: InputDecoration(
                              hintText: "Rechercher un produit...",
                              hintStyle: GoogleFonts.montserrat(
                                color: Colors.grey[400],
                                fontSize: 18,
                                fontWeight: FontWeight.w500,
                              ),
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              filled: false,
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 18,
                              ),
                            ),
                          ),
                        ),
                        if (_searchQuery.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: IconButton(
                              icon: Icon(
                                Icons.close_rounded,
                                color: Colors.grey[400],
                                size: 24,
                              ),
                              onPressed: () {
                                _searchController.clear();
                                setState(() => _searchQuery = "");
                              },
                            ),
                          )
                        else
                          const SizedBox(width: 12),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 25),

                // --- CHIPS CATÉGORIES ---
                SizedBox(
                  height: 48,
                  child: StreamBuilder<QuerySnapshot>(
                    stream: FirebaseFirestore.instance
                        .collection('products')
                        .where('ownerId', isEqualTo: _clientId)
                        .snapshots(),
                    builder: (context, snapshot) {
                      if (!snapshot.hasData) return const SizedBox();

                      final categories = <String>{};
                      for (var doc in snapshot.data!.docs) {
                        final data = doc.data() as Map<String, dynamic>;
                        if (data['isAvailable'] == true &&
                            data['category'] != null) {
                          categories.add(data['category'].toString());
                        }
                      }

                      final list = categories.toList()..sort();

                      return ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: list.length + 1,
                        separatorBuilder: (c, i) => const SizedBox(width: 12),
                        itemBuilder: (context, index) {
                          if (index == 0) {
                            return _buildCategoryChip(
                              label: "Tout",
                              isSelected: _selectedCategory == null,
                              color: primaryColor,
                              onTap: () =>
                                  setState(() => _selectedCategory = null),
                            );
                          }
                          return _buildCategoryChip(
                            label: _capitalize(list[index - 1]),
                            isSelected: _selectedCategory == list[index - 1],
                            color: primaryColor,
                            onTap: () => setState(
                              () => _selectedCategory = list[index - 1],
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),

          // --- LE RAYON ---
          Expanded(
            child: Container(
              width: double.infinity,
              color: Colors.white,
              child: StreamBuilder<QuerySnapshot>(
                stream: FirebaseFirestore.instance
                    .collection('products')
                    .where('ownerId', isEqualTo: _clientId)
                    .snapshots(),
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return Center(
                      child: CircularProgressIndicator(color: primaryColor),
                    );
                  }

                  final allDocs = snapshot.data?.docs ?? [];
                  var products = allDocs
                      .map(
                        (doc) => Product.fromMap(
                          doc.data() as Map<String, dynamic>,
                          doc.id,
                        ),
                      )
                      .toList();

                  // 👇 CORRECTION : Toujours filtrer les indispos D'ABORD
                  products = products.where((p) => p.isAvailable).toList();

                  // Puis appliquer la recherche
                  if (_searchQuery.isNotEmpty) {
                    products = products
                        .where(
                          (p) =>
                              p.name.toLowerCase().contains(_searchQuery) ||
                              p.refCode.toLowerCase().contains(_searchQuery),
                        )
                        .toList();
                  }

                  // Filtrage catégorie
                  if (_selectedCategory != null) {
                    products = products
                        .where((p) => p.category == _selectedCategory)
                        .toList();
                  }

                  // Tri (promos en premier)
                  products.sort(
                    (a, b) => (a.isPromo && !b.isPromo)
                        ? -1
                        : (!a.isPromo && b.isPromo)
                        ? 1
                        : 0,
                  );

                  if (products.isEmpty) {
                    return Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.shelves,
                            size: 80,
                            color: Colors.grey[300],
                          ),
                          const SizedBox(height: 15),
                          Text(
                            "Aucun produit trouvé",
                            style: GoogleFonts.montserrat(
                              color: Colors.grey[400],
                              fontSize: 20,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    );
                  }

                  return LayoutBuilder(
                    builder: (context, constraints) {
                      double screenWidth = constraints.maxWidth;

                      // 👇 ADAPTATIF : Basé sur la largeur réelle
                      int crossAxisCount = (screenWidth / 300).floor();
                      if (crossAxisCount < 2) crossAxisCount = 2;
                      if (crossAxisCount > 5) crossAxisCount = 5;

                      int totalProducts = products.length;
                      int remainder = totalProducts % crossAxisCount;
                      int emptySlotsNeeded = (remainder == 0)
                          ? 0
                          : crossAxisCount - remainder;
                      int totalCount = totalProducts + emptySlotsNeeded;

                      return ScrollConfiguration(
                        behavior: ScrollConfiguration.of(
                          context,
                        ).copyWith(scrollbars: false),
                        child: GridView.builder(
                          padding: const EdgeInsets.fromLTRB(0, 30, 0, 80),
                          cacheExtent: 2000,
                          physics: const BouncingScrollPhysics(),

                          // 👇 OPTIMISATIONS PERFORMANCE
                          addAutomaticKeepAlives: false,
                          addRepaintBoundaries: true,

                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: crossAxisCount,
                                childAspectRatio: 0.65,
                                mainAxisSpacing: 0,
                                crossAxisSpacing: 0,
                              ),
                          itemCount: totalCount,
                          itemBuilder: (context, index) {
                            if (index < totalProducts) {
                              return ProductItemCard(
                                product: products[index],
                                primaryColor: primaryColor,
                                width: screenWidth / crossAxisCount,
                              );
                            } else {
                              return _buildEmptyShelfItem();
                            }
                          },
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ),

          // 👇 LE CLAVIER CUSTOM
          if (_showKeyboard)
            CustomKeyboard(
              controller: _searchController,
              primaryColor: primaryColor,
              onChange: (text) {
                setState(() {
                  _searchQuery = text.toLowerCase().trim();
                });
              },
              onClose: () {
                setState(() {
                  _showKeyboard = false;
                  FocusScope.of(context).unfocus();
                });
              },
            ),
        ],
      ),
    );
  }

  Widget _buildEmptyShelfItem() {
    const double shelfHeight = 35.0;

    return Container(
      color: Colors.transparent,
      child: Stack(
        alignment: Alignment.bottomCenter,
        children: [
          Positioned(
            bottom: 0,
            left: -1,
            right: -1,
            height: shelfHeight,
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [Colors.grey[300]!, Colors.grey[400]!],
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.05),
                    blurRadius: 4,
                    offset: const Offset(0, -2),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryChip({
    required String label,
    required bool isSelected,
    required Color color,
    required VoidCallback onTap,
  }) {
    final String lookupKey = label.toUpperCase();
    final String? logoUrl = _dynamicCategoryLogos[lookupKey];

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: logoUrl != null
            ? const EdgeInsets.all(8)
            : const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: isSelected
              ? Colors.white
              : (logoUrl != null
                    ? Colors.white.withOpacity(0.9)
                    : Colors.white.withOpacity(0.25)),
          borderRadius: BorderRadius.circular(30),
          border: isSelected
              ? Border.all(color: color, width: 2)
              : Border.all(color: Colors.white.withOpacity(0.6), width: 1.5),
          boxShadow: isSelected
              ? [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.1),
                    blurRadius: 8,
                    offset: const Offset(0, 4),
                  ),
                ]
              : null,
        ),
        child: logoUrl != null
            ? SizedBox(
                // 👇 TAILLE ADAPTATIVE (8% de la largeur de l'écran)
                width: MediaQuery.of(context).size.width * 0.08,
                height: 40,
                child: CachedNetworkImage(
                  imageUrl: logoUrl,
                  fit: BoxFit.contain,
                  placeholder: (c, u) => Center(
                    child: SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: color,
                      ),
                    ),
                  ),
                  errorWidget: (c, u, e) =>
                      const Icon(Icons.broken_image, color: Colors.grey),
                ),
              )
            : Text(
                label,
                style: GoogleFonts.montserrat(
                  color: isSelected ? color : Colors.white,
                  fontWeight: isSelected ? FontWeight.w900 : FontWeight.w700,
                  fontSize: 16,
                  letterSpacing: 0.5,
                ),
              ),
      ),
    );
  }
}
