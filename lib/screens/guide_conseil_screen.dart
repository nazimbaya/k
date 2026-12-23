import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:cached_network_image/cached_network_image.dart';

import '../models/product_model.dart';
import '../services/catalog_service.dart';
import '../services/panier_service.dart';
import 'product_detail_screen.dart';

class AdvisoryDomain {
  final String id;
  final String title;
  final IconData icon;
  final Color color;
  final List<AdvisorySubNeed> subNeeds;

  AdvisoryDomain({
    required this.id,
    required this.title,
    required this.icon,
    required this.color,
    required this.subNeeds,
  });
}

class AdvisorySubNeed {
  final String title;
  final String category;
  final List<String> keywords;

  AdvisorySubNeed({
    required this.title,
    required this.category,
    required this.keywords,
  });
}

class GuideConseilScreen extends StatefulWidget {
  final String clientId;
  final Color primaryColor;

  const GuideConseilScreen({
    super.key,
    required this.clientId,
    required this.primaryColor,
  });

  @override
  State<GuideConseilScreen> createState() => _GuideConseilScreenState();
}

class _GuideConseilScreenState extends State<GuideConseilScreen> {
  int _currentStep = 1;
  AdvisoryDomain? _selectedDomain;
  AdvisorySubNeed? _selectedSubNeed;

  late final List<AdvisoryDomain> _domains;

  @override
  void initState() {
    super.initState();
    CatalogService().bindOwner(widget.clientId);
    _domains = [
      AdvisoryDomain(
        id: 'visage',
        title: 'Soin du Visage',
        icon: Icons.face_retouching_natural_rounded,
        color: const Color(0xFFE91E63),
        subNeeds: [
          AdvisorySubNeed(title: 'Hydratation & Peau sèche', category: 'Parapharmacie', keywords: ['hydrat', 'seche', 'creme', 'eau']),
          AdvisorySubNeed(title: 'Anti-imperfections & Peau grasse', category: 'Parapharmacie', keywords: ['purif', 'grasse', 'imperfe', 'acne']),
          AdvisorySubNeed(title: 'Anti-Âge & Fermeté', category: 'Parapharmacie', keywords: ['age', 'ride', 'serum', 'lift']),
          AdvisorySubNeed(title: 'Peau Sensible & Rougeurs', category: 'Parapharmacie', keywords: ['sensible', 'apaisant', 'rougeur', 'tolerance']),
        ],
      ),
      AdvisoryDomain(
        id: 'solaire',
        title: 'Protection Solaire',
        icon: Icons.wb_sunny_rounded,
        color: const Color(0xFFFF9800),
        subNeeds: [
          AdvisorySubNeed(title: 'Écran Visage SPF50+', category: 'Parapharmacie', keywords: ['soleil', 'solaire', 'spf', 'ecran']),
          AdvisorySubNeed(title: 'Protection Enfant & Bébé', category: 'Puériculture', keywords: ['enfant', 'bebe', 'solaire', 'protection']),
          AdvisorySubNeed(title: 'Après-Soleil & Apaisant', category: 'Parapharmacie', keywords: ['apres', 'apaisant', 'lait']),
        ],
      ),
      AdvisoryDomain(
        id: 'bebe',
        title: 'Bébé & Maternité',
        icon: Icons.child_care_rounded,
        color: const Color(0xFF00BCD4),
        subNeeds: [
          AdvisorySubNeed(title: 'Toilette & Bain Bébé', category: 'Puériculture', keywords: ['bain', 'lavant', 'bebe', 'lingette']),
          AdvisorySubNeed(title: 'Hydratation & Change', category: 'Puériculture', keywords: ['change', 'creme', 'lait', 'poudre']),
          AdvisorySubNeed(title: 'Accessoires & Biberons', category: 'Puériculture', keywords: ['biberon', 'sucette', 'tasse']),
        ],
      ),
      AdvisoryDomain(
        id: 'vitalite',
        title: 'Vitamines & Vitalité',
        icon: Icons.bolt_rounded,
        color: const Color(0xFF4CAF50),
        subNeeds: [
          AdvisorySubNeed(title: 'Fatigue & Énergie', category: 'Compléments Alimentaires', keywords: ['vitam', 'energie', 'tonus', 'fatigue']),
          AdvisorySubNeed(title: 'Sommeil & Sérénité', category: 'Compléments Alimentaires', keywords: ['sommeil', 'stress', 'detente', 'nuit']),
          AdvisorySubNeed(title: 'Immunité & Défenses', category: 'Compléments Alimentaires', keywords: ['immunit', 'zinc', 'vitamine c', 'defense']),
        ],
      ),
      AdvisoryDomain(
        id: 'cheveux',
        title: 'Cheveux & Cuir Chevelu',
        icon: Icons.spa_rounded,
        color: const Color(0xFF9C27B0),
        subNeeds: [
          AdvisorySubNeed(title: 'Anti-Chute & Fortifiant', category: 'Parapharmacie', keywords: ['chute', 'fortif', 'pousse', 'shampoing']),
          AdvisorySubNeed(title: 'Anti-Pelliculaire & Apaisant', category: 'Parapharmacie', keywords: ['pellic', 'doux', 'cuir']),
          AdvisorySubNeed(title: 'Nutrition & Cheveux Secs', category: 'Parapharmacie', keywords: ['masque', 'huil', 'sec', 'repar']),
        ],
      ),
    ];
  }

