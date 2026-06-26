import 'package:catalogue_borne/widget/zoom.dart';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../models/product_model.dart';

class ProductDetailScreen extends StatelessWidget {
  final Product product;
  final Color primaryColor;

  final Color kInnovationPink = const Color(0xFFFE63EF);
  final Color kErrorRed = const Color(0xFFD32F2F);

  const ProductDetailScreen({
    super.key,
    required this.product,
    required this.primaryColor,
  });

  @override
  Widget build(BuildContext context) {
    // 🖥️ 1. CONFIGURATION HAUTE DÉFINITION (4K)
    // On récupère la densité de l'écran pour charger une image ultra-nette
    final double dpr = MediaQuery.of(context).devicePixelRatio;
    // On force le cache à 1500px de haut (Qualité "Retina" pour 43 pouces)
    final int highQualityCache = (1500 * dpr).round();

    // 🧮 CALCUL DES PRIX
    double priceToPay = product.price;
    double? oldPrice;

    if (product.isPromo && product.promoRate > 0) {
      oldPrice = product.price;
      priceToPay = product.price * (1 - (product.promoRate / 100));
    }

    final String promoText = (product.promoRate > 0)
        ? "- ${product.promoRate.toStringAsFixed(0)} %"
        : "PROMO";

    bool isAvailable = product.isAvailable;

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leadingWidth: 100,
        leading: Padding(
          padding: const EdgeInsets.only(left: 24.0, top: 16.0),
          child: Center(
            child: GestureDetector(
              onTap: () => Navigator.pop(context),
              child: Container(
                height: 60,
                width: 60,
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.15),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: const Icon(
                  Icons.arrow_back_rounded,
                  color: Colors.black,
                  size: 32,
                ),
              ),
            ),
          ),
        ),
      ),
      extendBodyBehindAppBar: true,
      body: Column(
        children: [
          // --- ZONE 1 : IMAGE (AGRANDIE) ---
          Expanded(
            // 👇 MODIF : On passe de 35 à 45 pour prendre 45% de l'écran
            flex: 45,
            child: Container(
              width: double.infinity,
              color: Colors.white,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Padding(
                    // On réduit un peu le padding du haut pour laisser la place au produit
                    padding: const EdgeInsets.fromLTRB(40, 80, 40, 20),
                    child: GestureDetector(
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => ImageZoomViewer(
                              imageUrl: product.imageUrl,
                              heroTag: product.id,
                            ),
                          ),
                        );
                      },
                      child: Hero(
                        tag: product.id,
                        child: Opacity(
                          opacity: isAvailable ? 1.0 : 0.7,
                          child: CachedNetworkImage(
                            imageUrl: product.imageUrl,
                            fit: BoxFit.contain,

                            // 👇 MODIF : QUALITÉ MAXIMALE POUR 43 POUCES
                            memCacheHeight: highQualityCache,
                            filterQuality: FilterQuality.high,

                            placeholder: (c, u) => Center(
                              child: CircularProgressIndicator(
                                color: primaryColor,
                              ),
                            ),
                            errorWidget: (c, u, e) => const Icon(
                              Icons.broken_image_rounded,
                              size: 100,
                              color: Colors.grey,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                  // INDICATEUR ZOOM
                  if (isAvailable)
                    Positioned(
                      bottom: 20,
                      right: 30,
                      child: Container(
                        padding: const EdgeInsets.all(10), // Un peu plus gros
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.05),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.zoom_in_rounded,
                          color: Colors.grey[500],
                          size: 28,
                        ),
                      ),
                    ),

                  // BADGES
                  if (!isAvailable)
                    Positioned(
                      top: 130,
                      left: 0,
                      child: _buildOutOfStockBadge(),
                    )
                  else if (product.isPromo)
                    Positioned(
                      top: 130,
                      left: 0,
                      child: _buildPromoBadge(promoText),
                    ),
                ],
              ),
            ),
          ),

          // --- ZONE 2 : INFOS & ACTIONS ---
          Expanded(
            // 👇 MODIF : On réduit cette partie (65 -> 55) pour compenser l'image
            flex: 55,
            child: Container(
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.only(
                  topLeft: Radius.circular(45),
                  topRight: Radius.circular(45),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black12,
                    blurRadius: 30,
                    offset: Offset(0, -10),
                  ),
                ],
              ),
              child: Column(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 40,
                        vertical: 30, // Un peu moins de marge verticale
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              _buildCategoryChip(product.category),
                              Text(
                                "Réf: ${product.refCode}",
                                style: GoogleFonts.montserrat(
                                  color: Colors.black,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 20),

                          Text(
                            product.name,
                            style: GoogleFonts.montserrat(
                              fontSize:
                                  42, // Légèrement ajusté pour l'équilibre
                              fontWeight: FontWeight.w900,
                              color: Colors.black,
                              height: 1.1,
                            ),
                          ),
                          const SizedBox(height: 20),

                          _buildPriceSection(oldPrice, priceToPay),

                          const SizedBox(height: 30),
                          const Divider(thickness: 1.5),
                          const SizedBox(height: 20),

                          Text(
                            "Description", // Correction orthographe (Description sans accent)
                            style: GoogleFonts.montserrat(
                              fontSize: 26,
                              fontWeight: FontWeight.w900,
                              color: Colors.black,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            product.description.isEmpty
                                ? "Aucune description disponible."
                                : product.description,
                            style: GoogleFonts.montserrat(
                              fontSize: 20,
                              color: Colors.black87,
                              height: 1.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),

                          const SizedBox(height: 40),

                          _buildRelatedProductsSection(context),

                          const SizedBox(height: 20),
                        ],
                      ),
                    ),
                  ),

                  _buildActionBar(context, priceToPay, isAvailable),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // --- WIDGETS (Tes widgets restent identiques, j'ai juste gardé le code propre) ---

  Widget _buildOutOfStockBadge() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
      decoration: BoxDecoration(
        color: kErrorRed,
        borderRadius: const BorderRadius.only(
          topRight: Radius.circular(30),
          bottomRight: Radius.circular(30),
        ),
        boxShadow: [
          BoxShadow(
            color: kErrorRed.withOpacity(0.3),
            blurRadius: 10,
            offset: const Offset(5, 5),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.block_flipped, color: Colors.white, size: 24),
          const SizedBox(width: 10),
          Text(
            "RUPTURE DE STOCK",
            style: GoogleFonts.montserrat(
              color: Colors.white,
              fontWeight: FontWeight.w900,
              fontSize: 18,
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPromoBadge(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
      decoration: BoxDecoration(
        color: kInnovationPink,
        borderRadius: const BorderRadius.only(
          topRight: Radius.circular(30),
          bottomRight: Radius.circular(30),
        ),
        boxShadow: [
          BoxShadow(
            color: kInnovationPink.withOpacity(0.3),
            blurRadius: 10,
            offset: const Offset(5, 5),
          ),
        ],
      ),
      child: Text(
        text,
        style: GoogleFonts.montserrat(
          color: Colors.white,
          fontWeight: FontWeight.w900,
          fontSize: 20,
        ),
      ),
    );
  }

  Widget _buildPriceSection(double? oldPrice, double priceToPay) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (oldPrice != null)
          Text(
            "${oldPrice.toStringAsFixed(0)} DA",
            style: GoogleFonts.montserrat(
              fontSize: 26,
              color: Colors.grey[400],
              decoration: TextDecoration.lineThrough,
              fontWeight: FontWeight.w700,
            ),
          ),
        const SizedBox(height: 5),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(
              priceToPay.toStringAsFixed(0),
              style: GoogleFonts.montserrat(
                fontSize: 72,
                fontWeight: FontWeight.w900,
                color: oldPrice != null ? kInnovationPink : primaryColor,
                letterSpacing: -2,
              ),
            ),
            const SizedBox(width: 10),
            Text(
              "DA",
              style: GoogleFonts.montserrat(
                fontSize: 32,
                fontWeight: FontWeight.w900,
                color: oldPrice != null ? kInnovationPink : primaryColor,
              ),
            ),
          ],
        ),
        if (oldPrice != null)
          Padding(
            padding: const EdgeInsets.only(top: 5.0),
            child: Text(
              "Prix promotionnel",
              style: GoogleFonts.montserrat(
                color: kInnovationPink,
                fontSize: 18,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.5,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildRelatedProductsSection(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.auto_awesome, color: primaryColor, size: 30),
            const SizedBox(width: 12),
            Text(
              "Vous aimerez aussi",
              style: GoogleFonts.montserrat(
                fontSize: 28,
                fontWeight: FontWeight.w900,
                color: Colors.black,
              ),
            ),
          ],
        ),
        const SizedBox(height: 25),
        SizedBox(
          height: 200,
          child: StreamBuilder<QuerySnapshot>(
            stream: FirebaseFirestore.instance
                .collection('products')
                .where('ownerId', isEqualTo: product.ownerId)
                .where('category', isEqualTo: product.category)
                .limit(6)
                .snapshots(),
            builder: (context, snapshot) {
              if (!snapshot.hasData) return const SizedBox();
              final docs = snapshot.data!.docs
                  .where((d) => d.id != product.id)
                  .toList();
              if (docs.isEmpty) return const SizedBox();

              return ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 5),
                itemCount: docs.length,
                separatorBuilder: (c, i) => const SizedBox(width: 20),
                itemBuilder: (context, index) {
                  final p = Product.fromMap(
                    docs[index].data() as Map<String, dynamic>,
                    docs[index].id,
                  );
                  return _buildShelfProductItem(context, p);
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildShelfProductItem(BuildContext context, Product p) {
    bool isSuggestionAvailable = p.isAvailable;
    return GestureDetector(
      onTap: () => Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) =>
              ProductDetailScreen(product: p, primaryColor: primaryColor),
        ),
      ),
      child: Container(
        width: 150,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isSuggestionAvailable ? Colors.white : Colors.grey[100],
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.grey.shade200, width: 2),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.04),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Expanded(
              child: Hero(
                tag: 'related_${p.id}',
                child: Opacity(
                  opacity: isSuggestionAvailable ? 1.0 : 0.5,
                  child: CachedNetworkImage(
                    imageUrl: p.imageUrl,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              p.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: GoogleFonts.montserrat(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: isSuggestionAvailable ? Colors.black87 : Colors.grey,
                decoration: isSuggestionAvailable
                    ? null
                    : TextDecoration.lineThrough,
                height: 1.2,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCategoryChip(String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      decoration: BoxDecoration(
        color: primaryColor.withOpacity(0.12),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Text(
        label,
        style: GoogleFonts.montserrat(
          color: primaryColor,
          fontWeight: FontWeight.w900,
          fontSize: 14,
          letterSpacing: 1.2,
        ),
      ),
    );
  }

  Widget _buildActionBar(
    BuildContext context,
    double finalPrice,
    bool isAvailable,
  ) {
    return Container(
      padding: const EdgeInsets.fromLTRB(40, 20, 40, 50),
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.08),
            blurRadius: 25,
            offset: const Offset(0, -5),
          ),
        ],
      ),
      child: SizedBox(
        width: double.infinity,
        height: 90,
        child: ElevatedButton.icon(
          onPressed: isAvailable
              ? () => _showQrCodeDialog(context, finalPrice)
              : null,
          icon: Icon(
            isAvailable ? Icons.qr_code_scanner_rounded : Icons.block,
            size: 36,
          ),
          label: Text(
            isAvailable ? "COMMANDER AU COMPTOIR" : "ACTUELLEMENT INDISPONIBLE",
            textAlign: TextAlign.center,
            style: GoogleFonts.montserrat(
              fontSize: 20,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.5,
            ),
          ),
          style: ElevatedButton.styleFrom(
            backgroundColor: primaryColor,
            disabledBackgroundColor: Colors.grey[300],
            disabledForegroundColor: Colors.grey[600],
            foregroundColor: Colors.white,
            elevation: isAvailable ? 8 : 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
            ),
          ),
        ),
      ),
    );
  }

  void _showQrCodeDialog(BuildContext context, double finalPrice) {
    final String dataToEncode = (product.refCode.isNotEmpty)
        ? product.refCode
        : product.id;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(32)),
        contentPadding: const EdgeInsets.all(30),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              "Scanner au comptoir",
              textAlign: TextAlign.center,
              style: GoogleFonts.montserrat(
                fontSize: 26,
                fontWeight: FontWeight.w900,
                color: Colors.black,
              ),
            ),
            const SizedBox(height: 30),
            SizedBox(
              height: 260,
              width: 260,
              child: QrImageView(
                data: dataToEncode,
                version: QrVersions.auto,
                backgroundColor: Colors.white,
                padding: const EdgeInsets.all(20),
                eyeStyle: QrEyeStyle(
                  eyeShape: QrEyeShape.square,
                  color: primaryColor,
                ),
                dataModuleStyle: QrDataModuleStyle(
                  dataModuleShape: QrDataModuleShape.circle,
                  color: primaryColor,
                ),
                errorStateBuilder: (cxt, err) {
                  return const Center(
                    child: Text(
                      "Erreur QR",
                      style: TextStyle(color: Colors.red),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 30),
            Text(
              "${finalPrice.toStringAsFixed(0)} DA",
              style: GoogleFonts.montserrat(
                fontSize: 42,
                fontWeight: FontWeight.w900,
                color: product.isPromo ? kInnovationPink : primaryColor,
              ),
            ),
            const SizedBox(height: 30),
            SizedBox(
              width: double.infinity,
              height: 55,
              child: ElevatedButton(
                onPressed: () => Navigator.pop(ctx),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.grey[100],
                  foregroundColor: Colors.black,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                child: Text(
                  "Fermer",
                  style: GoogleFonts.montserrat(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
