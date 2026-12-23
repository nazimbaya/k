class Product {
  final String id; // ID unique Firebase
  final bool isPromo; 
  final double promoRate; 
  final String ownerId; // ID du pharmacien
  final String refCode; // Code Barre / Référence (Col A Excel)
  final String name; // Nom (Col B Excel)
  final String description; // Spécification (Col D Excel)
  final String category; // Catégorie (Col E Excel)
  final double price; // Prix (Col C Excel)
  final String imageUrl; // Lien Photo (Col F Excel)
  final bool isAvailable; // En stock ou non
  final double stockDisponible; // Stock réel (poussé par Python)
  final String? linkedMasterId; // 🔴 NOUVEAU : Pour la stratégie du Catalogue Maître

  Product({
    required this.id,
    this.isPromo = false,
    this.promoRate = 0.0,
    required this.ownerId,
    this.refCode = '',
    required this.name,
    required this.description,
    this.category = 'Divers',
    required this.price,
    required this.imageUrl,
    this.isAvailable = true,
    this.stockDisponible = 0.0,
    this.linkedMasterId, // Optionnel car pas toujours présent
  });

  // Convertir un document Firebase en objet Dart (Lecture)
  factory Product.fromMap(Map<String, dynamic> data, String documentId) {
    final rawImage = (data['imageUrl'] ?? '').toString().trim();
    final linkedMasterId = data['linked_master_id']?.toString().trim();

    String finalImage = rawImage;
    if (finalImage.isEmpty && linkedMasterId != null && linkedMasterId.isNotEmpty) {
      finalImage =
          "https://firebasestorage.googleapis.com/v0/b/forum-fd15c.appspot.com/o/produits%2F$linkedMasterId.webp?alt=media";
    }

    return Product(
      id: documentId,
      ownerId: data['ownerId'] ?? '',
      isPromo: data['isPromo'] ?? false,
      promoRate: (data['promoRate'] ?? 0).toDouble(),
      refCode: data['ref_code'] ?? '',
      name: data['name'] ?? '',
      description: data['description'] ?? '',
      category: data['category'] ?? 'Divers',
      price: (data['price'] ?? 0.0).toDouble(),
      imageUrl: finalImage,
      isAvailable: data['isAvailable'] ?? true,
      stockDisponible: (data['stock_disponible'] ?? 0).toDouble(),
      linkedMasterId: linkedMasterId, // 🔴 Lecture du lien Maître
    );
  }

  // Convertir un objet Dart en document Firebase (Écriture)
  Map<String, dynamic> toMap() {
    return {
      'ownerId': ownerId,
      'ref_code': refCode,
      'isPromo': isPromo,
      'promoRate': promoRate,
      'name': name,
      'description': description,
      'category': category,
      'price': price,
      'imageUrl': imageUrl,
      'isAvailable': isAvailable,
      'stock_disponible': stockDisponible,
      // On ne sauvegarde le lien Maître que s'il existe
      if (linkedMasterId != null) 'linked_master_id': linkedMasterId,
    };
  }
}