  void _selectDomain(AdvisoryDomain domain) {
    setState(() {
      _selectedDomain = domain;
      _currentStep = 2;
    });
  }

  void _selectSubNeed(AdvisorySubNeed subNeed) {
    setState(() {
      _selectedSubNeed = subNeed;
      _currentStep = 3;
    });
  }

  void _reset() {
    setState(() {
      _currentStep = 1;
      _selectedDomain = null;
      _selectedSubNeed = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF4F8F7),
      appBar: AppBar(
        backgroundColor: widget.primaryColor,
        elevation: 0,
        toolbarHeight: 90,
        leadingWidth: 90,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded, size: 36, color: Colors.white),
          onPressed: () {
            if (_currentStep > 1) {
              setState(() => _currentStep--);
            } else {
              Navigator.pop(context);
            }
          },
        ),
        title: Text(
          "ASSISTANT CONSEIL SÉLECTION",
          style: GoogleFonts.montserrat(
            fontSize: 24,
            fontWeight: FontWeight.w900,
            color: Colors.white,
            letterSpacing: 1.5,
          ),
        ),
        actions: [
          if (_currentStep > 1)
            Padding(
              padding: const EdgeInsets.only(right: 20),
              child: TextButton.icon(
                onPressed: _reset,
                icon: const Icon(Icons.restart_alt_rounded, color: Colors.white, size: 26),
                label: Text(
                  "Recommencer",
                  style: GoogleFonts.montserrat(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
              ),
            ),
        ],
        centerTitle: true,
      ),
      body: SafeArea(
        child: Column(
          children: [
            _buildStepperHeader(),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                child: _buildCurrentStepContent(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStepperHeader() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 20),
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _buildStepIndicator(1, "Domaine", _currentStep >= 1),
          _buildStepLine(_currentStep >= 2),
          _buildStepIndicator(2, "Besoin", _currentStep >= 2),
          _buildStepLine(_currentStep >= 3),
          _buildStepIndicator(3, "Conseil Kapsul", _currentStep >= 3),
        ],
      ),
    );
  }

  Widget _buildStepIndicator(int step, String label, bool isActive) {
    return Column(
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: isActive ? widget.primaryColor : Colors.grey[200],
          ),
          child: Center(
            child: Text(
              "$step",
              style: GoogleFonts.montserrat(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: isActive ? Colors.white : Colors.grey[600],
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          label,
          style: GoogleFonts.montserrat(
            fontSize: 14,
            fontWeight: isActive ? FontWeight.bold : FontWeight.w500,
            color: isActive ? widget.primaryColor : Colors.grey[600],
          ),
        ),
      ],
    );
  }

  Widget _buildStepLine(bool isActive) {
    return Container(
      width: 80,
      height: 4,
      margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 20),
      decoration: BoxDecoration(
        color: isActive ? widget.primaryColor : Colors.grey[300],
        borderRadius: BorderRadius.circular(2),
      ),
    );
  }

  Widget _buildCurrentStepContent() {
    switch (_currentStep) {
      case 1:
        return _buildStep1DomainSelection();
      case 2:
        return _buildStep2SubNeedSelection();
      case 3:
        return _buildStep3Recommendations();
      default:
        return const SizedBox();
    }
  }

