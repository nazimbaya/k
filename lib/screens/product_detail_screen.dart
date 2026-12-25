import 'package:catalogue_borne/main.dart';
import 'package:catalogue_borne/widget/zoom.dart';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:google_fonts/google_fonts.dart';

import '../models/product_model.dart';
import '../services/analytics_service.dart';
import '../services/catalog_service.dart';
import '../services/panier_service.dart';
import '../services/sound_service.dart';

class ProductDetailScreen extends StatefulWidget {
  final Product product;
  final Color primaryColor;

  const ProductDetailScreen({
    super.key,
    required this.product,
    required this.primaryColor,
  });

  @override
  State<ProductDetailScreen> createState() => _ProductDetailScreenState();
}

class _ProductDetailScreenState extends State<ProductDetailScreen> {
  int _quantity = 1;

  @override
  void initState() {
    super.initState();
    AnalyticsService().trackProductView(widget.product.ownerId, widget.product);
  }

  void _onQuantityChanged() => SoundService().playPop();

void _addToCart(double finalPrice) {
  CartService().addToCart(widget.product, _quantity); // Le pop est dedans

  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        "Ajouté au panier ! (${_quantity}x)",
        style: GoogleFonts.montserrat(fontSize: 20, fontWeight: FontWeight.bold),
        textAlign: TextAlign.center,
      ),
      backgroundColor: Colors.green[600],
      duration: const Duration(seconds: 2),
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.only(bottom: 120, left: 100, right: 100),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
  );

  // Petit délai pour laisser le pop sortir avant de fermer l'écran
  Future.delayed(const Duration(milliseconds: 200), () {
    if (mounted) Navigator.pop(context);
  });
}
  @override
  Widget build(BuildContext context) {
    final double dpr = MediaQuery.of(context).devicePixelRatio;
    final int highQualityCache = (1500 * dpr).round();

    double priceToPay = widget.product.price;
    double? oldPrice;

    if (widget.product.isPromo && widget.product.promoRate > 0) {
      oldPrice = widget.product.price;
      priceToPay = widget.product.price * (1 - (widget.product.promoRate / 100));
    }

    final String promoText = (widget.product.promoRate > 0)
        ? "- ${widget.product.promoRate.toStringAsFixed(0)} %"
        : "PROMO";

    bool isAvailable = widget.product.isAvailable;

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
          Expanded(
            flex: 45,
            child: Container(
              width: double.infinity,
              color: Colors.white,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(40, 80, 40, 20),
                    child: GestureDetector(
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => ImageZoomViewer(
                              imageUrl: widget.product.imageUrl,
                              heroTag: widget.product.id,
                            ),
                          ),
                        );
                      },
                      child: Hero(
                        tag: widget.product.id,
                        child: Opacity(
                          opacity: isAvailable ? 1.0 : 0.7,
                          child: CachedNetworkImage(
                            imageUrl: widget.product.imageUrl,
                            fit: BoxFit.contain,
                            memCacheHeight: highQualityCache,
                            filterQuality: FilterQuality.high,
                            placeholder: (c, u) => Center(
                              child: CircularProgressIndicator(
                                color: widget.primaryColor,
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
                  if (isAvailable)
                    Positioned(
                      bottom: 20,
                      right: 30,
                      child: Container(
                        padding: const EdgeInsets.all(10),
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
                  if (!isAvailable)
                    Positioned(
                      top: 130,
                      left: 0,
                      child: _buildOutOfStockBadge(),
                    )
                  else if (widget.product.isPromo)
                    Positioned(
                      top: 130,
                      left: 0,
                      child: _buildPromoBadge(promoText),
                    ),
                ],
              ),
            ),
          ),
          Expanded(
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
                        vertical: 30,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              _buildCategoryChip(widget.product.category),
                              Text(
                                "Réf: ${widget.product.refCode}",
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
                            widget.product.name,
                            style: GoogleFonts.montserrat(
                              fontSize: 42,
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
                            "Description",
                            style: GoogleFonts.montserrat(
                              fontSize: 26,
                              fontWeight: FontWeight.w900,
                              color: Colors.black,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            widget.product.description.isEmpty
                                ? "Aucune description disponible."
                                : widget.product.description,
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
                  _buildCartActionBar(context, priceToPay, isAvailable),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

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
                color: oldPrice != null ? kInnovationPink : widget.primaryColor,
                letterSpacing: -2,
              ),
            ),
            const SizedBox(width: 10),
            Text(
              "DA",
              style: GoogleFonts.montserrat(
                fontSize: 32,
                fontWeight: FontWeight.w900,
                color: oldPrice != null ? kInnovationPink : widget.primaryColor,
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
            Icon(Icons.auto_awesome, color: widget.primaryColor, size: 30),
            const SizedBox(width: 12),
            Text(
              "Complétez votre routine",
              style: GoogleFonts.montserrat(
                fontSize: 28,
                fontWeight: FontWeight.w900,
                color: Colors.black,
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        SizedBox(
          height: 240,
          child: AnimatedBuilder(
            animation: CatalogService(),
            builder: (context, _) {
              final related = CatalogService().routineSuggestionsFor(
                widget.product,
                limit: 6,
              );
              if (related.isEmpty) return const SizedBox();

              return ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 5),
                itemCount: related.length,
                separatorBuilder: (c, i) => const SizedBox(width: 16),
                itemBuilder: (context, index) {
                  return _buildShelfProductItem(context, related[index]);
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
    double pPrice = p.price;
    if (p.isPromo && p.promoRate > 0) {
      pPrice = p.price * (1 - (p.promoRate / 100));
    }

    return GestureDetector(
      onTap: () => Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) =>
              ProductDetailScreen(product: p, primaryColor: widget.primaryColor),
        ),
      ),
      child: Container(
        width: 170,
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
            const SizedBox(height: 8),
            Text(
              p.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: GoogleFonts.montserrat(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: isSuggestionAvailable ? Colors.black87 : Colors.grey,
                decoration: isSuggestionAvailable
                    ? null
                    : TextDecoration.lineThrough,
                height: 1.2,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    "${pPrice.toStringAsFixed(0)} DA",
                    style: GoogleFonts.montserrat(
                      fontSize: 14,
                      fontWeight: FontWeight.w900,
                      color: widget.primaryColor,
                    ),
                  ),
                ),
                if (isSuggestionAvailable)
                  InkWell(
                    onTap: () {
                      CartService().addToCart(p, 1);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            "Ajouté au panier ! (+1 ${p.name})",
                            style: GoogleFonts.montserrat(fontSize: 16, fontWeight: FontWeight.bold),
                            textAlign: TextAlign.center,
                          ),
                          backgroundColor: Colors.green[600],
                          duration: const Duration(seconds: 1),
                          behavior: SnackBarBehavior.floating,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                        ),
                      );
                    },
                    child: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: widget.primaryColor,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(Icons.add, color: Colors.white, size: 18),
                    ),
                  ),
              ],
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
        color: widget.primaryColor.withOpacity(0.12),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Text(
        label,
        style: GoogleFonts.montserrat(
          color: widget.primaryColor,
          fontWeight: FontWeight.w900,
          fontSize: 14,
          letterSpacing: 1.2,
        ),
      ),
    );
  }

  Widget _buildCartActionBar(BuildContext context, double finalPrice, bool isAvailable) {
    if (!isAvailable) {
      return Container(
        padding: const EdgeInsets.fromLTRB(40, 20, 40, 50),
        child: SizedBox(
          width: double.infinity,
          height: 90,
          child: ElevatedButton.icon(
            onPressed: null,
            icon: const Icon(Icons.block, size: 36),
            label: Text(
              "ACTUELLEMENT INDISPONIBLE",
              style: GoogleFonts.montserrat(fontSize: 20, fontWeight: FontWeight.w900),
            ),
            style: ElevatedButton.styleFrom(
              disabledBackgroundColor: Colors.grey[300],
              disabledForegroundColor: Colors.grey[600],
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
            ),
          ),
        ),
      );
    }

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
      child: Row(
        children: [
          Container(
            height: 90,
            decoration: BoxDecoration(
              color: Colors.grey[100],
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: Colors.grey[300]!, width: 2),
            ),
            child: Row(
              children: [
                IconButton(
                  iconSize: 36,
                  color: Colors.black54,
                  icon: const Icon(Icons.remove),
                  onPressed: () {
                    if (_quantity > 1) {
                      setState(() => _quantity--);
                      _onQuantityChanged();
                    }
                  },
                ),
                SizedBox(
                  width: 60,
                  child: Text(
                    "$_quantity",
                    textAlign: TextAlign.center,
                    style: GoogleFonts.montserrat(
                      fontSize: 32,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
                IconButton(
                  iconSize: 36,
                  color: widget.primaryColor,
                  icon: const Icon(Icons.add),
                  onPressed: () {
                    if (_quantity < widget.product.stockDisponible) {
                      setState(() => _quantity++);
                      _onQuantityChanged();
                    }
                  },
                ),
              ],
            ),
          ),
          const SizedBox(width: 20),
          Expanded(
            child: SizedBox(
              height: 90,
              child: ElevatedButton.icon(
                onPressed: () => _addToCart(finalPrice),
                icon: const Icon(Icons.shopping_cart_checkout_rounded, size: 36),
                label: Text(
                  "AJOUTER AU PANIER",
                  style: GoogleFonts.montserrat(
                    fontSize: 22,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.5,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: widget.primaryColor,
                  foregroundColor: Colors.white,
                  elevation: 8,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(24),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}