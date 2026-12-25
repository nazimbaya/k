import 'dart:async';
import 'dart:math';
import 'package:catalogue_borne/screens/sucess_screen.dart';
import 'package:catalogue_borne/services/catalog_service.dart';
import 'package:catalogue_borne/services/panier_service.dart';
import 'package:catalogue_borne/services/service_health_service.dart';
import 'package:catalogue_borne/models/product_model.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:cached_network_image/cached_network_image.dart';

class CartScreen extends StatefulWidget {
  final String clientId;
  final Color primaryColor;

  const CartScreen({
    super.key,
    required this.clientId,
    required this.primaryColor,
  });

  @override
  State<CartScreen> createState() => _CartScreenState();
}

class _CartScreenState extends State<CartScreen> {
  final ServiceHealthService _healthService = ServiceHealthService();
  StreamSubscription<ServiceHealthSnapshot>? _healthSub;
  ServiceHealthSnapshot _health = const ServiceHealthSnapshot(
    status: PosConnectionStatus.posOffline,
    isFromCache: false,
    sqlHealthy: false,
    serviceStatus: 'unknown',
  );
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _healthSub = _healthService.watchHealth(widget.clientId).listen((snap) {
      if (mounted) {
        setState(() => _health = snap);
      }
    });
  }

  @override
  void dispose() {
    _healthSub?.cancel();
    super.dispose();
  }

  Future<void> _checkout() async {
    if (CartService().items.isEmpty) return;

    if (!_health.canAcceptOrders) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              "Caisse momentanément hors ligne (${_health.label}). Merci de vous adresser au comptoir.",
              style: GoogleFonts.montserrat(fontWeight: FontWeight.bold),
            ),
            backgroundColor: Colors.orange.shade800,
          ),
        );
      }
      return;
    }

    setState(() => _isLoading = true);

    try {
      final int ticketNumber = Random().nextInt(9000) + 1000;

      final itemsToFirebase = CartService().items.map((cartItem) {
        return {
          'ref_code': cartItem.product.refCode.isNotEmpty
              ? cartItem.product.refCode
              : cartItem.product.id,
          'name': cartItem.product.name,
          'quantity': cartItem.quantity,
          'price': cartItem.unitPrice,
          'taux_tva': 0.0,
        };
      }).toList();

      final docRef = await FirebaseFirestore.instance.collection('orders').add({
        'ownerId': widget.clientId,
        'ticketNumber': ticketNumber,
        'status': 'pending',
        'createdAt': FieldValue.serverTimestamp(),
        'items': itemsToFirebase,
        'totalAmount': CartService().totalAmount,
      }).timeout(const Duration(seconds: 10));

      // Attend brièvement l'acquittement du connecteur caisse (processed ou error)
      String finalStatus = 'pending';
      try {
        final ackDoc = await docRef
            .snapshots()
            .firstWhere((snap) {
              final st = snap.data()?['status']?.toString();
              return st == 'processed' || st == 'error';
            })
            .timeout(const Duration(seconds: 8));
        finalStatus = ackDoc.data()?['status']?.toString() ?? 'pending';
      } on TimeoutException {
        finalStatus = 'pending';
      }

      if (finalStatus == 'error') {
        if (mounted) {
          setState(() => _isLoading = false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                "Certains articles ne sont plus disponibles en caisse. Veuillez vous adresser au comptoir.",
                style: GoogleFonts.montserrat(fontWeight: FontWeight.bold),
              ),
              backgroundColor: Colors.red.shade700,
              duration: const Duration(seconds: 5),
            ),
          );
        }
        return;
      }

      final double orderTotal = CartService().totalAmount;
      final int orderItemsCount = CartService().itemCount;
      CartService().clearCart();

      if (mounted) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => OrderSuccessScreen(
              ticketNumber: ticketNumber,
              primaryColor: widget.primaryColor,
              totalAmount: orderTotal,
              itemCount: orderItemsCount,
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Impossible d'envoyer la commande : vérifiez la connexion et réessayez."),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF6F8FA),
      appBar: AppBar(
        backgroundColor: widget.primaryColor,
        elevation: 0,
        toolbarHeight: 90,
        leadingWidth: 90,
        leading: Padding(
          padding: const EdgeInsets.only(left: 16.0),
          child: IconButton(
            icon: const Icon(Icons.arrow_back_rounded, size: 36, color: Colors.white),
            onPressed: () => Navigator.pop(context),
          ),
        ),
        title: Text(
          "VOTRE PANIER",
          style: GoogleFonts.montserrat(
            fontSize: 26,
            fontWeight: FontWeight.w900,
            color: Colors.white,
            letterSpacing: 2,
          ),
        ),
        centerTitle: true,
      ),
      body: AnimatedBuilder(
        animation: CartService(),
        builder: (context, child) {
          if (CartService().items.isEmpty) {
            return _buildEmptyCart();
          }

          return Column(
            children: [
              if (!_health.canAcceptOrders)
                Container(
                  width: double.infinity,
                  color: Colors.orange.shade800,
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.cloud_off_rounded, color: Colors.white, size: 28),
                      const SizedBox(width: 12),
                      Flexible(
                        child: Text(
                          "Caisse temporairement hors ligne — veuillez présenter vos articles au comptoir.",
                          style: GoogleFonts.montserrat(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 30),
                  children: [
                    // EN-TÊTE DE SECTION
                    Row(
                      children: [
                        Icon(Icons.shopping_bag_outlined, color: widget.primaryColor, size: 32),
                        const SizedBox(width: 12),
                        Text(
                          "Articles commandés (${CartService().itemCount})",
                          style: GoogleFonts.montserrat(
                            fontSize: 24,
                            fontWeight: FontWeight.w900,
                            color: Colors.black87,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),

                    // LISTE DES ARTICLES DANS LE PANIER
                    ...CartService().items.map((item) => Padding(
                          padding: const EdgeInsets.only(bottom: 24),
                          child: _buildCartItem(item),
                        )),

                    const SizedBox(height: 20),

                    // SECTION SUGGESTIONS GRAND FORMAT
                    _buildCartCrossSellingSection(),
                    
                    const SizedBox(height: 30),
                  ],
                ),
              ),
              _buildCheckoutBar(),
            ],
          );
        },
      ),
    );
  }

  Widget _buildEmptyCart() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.shopping_cart_outlined, size: 160, color: Colors.grey[300]),
          const SizedBox(height: 30),
          Text(
            "Votre panier est vide",
            style: GoogleFonts.montserrat(
              fontSize: 32,
              fontWeight: FontWeight.w900,
              color: Colors.grey[400],
            ),
          ),
          const SizedBox(height: 20),
          ElevatedButton.icon(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            label: Text(
              "Découvrir le catalogue",
              style: GoogleFonts.montserrat(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: widget.primaryColor,
              padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 16),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCartItem(CartItem item) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.06),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Row(
        children: [
          // Image du produit (Grand format 140x140)
          Container(
            width: 140,
            height: 140,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.grey[50],
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.grey.shade100),
            ),
            child: CachedNetworkImage(
              imageUrl: item.product.imageUrl,
              fit: BoxFit.contain,
              errorWidget: (c, u, e) => const Icon(Icons.medication_liquid, color: Colors.grey, size: 60),
            ),
          ),
          const SizedBox(width: 28),

          // Informations Produit
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.product.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.montserrat(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: Colors.black87,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                    color: widget.primaryColor.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    "${item.unitPrice.toStringAsFixed(0)} DA / unité",
                    style: GoogleFonts.montserrat(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: widget.primaryColor,
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(width: 20),

          // Contrôles Quantité Généreux
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.grey[100],
              borderRadius: BorderRadius.circular(40),
              border: Border.all(color: Colors.grey.shade300),
            ),
            child: Row(
              children: [
                IconButton(
                  iconSize: 34,
                  color: Colors.black54,
                  icon: const Icon(Icons.remove_circle_outline),
                  onPressed: () {
                    CartService().updateQuantity(item.product.id, item.quantity - 1);
                  },
                ),
                SizedBox(
                  width: 55,
                  child: Text(
                    "${item.quantity}",
                    textAlign: TextAlign.center,
                    style: GoogleFonts.montserrat(
                      fontSize: 28,
                      fontWeight: FontWeight.w900,
                      color: Colors.black87,
                    ),
                  ),
                ),
                IconButton(
                  iconSize: 34,
                  color: widget.primaryColor,
                  icon: const Icon(Icons.add_circle),
                  onPressed: () {
                    if (item.quantity < item.product.stockDisponible) {
                      CartService().updateQuantity(item.product.id, item.quantity + 1);
                    }
                  },
                ),
              ],
            ),
          ),

          const SizedBox(width: 32),

          // Prix Total Ligne
          SizedBox(
            width: 170,
            child: Text(
              "${item.totalPrice.toStringAsFixed(0)} DA",
              textAlign: TextAlign.right,
              style: GoogleFonts.montserrat(
                fontSize: 28,
                fontWeight: FontWeight.w900,
                color: Colors.black,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCheckoutBar() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.12),
            blurRadius: 24,
            offset: const Offset(0, -10),
          ),
        ],
      ),
      child: SafeArea(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  "TOTAL DU PANIER",
                  style: GoogleFonts.montserrat(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: Colors.grey[600],
                    letterSpacing: 1,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  "${CartService().totalAmount.toStringAsFixed(0)} DA",
                  style: GoogleFonts.montserrat(
                    fontSize: 44,
                    fontWeight: FontWeight.w900,
                    color: Colors.black,
                  ),
                ),
              ],
            ),
            const SizedBox(width: 24),
            Flexible(
              child: Container(
                constraints: const BoxConstraints(maxWidth: 420),
                height: 76,
                child: ElevatedButton(
                  onPressed: (_isLoading || !_health.canAcceptOrders) ? null : _checkout,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: widget.primaryColor,
                    disabledBackgroundColor: Colors.grey.shade400,
                    elevation: 4,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(40),
                    ),
                  ),
                  child: _isLoading
                      ? const CircularProgressIndicator(color: Colors.white)
                      : Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(Icons.check_circle_outline, size: 36, color: Colors.white),
                            const SizedBox(width: 12),
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  "VALIDER LA COMMANDE",
                                  style: GoogleFonts.montserrat(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w900,
                                    color: Colors.white,
                                    letterSpacing: 1,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // SUGGESTIONS ROUTINES & CROSS-SELLING (4 ARTICLES MAX)
  Widget _buildCartCrossSellingSection() {
    if (CartService().items.isEmpty) return const SizedBox();
    final cartProducts = CartService().items.map((i) => i.product).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 20),
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: widget.primaryColor.withOpacity(0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(Icons.auto_awesome_rounded, color: widget.primaryColor, size: 28),
            ),
            const SizedBox(width: 14),
            Text(
              "Complétez votre routine",
              style: GoogleFonts.montserrat(
                fontSize: 24,
                fontWeight: FontWeight.w900,
                color: Colors.black87,
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        SizedBox(
          height: 250,
          child: AnimatedBuilder(
            animation: CatalogService(),
            builder: (context, _) {
              final suggestions = CatalogService().cartRoutineSuggestions(
                cartProducts,
                limit: 4,
              );

              if (suggestions.isEmpty) return const SizedBox();

              return ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: suggestions.length,
                separatorBuilder: (c, i) => const SizedBox(width: 20),
                itemBuilder: (context, index) {
                  final p = suggestions[index];
                  double price = p.price;
                  if (p.isPromo && p.promoRate > 0) {
                    price = p.price * (1 - (p.promoRate / 100));
                  }

                  return Container(
                    width: 210, // Largeur augmentée de 140px à 210px
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(color: Colors.grey.shade300, width: 1.5),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.06),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Image Produit
                        Expanded(
                          child: CachedNetworkImage(
                            imageUrl: p.imageUrl,
                            fit: BoxFit.contain,
                            errorWidget: (c, u, e) => const Icon(Icons.medication_liquid, color: Colors.grey, size: 50),
                          ),
                        ),
                        const SizedBox(height: 10),
                        // Nom Produit
                        Text(
                          p.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: GoogleFonts.montserrat(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: Colors.black87,
                            height: 1.2,
                          ),
                        ),
                        const SizedBox(height: 12),
                        // Prix + Bouton Ajouter
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              "${price.toStringAsFixed(0)} DA",
                              style: GoogleFonts.montserrat(
                                fontSize: 16,
                                fontWeight: FontWeight.w900,
                                color: widget.primaryColor,
                              ),
                            ),
                            InkWell(
                              onTap: () {
                                CartService().addToCart(p, 1);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      "✓ ${p.name} ajouté !",
                                      style: GoogleFonts.montserrat(
                                          fontSize: 16, fontWeight: FontWeight.bold),
                                      textAlign: TextAlign.center,
                                    ),
                                    backgroundColor: Colors.green[700],
                                    duration: const Duration(seconds: 1),
                                    behavior: SnackBarBehavior.floating,
                                    shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(15)),
                                  ),
                                );
                              },
                              borderRadius: BorderRadius.circular(22),
                              child: Container(
                                width: 44,
                                height: 44,
                                decoration: BoxDecoration(
                                  color: widget.primaryColor,
                                  shape: BoxShape.circle,
                                  boxShadow: [
                                    BoxShadow(
                                      color: widget.primaryColor.withOpacity(0.35),
                                      blurRadius: 8,
                                      offset: const Offset(0, 3),
                                    ),
                                  ],
                                ),
                                child: const Icon(
                                  Icons.add_rounded,
                                  color: Colors.white,
                                  size: 28,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}