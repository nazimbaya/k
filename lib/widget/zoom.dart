// --- NOUVELLE CLASSE POUR LE ZOOM ---
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

class ImageZoomViewer extends StatelessWidget {
  final String imageUrl;
  final String heroTag;

  const ImageZoomViewer({
    super.key,
    required this.imageUrl,
    required this.heroTag,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white, // ✅ Fond BLANC
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        // On force le bouton retour en NOIR pour qu'il soit visible
        leading: IconButton(
          icon: const Icon(Icons.close_rounded, color: Colors.black, size: 32),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      extendBodyBehindAppBar: true,
      body: Center(
        child: InteractiveViewer(
          panEnabled: true,
          boundaryMargin: const EdgeInsets.all(
            40,
          ), // Marge pour pouvoir déplacer l'image loin
          minScale: 0.5,
          maxScale: 4.0,
          child: Hero(
            tag: heroTag,
            child: CachedNetworkImage(
              imageUrl: imageUrl,
              fit: BoxFit.contain,
              // Spinner gris clair discret
              placeholder: (c, u) => const Center(
                child: CircularProgressIndicator(color: Colors.grey),
              ),
              errorWidget: (c, u, e) =>
                  const Icon(Icons.broken_image, size: 50, color: Colors.grey),
            ),
          ),
        ),
      ),
    );
  }
}