  Widget _buildStep1DomainSelection() {
    return SingleChildScrollView(
      key: const ValueKey(1),
      padding: const EdgeInsets.all(40),
      child: Column(
        children: [
          Text(
            "De quoi avez-vous besoin aujourd'hui ?",
            textAlign: TextAlign.center,
            style: GoogleFonts.montserrat(
              fontSize: 32,
              fontWeight: FontWeight.w900,
              color: Colors.black87,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            "Sélectionnez un domaine pour être guidé(e) vers les produits les plus adaptés.",
            textAlign: TextAlign.center,
            style: GoogleFonts.montserrat(
              fontSize: 20,
              color: Colors.grey[600],
            ),
          ),
          const SizedBox(height: 40),
          Wrap(
            spacing: 25,
            runSpacing: 25,
            alignment: WrapAlignment.center,
            children: _domains.map((domain) {
              return InkWell(
                onTap: () => _selectDomain(domain),
                borderRadius: BorderRadius.circular(28),
                child: Container(
                  width: 320,
                  height: 200,
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(color: domain.color.withOpacity(0.3), width: 2),
                    boxShadow: [
                      BoxShadow(
                        color: domain.color.withOpacity(0.12),
                        blurRadius: 20,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: domain.color.withOpacity(0.12),
                        ),
                        child: Icon(domain.icon, size: 48, color: domain.color),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        domain.title,
                        textAlign: TextAlign.center,
                        style: GoogleFonts.montserrat(
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                          color: Colors.black87,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildStep2SubNeedSelection() {
    if (_selectedDomain == null) return const SizedBox();

    return SingleChildScrollView(
      key: const ValueKey(2),
      padding: const EdgeInsets.all(40),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(_selectedDomain!.icon, color: _selectedDomain!.color, size: 36),
              const SizedBox(width: 12),
              Text(
                _selectedDomain!.title,
                style: GoogleFonts.montserrat(
                  fontSize: 32,
                  fontWeight: FontWeight.w900,
                  color: _selectedDomain!.color,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            "Précisez votre préoccupation ou votre attente principale :",
            textAlign: TextAlign.center,
            style: GoogleFonts.montserrat(
              fontSize: 20,
              color: Colors.grey[600],
            ),
          ),
          const SizedBox(height: 40),
          Column(
            children: _selectedDomain!.subNeeds.map((subNeed) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 20),
                child: InkWell(
                  onTap: () => _selectSubNeed(subNeed),
                  borderRadius: BorderRadius.circular(24),
                  child: Container(
                    width: 700,
                    padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: Colors.grey.shade300, width: 2),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.04),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: widget.primaryColor.withOpacity(0.1),
                          ),
                          child: Icon(Icons.check_circle_rounded, color: widget.primaryColor, size: 30),
                        ),
                        const SizedBox(width: 24),
                        Expanded(
                          child: Text(
                            subNeed.title,
                            style: GoogleFonts.montserrat(
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                              color: Colors.black87,
                            ),
                          ),
                        ),
                        const Icon(Icons.arrow_forward_ios_rounded, color: Colors.grey, size: 24),
                      ],
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildStep3Recommendations() {
    if (_selectedSubNeed == null) return const SizedBox();

    return Column(
      key: const ValueKey(3),
      children: [
        Padding(
          padding: const EdgeInsets.all(25),
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
                decoration: BoxDecoration(
                  color: widget.primaryColor.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  "RECOMMANDATION KAPSUL TECH",
                  style: GoogleFonts.montserrat(
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    color: widget.primaryColor,
                    letterSpacing: 1.5,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                "Produits conseillés pour : ${_selectedSubNeed!.title}",
                textAlign: TextAlign.center,
                style: GoogleFonts.montserrat(
                  fontSize: 26,
                  fontWeight: FontWeight.w900,
                  color: Colors.black87,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: AnimatedBuilder(
            animation: CatalogService(),
            builder: (context, _) {
              final catalog = CatalogService();
              if (catalog.isLoading && catalog.products.isEmpty) {
                return Center(child: CircularProgressIndicator(color: widget.primaryColor));
              }

              final displayList = catalog.recommendationsFor(
                _selectedSubNeed!.keywords,
                limit: 4,
              );

              if (displayList.isEmpty) {
                return Center(
                  child: Text(
                    "Aucun produit disponible actuellement pour cette sélection.",
                    style: GoogleFonts.montserrat(fontSize: 20, color: Colors.grey),
                  ),
                );
              }

              return GridView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 10),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  childAspectRatio: 0.82,
                  crossAxisSpacing: 25,
                  mainAxisSpacing: 25,
                ),
                itemCount: displayList.length,
                itemBuilder: (context, index) {
                  final product = displayList[index];
                  return _buildRecommendedProductCard(product);
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildRecommendedProductCard(Product product) {
    double priceToPay = product.price;
    if (product.isPromo && product.promoRate > 0) {
      priceToPay = product.price * (1 - (product.promoRate / 100));
    }

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: widget.primaryColor.withOpacity(0.2), width: 2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.06),
            blurRadius: 15,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        children: [
          Align(
            alignment: Alignment.topRight,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.green.shade600,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                "CONSEILLÉ",
                style: GoogleFonts.montserrat(
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                ),
              ),
            ),
          ),
          Expanded(
            child: GestureDetector(
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ProductDetailScreen(
                      product: product,
                      primaryColor: widget.primaryColor,
                    ),
                  ),
                );
              },
              child: CachedNetworkImage(
                imageUrl: product.imageUrl,
                fit: BoxFit.contain,
                errorWidget: (c, u, e) => const Icon(Icons.broken_image, size: 60, color: Colors.grey),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            product.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: GoogleFonts.montserrat(
              fontSize: 18,
              fontWeight: FontWeight.w900,
              color: Colors.black87,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            "${priceToPay.toStringAsFixed(0)} DA",
            style: GoogleFonts.montserrat(
              fontSize: 24,
              fontWeight: FontWeight.w900,
              color: widget.primaryColor,
            ),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            height: 54,
            child: ElevatedButton.icon(
              onPressed: () {
                CartService().addToCart(product, 1);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      "Ajouté au panier ! (+1 ${product.name})",
                      style: GoogleFonts.montserrat(fontSize: 18, fontWeight: FontWeight.bold),
                      textAlign: TextAlign.center,
                    ),
                    backgroundColor: Colors.green[600],
                    duration: const Duration(seconds: 1),
                    behavior: SnackBarBehavior.floating,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                  ),
                );
              },
              icon: const Icon(Icons.add_shopping_cart_rounded, size: 24),
              label: Text(
                "AJOUTER AU PANIER",
                style: GoogleFonts.montserrat(
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: widget.primaryColor,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
