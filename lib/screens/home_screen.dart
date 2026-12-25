import 'dart:async';
import 'package:catalogue_borne/screens/panier_screen.dart';
import 'package:catalogue_borne/screens/guide_conseil_screen.dart';
import 'package:catalogue_borne/services/analytics_service.dart';
import 'package:catalogue_borne/services/catalog_service.dart';
import 'package:catalogue_borne/services/panier_service.dart';
import 'package:catalogue_borne/widget/custom_keyboard.dart';
import 'package:catalogue_borne/widget/product_item_card.dart';
import 'package:catalogue_borne/widget/connectivity_indicator.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:google_fonts/google_fonts.dart';
import '../models/product_model.dart';

class HomeScreen extends StatefulWidget {
  final String clientId;
  const HomeScreen({super.key, required this.clientId});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late String _clientId;

  StreamSubscription<QuerySnapshot>? _brandLogosSubscription;
  Map<String, String> _dynamicCategoryLogos = {};

  String _pharmacyName = "Chargement...";
  Color? _overrideColor;
  String _searchQuery = "";
  final TextEditingController _searchController = TextEditingController();
  String? _selectedCategory;
  bool _showKeyboard = false;
  bool _isRefreshing = false;

  final Color kInnovationPink = const Color(0xFFFE63EF);

