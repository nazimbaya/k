import 'package:catalogue_borne/models/product_model.dart';
import 'package:catalogue_borne/services/activation_service.dart';
import 'package:catalogue_borne/services/panier_service.dart';
import 'package:catalogue_borne/services/service_health_service.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Product model', () {
    test('fromMap applique le fallback imageUrl depuis linked_master_id', () {
      final product = Product.fromMap(
        {
          'ownerId': 'pharmA',
          'ref_code': '1001',
          'name': 'Crème Hydratante',
          'description': 'Soin quotidien',
          'category': 'Parapharmacie',
          'price': 1500,
          'isAvailable': true,
          'stock_disponible': 4,
          'linked_master_id': '34015999',
        },
        'pharmA_1001',
      );

      expect(product.id, 'pharmA_1001');
      expect(product.refCode, '1001');
      expect(product.stockDisponible, 4.0);
      expect(product.imageUrl, contains('produits%2F34015999.webp?alt=media'));
      expect(product.toMap()['ref_code'], '1001');
    });
  });

  group('CartService', () {
    setUp(() {
      CartService().clearCart();
    });

    test('plafonne la quantité au stockDisponible et applique le tarif promo', () {
      final product = Product(
        id: 'pharmA_P1',
        ownerId: 'pharmA',
        refCode: 'P1',
        name: 'Sérum',
        description: '',
        price: 1000,
        imageUrl: '',
        isPromo: true,
        promoRate: 20,
        isAvailable: true,
        stockDisponible: 3,
      );

      expect(CartService().addToCart(product, 2), isTrue);
      expect(CartService().itemCount, 2);
      expect(CartService().totalAmount, 1600.0);

      // Tentative d'ajout dépassant le stock (2 + 5 -> plafonné à 3)
      expect(CartService().addToCart(product, 5), isTrue);
      expect(CartService().itemCount, 3);

      // Déjà au plafond -> refusé
      expect(CartService().addToCart(product, 1), isFalse);
      expect(CartService().itemCount, 3);
    });

    test('refuse les produits en rupture de stock', () {
      final outOfStock = Product(
        id: 'pharmA_P2',
        ownerId: 'pharmA',
        refCode: 'P2',
        name: 'Indisponible',
        description: '',
        price: 500,
        imageUrl: '',
        isAvailable: false,
        stockDisponible: 0,
      );

      expect(CartService().addToCart(outOfStock, 1), isFalse);
      expect(CartService().items, isEmpty);
    });
  });

  group('ActivationService & PIN / Licence', () {
    test('verifyKioskPin valide le PIN personnalisé hashé et le fallback 0000', () {
      expect(ActivationService.verifyKioskPin('0000', null), isTrue);
      expect(ActivationService.verifyKioskPin('1234', null), isFalse);

      final storedHash = ActivationService.hashKioskPin('7412');
      expect(storedHash, isNot('7412'));
      expect(ActivationService.verifyKioskPin('7412', storedHash), isTrue);
      expect(ActivationService.verifyKioskPin('0000', storedHash), isFalse);
    });

    test('isLicenseDataExpired détecte une licence expirée', () {
      final now = DateTime(2026, 12, 23);
      expect(
        ActivationService.isLicenseDataExpired(
          {'expiresAt': Timestamp.fromDate(DateTime(2026, 1, 1))},
          now: now,
        ),
        isTrue,
      );
      expect(
        ActivationService.isLicenseDataExpired(
          {'expiresAt': Timestamp.fromDate(DateTime(2027, 6, 1))},
          now: now,
        ),
        isFalse,
      );
    });
  });

  group('ServiceHealthSnapshot', () {
    test('bloque les commandes si réseau coupé (isFromCache=true) ou document absent', () {
      final offlineNet = ServiceHealthSnapshot.fromDocument(null, isFromCache: true);
      expect(offlineNet.status, PosConnectionStatus.networkOffline);
      expect(offlineNet.canAcceptOrders, isFalse);

      final missingDoc = ServiceHealthSnapshot.fromDocument(null, isFromCache: false);
      expect(missingDoc.status, PosConnectionStatus.posOffline);
      expect(missingDoc.canAcceptOrders, isFalse);
    });
  });
}
