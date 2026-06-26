import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:google_fonts/google_fonts.dart';
import '../models/product_model.dart';
import '../screens/product_detail_screen.dart';

class ProductItemCard extends StatefulWidget {
  final Product product;
  final Color primaryColor;
  final double width;

  const ProductItemCard({
    super.key,
    required this.product,
    required this.primaryColor,
    this.width = 0,
  });

  @override
  State<ProductItemCard> createState() => _ProductItemCardState();
}

class _ProductItemCardState extends State<ProductItemCard>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  final Color kInnovationPink = const Color(0xFFFE63EF);
  final Color brandBlue = const Color(0xFF12177B);

  @override
  Widget build(BuildContext context) {
    super.build(context);

    final product = widget.product;
    final primaryColor = widget.primaryColor;
    final width = widget.width;

    const double shelfHeight = 35.0;

    double priceToDisplay = product.price;
    if (product.isPromo && product.promoRate > 0) {
      priceToDisplay = product.price * (1 - (product.promoRate / 100));
    }

    final String badgeText = (product.isPromo && product.promoRate > 0)
        ? "- ${product.promoRate.toStringAsFixed(0)} %"
        : "PROMO";

    bool isAvailable = product.isAvailable;

    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) =>
              ProductDetailScreen(product: product, primaryColor: primaryColor),
        ),
      ),
      child: Container(
        color: Colors.transparent,
        child: Stack(
          alignment: Alignment.bottomCenter,
          clipBehavior: Clip.none,
          children: [
            // 1. LE RAIL
            Positioned(
              bottom: 0,
              left: -1,
              right: -1,
              height: shelfHeight,
              child: Container(
                decoration: BoxDecoration(
                  // 👇 LE RETOUR DU DÉGRADÉ (Effet volume)
                  gradient: LinearGradient(
                    colors: [Colors.grey[300]!, Colors.grey[400]!],
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                  ),
                  // L'ombre SOUS l'étagère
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
            // 2. LE PRODUIT (POSITION FIXE)
            Positioned(
              bottom: shelfHeight,
              left: 15,
              right: 15,
              top: 15,
              child: Hero(
                tag: product.id,
                child: Opacity(
                  opacity: isAvailable ? 1.0 : 0.5,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      return SizedBox(
                        height: constraints.maxHeight, // 👈 HAUTEUR FIXE
                        child: CachedNetworkImage(
                          imageUrl: product.imageUrl,
                          fit: BoxFit.contain,
                          alignment: Alignment.bottomCenter,
                          memCacheHeight: 1400,
                          filterQuality: FilterQuality.high,
                          fadeInDuration: Duration.zero,
                          placeholder: (context, url) => Center(
                            child: SizedBox(
                              width: 30,
                              height: 30,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.grey[300],
                              ),
                            ),
                          ),
                          errorWidget: (c, u, e) => const Icon(
                            Icons.medication_liquid,
                            color: Colors.grey,
                            size: 50,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
            // 3. L'ÉTIQUETTE (Largeur Bridée = Retour à la ligne forcé)
            Positioned(
              bottom: shelfHeight / 2,
              left: 0,
              right: 0,
              child: FractionalTranslation(
                translation: const Offset(0, 0.5),
                child: Center(
                  child: Container(
                    constraints: BoxConstraints(
                      minWidth: 130, // Largeur minimale
                      // 👇 C'EST ICI LA CORRECTION :
                      // On bloque à 220px max. Ça oblige le texte long à passer à la ligne.
                      maxWidth: 220,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(10),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.15),
                          blurRadius: 6,
                          offset: const Offset(0, 3),
                        ),
                      ],
                      border: Border.all(color: Colors.grey.shade300, width: 1),
                    ),
                    child: IntrinsicWidth(
                      child: IntrinsicHeight(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // BARRE DE COULEUR
                            Container(
                              width: 8,
                              decoration: BoxDecoration(
                                color: isAvailable
                                    ? (product.isPromo
                                          ? kInnovationPink
                                          : brandBlue)
                                    : Colors.grey,
                                borderRadius: const BorderRadius.only(
                                  topLeft: Radius.circular(9),
                                  bottomLeft: Radius.circular(9),
                                ),
                              ),
                            ),

                            // CONTENU TEXTE
                            Flexible(
                              fit: FlexFit.loose,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8, // Hauteur confortable
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    // NOM DU PRODUIT
                                    Text(
                                      product.name,
                                      maxLines: 2,
                                      // 👇 Assure que le texte se coupe bien
                                      softWrap: true,
                                      overflow: TextOverflow.ellipsis,
                                      style: GoogleFonts.montserrat(
                                        fontSize: 11,
                                        color: Colors.black87,
                                        fontWeight: FontWeight.w800,
                                        height:
                                            1.2, // Un peu plus d'air pour la lecture sur 2 lignes
                                        decoration: isAvailable
                                            ? null
                                            : TextDecoration.lineThrough,
                                      ),
                                    ),

                                    const SizedBox(height: 4),

                                    // PRIX
                                    FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerLeft,
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.baseline,
                                        textBaseline: TextBaseline.alphabetic,
                                        children: [
                                          Text(
                                            priceToDisplay.toStringAsFixed(0),
                                            style: GoogleFonts.montserrat(
                                              fontSize: 18,
                                              fontWeight: FontWeight.w900,
                                              color: isAvailable
                                                  ? (product.isPromo
                                                        ? kInnovationPink
                                                        : Colors.black)
                                                  : Colors.grey,
                                              letterSpacing: -0.5,
                                            ),
                                          ),
                                          const SizedBox(width: 2),
                                          Text(
                                            "DA",
                                            style: GoogleFonts.montserrat(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w900,
                                              color: isAvailable
                                                  ? (product.isPromo
                                                        ? kInnovationPink
                                                        : const Color(
                                                            0xFF12177B,
                                                          ))
                                                  : Colors.grey,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // 4. BADGES
            if (product.isPromo && isAvailable)
              Positioned(
                top: 0,
                right: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: kInnovationPink,
                    borderRadius: const BorderRadius.only(
                      bottomLeft: Radius.circular(20),
                      topRight: Radius.circular(8),
                    ),
                  ),
                  child: Text(
                    badgeText,
                    style: GoogleFonts.montserrat(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
              ),
            if (!isAvailable)
              Positioned(
                top: 0,
                right: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.grey[700],
                    borderRadius: const BorderRadius.only(
                      bottomLeft: Radius.circular(20),
                      topRight: Radius.circular(8),
                    ),
                  ),
                  child: Text(
                    "RUPTURE",
                    style: GoogleFonts.montserrat(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.5,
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
