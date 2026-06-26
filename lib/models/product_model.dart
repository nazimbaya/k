class Product {
  final String id; // ID unique Firebase
  final bool isPromo; // <--- NOUVEAU
  final double promoRate; // <--- NOUVEAU
  final String ownerId; // ID du pharmacien
  final String refCode; // Code Barre / Référence (Col A Excel) <-- NOUVEAU
  final String name; // Nom (Col B Excel)
  final String description; // Spécification (Col D Excel)
  final String category; // Catégorie (Col E Excel) <-- NOUVEAU
  final double price; // Prix (Col C Excel)
  final String imageUrl; // Lien Photo (Col F Excel)
  final bool isAvailable; // En stock ou non

  Product({
    required this.id,
    this.isPromo = false, // Par défaut, pas de promo
    this.promoRate = 0.0, // Par défaut, pas de promo
    required this.ownerId,
    this.refCode = '', // Par défaut vide si absent
    required this.name,
    required this.description,
    this.category = 'Divers', // "Divers" par défaut si pas de catégorie
    required this.price,
    required this.imageUrl,
    this.isAvailable = true,
  });

  // Convertir un document Firebase en objet Dart (Lecture)
  factory Product.fromMap(Map<String, dynamic> data, String documentId) {
    return Product(
      id: documentId,
      ownerId: data['ownerId'] ?? '',
      isPromo: data['isPromo'] ?? false, // <--- NOUVEAU
      // 🔴 CORRECTION 1 : IL MANQUAIT CETTE LIGNE POUR LIRE LA VALEUR
      promoRate: (data['promoRate'] ?? 0).toDouble(),

      // On utilise 'ref_code' car c'est ce qu'on a écrit dans l'import Excel
      refCode: data['ref_code'] ?? '',
      name: data['name'] ?? '',
      description: data['description'] ?? '',
      // Important pour le Menu Latéral
      category: data['category'] ?? 'Divers',
      // Sécurité pour le prix (parfois Firebase renvoie un int au lieu d'un double)
      price: (data['price'] ?? 0.0).toDouble(),
      imageUrl: data['imageUrl'] ?? '',
      isAvailable: data['isAvailable'] ?? true,
    );
  }

  // Convertir un objet Dart en document Firebase (Écriture)
  Map<String, dynamic> toMap() {
    return {
      'ownerId': ownerId,
      'ref_code': refCode,
      'isPromo': isPromo, // <--- NOUVEAU
      'promoRate': promoRate, // <--- NOUVEAU
      'name': name,
      'description': description,
      'category': category,
      'price': price,
      'imageUrl': imageUrl,
      'isAvailable': isAvailable,
    };
  }
}
