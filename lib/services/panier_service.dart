import 'package:flutter/material.dart';
import '../models/product_model.dart';
import 'sound_service.dart';

class CartItem {
  final Product product;
  int quantity;
  CartItem({required this.product, this.quantity = 1});

  double get unitPrice {
    if (product.isPromo && product.promoRate > 0) {
      return product.price * (1 - (product.promoRate / 100));
    }
    return product.price;
  }

  double get totalPrice => unitPrice * quantity;
}

class CartService extends ChangeNotifier {
  static final CartService _instance = CartService._internal();
  factory CartService() => _instance;
  CartService._internal();

  final List<CartItem> _items = [];
  List<CartItem> get items => List.unmodifiable(_items);

  int get itemCount => _items.fold(0, (sum, item) => sum + item.quantity);
  double get totalAmount => _items.fold(0, (sum, item) => sum + item.totalPrice);

  /// Retourne le stock entier maximum commandable (si stockDisponible renseigné).
  int _maxAllowedQuantity(Product product) {
    if (!product.isAvailable) return 0;
    if (product.stockDisponible > 0) {
      return product.stockDisponible.floor().clamp(1, 99);
    }
    return 99;
  }

  /// Ajoute [quantity] au panier en respectant strictement `product.stockDisponible`.
  /// Retourne `true` si la quantité a pu être augmentée.
  bool addToCart(Product product, int quantity) {
    if (quantity <= 0) return false;
    final maxQty = _maxAllowedQuantity(product);
    if (maxQty <= 0) return false;

    final int index = _items.indexWhere((item) => item.product.id == product.id);
    if (index >= 0) {
      final int current = _items[index].quantity;
      final int next = (current + quantity).clamp(1, maxQty);
      if (next == current) return false;
      _items[index].quantity = next;
    } else {
      _items.add(CartItem(product: product, quantity: quantity.clamp(1, maxQty)));
    }

    SoundService().playPop();
    notifyListeners();
    return true;
  }

  void updateQuantity(String productId, int quantity) {
    final int index = _items.indexWhere((item) => item.product.id == productId);
    if (index < 0) return;

    if (quantity <= 0) {
      _items.removeAt(index);
      SoundService().playPop();
      notifyListeners();
      return;
    }

    final maxQty = _maxAllowedQuantity(_items[index].product);
    if (maxQty <= 0) {
      _items.removeAt(index);
    } else {
      _items[index].quantity = quantity.clamp(1, maxQty);
    }
    SoundService().playPop();
    notifyListeners();
  }

  void clearCart() {
    if (_items.isEmpty) return;
    _items.clear();
    notifyListeners();
  }
}