  @override
  void initState() {
    super.initState();
    _clientId = widget.clientId;
    CatalogService().bindOwner(_clientId);
    _loadBrandingOnly();
    _listenToBrandLogos();
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clientId != widget.clientId) {
      _clientId = widget.clientId;
      CatalogService().bindOwner(_clientId);
      _loadBrandingOnly();
    }
  }

  @override
  void dispose() {
    _brandLogosSubscription?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _refreshData() async {
    if (_isRefreshing) return;
    setState(() => _isRefreshing = true);
    final currentColor = _overrideColor ?? Theme.of(context).primaryColor;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text("Actualisation du catalogue...", style: GoogleFonts.montserrat()),
        backgroundColor: currentColor,
        duration: const Duration(seconds: 1),
      ),
    );

    await _loadBrandingOnly();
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
      final doc = await FirebaseFirestore.instance.collection('settings').doc(_clientId).get();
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

  Color _lighten(Color color, [double amount = .15]) {
    final hsl = HSLColor.fromColor(color);
    final hslLight = hsl.withLightness((hsl.lightness + amount).clamp(0.0, 1.0));
    return hslLight.toColor();
  }

  String _capitalize(String input) {
    if (input.isEmpty) return input;
    return input[0].toUpperCase() + input.substring(1).toLowerCase();
  }

  void _listenToBrandLogos() {
    _brandLogosSubscription = FirebaseFirestore.instance.collection('category_branding').snapshots().listen(
      (snapshot) {
        final newMap = <String, String>{};
        for (var doc in snapshot.docs) {
          final data = doc.data();
          if (data['category'] != null && data['logoUrl'] != null) {
            newMap[data['category'].toString().toUpperCase()] = data['logoUrl'];
          }
        }
        if (mounted) {
          setState(() => _dynamicCategoryLogos = newMap);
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

    return Scaffold(
      backgroundColor: const Color(0xFFEDEDED),
      // FIX 1 : primary: false empêche l'AppBar de prendre l'espace de la barre d'état (environ 13px)
      appBar: AppBar(toolbarHeight: 0, elevation: 0, backgroundColor: primaryColor, primary: false),
      
      // FIX 2 : Utilisation d'un Stack pour superposer le clavier au lieu de l'empiler dans le Column
      body: Stack(
        children: [
          // --- CONTENU PRINCIPAL (Column sans le clavier) ---
          Column(
            children: [
              // --- HEADER ---
              Container(
                // FIX 3 : Réduction légère des marges pour gagner de la place
                padding: const EdgeInsets.fromLTRB(25, 15, 25, 20),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [primaryColor, lightPrimary],
                  ),
                  borderRadius: const BorderRadius.vertical(bottom: Radius.circular(30)),
                  boxShadow: [BoxShadow(color: primaryColor.withOpacity(0.3), blurRadius: 15, offset: const Offset(0, 8))],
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
                        ConnectivityIndicator(clientId: _clientId, primaryColor: primaryColor),
                        const SizedBox(width: 8),
                        IconButton(
                          icon: _isRefreshing
                              ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 3))
                              : const Icon(Icons.refresh_rounded, color: Colors.white, size: 30),
                          onPressed: _isRefreshing ? null : _refreshData,
                        ),
                      ],
                    ),
                    const SizedBox(height: 15), // Réduit de 20 à 15
                    // --- BARRE DE RECHERCHE ---
                    ClipRRect(
                      borderRadius: BorderRadius.circular(30),
                      child: Container(
                        height: 60,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(30),
                          boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.08), blurRadius: 12, offset: const Offset(0, 4))],
                        ),
                        child: Row(
                          children: [
                            const SizedBox(width: 20),
                            Icon(Icons.search_rounded, color: primaryColor, size: 28),
                            const SizedBox(width: 12),
                            Expanded(
                              child: TextField(
                                controller: _searchController,
                                readOnly: true,
                                showCursor: true,
                                onTap: () => setState(() => _showKeyboard = true),
                                style: GoogleFonts.montserrat(fontSize: 18, fontWeight: FontWeight.w600, color: Colors.black87),
                                decoration: InputDecoration(
                                  hintText: "Rechercher un produit...",
                                  hintStyle: GoogleFonts.montserrat(color: Colors.grey[400], fontSize: 18, fontWeight: FontWeight.w500),
                                  border: InputBorder.none,
                                  enabledBorder: InputBorder.none,
                                  focusedBorder: InputBorder.none,
                                  filled: false,
                                  isDense: true,
                                  contentPadding: const EdgeInsets.symmetric(vertical: 18),
                                ),
                              ),
                            ),
                            if (_searchQuery.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: IconButton(
                                  icon: Icon(Icons.close_rounded, color: Colors.grey[400], size: 24),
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
                    const SizedBox(height: 15),
                    // --- BOUTON GUIDE DE CHOIX ---
                    InkWell(
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => GuideConseilScreen(
                              clientId: _clientId,
                              primaryColor: primaryColor,
                            ),
                          ),
                        );
                      },
                      borderRadius: BorderRadius.circular(20),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.2),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: Colors.white.withOpacity(0.5), width: 1.5),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(Icons.lightbulb_rounded, color: Colors.amberAccent, size: 28),
                            const SizedBox(width: 10),
                            Text(
                              "BESOIN D'UN CONSEIL ? Guide de Choix",
                              style: GoogleFonts.montserrat(
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                letterSpacing: 0.5,
                              ),
                            ),
                            const SizedBox(width: 8),
                            const Icon(Icons.arrow_forward_ios_rounded, color: Colors.white, size: 18),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 15),
                    // --- CHIPS CATÉGORIES (1 seul stream partagé via CatalogService) ---
                    SizedBox(
                      height: 48,
                      child: AnimatedBuilder(
                        animation: CatalogService(),
                        builder: (context, _) {
                          final list = CatalogService().availableCategories;
                          if (list.isEmpty) return const SizedBox();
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
                                  onTap: () => setState(() => _selectedCategory = null),
                                );
                              }
                              final rawCat = list[index - 1];
                              return _buildCategoryChip(
                                label: _capitalize(rawCat),
                                isSelected: _selectedCategory == rawCat,
                                color: primaryColor,
                                onTap: () => setState(() => _selectedCategory = rawCat),
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),

              // --- LE RAYON (filtrage local instantané sans recréer de stream Firestore) ---
              Expanded(
                child: Container(
                  width: double.infinity,
                  color: Colors.white,
                  child: AnimatedBuilder(
                    animation: CatalogService(),
                    builder: (context, _) {
                      final catalog = CatalogService();
                      if (catalog.isLoading && catalog.products.isEmpty) {
                        return Center(child: CircularProgressIndicator(color: primaryColor));
                      }
                      final products = catalog.filtered(
                        searchQuery: _searchQuery,
                        selectedCategory: _selectedCategory,
                      );

                      if (products.isEmpty) {
                        if (_searchQuery.trim().length >= 3) {
                          AnalyticsService().scheduleMissedSearch(_clientId, _searchQuery);
                        }
                        return Center(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.shelves, size: 80, color: Colors.grey[300]),
                              const SizedBox(height: 15),
                              Text("Aucun produit trouvé", style: GoogleFonts.montserrat(color: Colors.grey[400], fontSize: 20, fontWeight: FontWeight.w600)),
                            ],
                          ),
                        );
                      }

                      return LayoutBuilder(
                        builder: (context, constraints) {
                          double screenWidth = constraints.maxWidth;
                          int crossAxisCount = (screenWidth / 300).floor();
                          if (crossAxisCount < 2) crossAxisCount = 2;
                          if (crossAxisCount > 5) crossAxisCount = 5;
                          int totalProducts = products.length;
                          int remainder = totalProducts % crossAxisCount;
                          int emptySlotsNeeded = (remainder == 0) ? 0 : crossAxisCount - remainder;
                          int totalCount = totalProducts + emptySlotsNeeded;

                          return ScrollConfiguration(
                            behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
                            child: GridView.builder(
                              padding: const EdgeInsets.fromLTRB(0, 30, 0, 80),
                              cacheExtent: 2000,
                              physics: const BouncingScrollPhysics(),
                              addAutomaticKeepAlives: false,
                              addRepaintBoundaries: true,
                              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: crossAxisCount,
                                childAspectRatio: 0.58,
                                mainAxisSpacing: 0,
                                crossAxisSpacing: 0,
                              ),
                              itemCount: totalCount,
                              itemBuilder: (context, index) {
                                if (index < totalProducts) {
                                  return ProductItemCard(product: products[index], primaryColor: primaryColor, width: screenWidth / crossAxisCount);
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

              // --- LE PANIER FLOTTANT ---
              AnimatedBuilder(
                animation: CartService(),
                builder: (context, child) {
                  if (CartService().itemCount == 0 || _showKeyboard) {
                    return const SizedBox.shrink();
                  }
                  return Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      boxShadow: [
                        BoxShadow(color: Colors.black.withOpacity(0.1), blurRadius: 20, offset: const Offset(0, -10)),
                      ],
                    ),
                    child: SizedBox(
                      width: double.infinity,
                      height: 80,
                      child: ElevatedButton(
                        onPressed: () {
                          Navigator.push(context, MaterialPageRoute(
                            builder: (_) => CartScreen(clientId: _clientId, primaryColor: primaryColor),
                          ));
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: primaryColor,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(40)),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(color: Colors.white.withOpacity(0.2), shape: BoxShape.circle),
                              child: Text("${CartService().itemCount}", style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                            ),
                            Text(
                              "VOIR MON PANIER",
                              style: GoogleFonts.montserrat(fontSize: 22, fontWeight: FontWeight.w900),
                            ),
                            Text(
                              "${CartService().totalAmount.toStringAsFixed(0)} DA",
                              style: GoogleFonts.montserrat(fontSize: 22, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),

          // --- LE CLAVIER CUSTOM EN OVERLAY (SUPERPOSÉ) ---
          // Il n'est plus dans le Column, il ne peut donc jamais causer de Overflow
          if (_showKeyboard)
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: CustomKeyboard(
                controller: _searchController,
                primaryColor: primaryColor,
                onChange: (text) => setState(() => _searchQuery = text.toLowerCase().trim()),
                onClose: () => setState(() { _showKeyboard = false; FocusScope.of(context).unfocus(); }),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEmptyShelfItem() {
    return Container(
      color: Colors.transparent,
      child: Stack(
        alignment: Alignment.bottomCenter,
        children: [
          Positioned(
            bottom: 0, left: -1, right: -1, height: 35.0,
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: [Colors.grey[300]!, Colors.grey[400]!], begin: Alignment.topCenter, end: Alignment.bottomCenter),
                boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.05), blurRadius: 4, offset: const Offset(0, -2))],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryChip({required String label, required bool isSelected, required Color color, required VoidCallback onTap}) {
    final String lookupKey = label.toUpperCase();
    final String? logoUrl = _dynamicCategoryLogos[lookupKey];

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: logoUrl != null ? const EdgeInsets.all(8) : const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: isSelected ? Colors.white : (logoUrl != null ? Colors.white.withOpacity(0.9) : Colors.white.withOpacity(0.25)),
          borderRadius: BorderRadius.circular(30),
          border: isSelected ? Border.all(color: color, width: 2) : Border.all(color: Colors.white.withOpacity(0.6), width: 1.5),
          boxShadow: isSelected ? [BoxShadow(color: Colors.black.withOpacity(0.1), blurRadius: 8, offset: const Offset(0, 4))] : null,
        ),
        child: logoUrl != null
            ? SizedBox(
                width: MediaQuery.of(context).size.width * 0.08, height: 40,
                child: CachedNetworkImage(
                  imageUrl: logoUrl, fit: BoxFit.contain,
                  placeholder: (c, u) => Center(child: SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2, color: color))),
                  errorWidget: (c, u, e) => const Icon(Icons.broken_image, color: Colors.grey),
                ),
              )
            : Text(label, style: GoogleFonts.montserrat(color: isSelected ? color : Colors.white, fontWeight: isSelected ? FontWeight.w900 : FontWeight.w700, fontSize: 16, letterSpacing: 0.5)),
      ),
    );
  }
}