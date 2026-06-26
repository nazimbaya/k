import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ActivationService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  // Clés pour la mémoire locale
  static const String _keyClientId = 'client_id';
  static const String _keyPharmacyName = 'pharmacy_name';

  // Vérifier si la borne est déjà activée au démarrage
  Future<bool> isKioskActivated() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.containsKey(_keyClientId);
  }

  // Récupérer l'ID du pharmacien (pour charger le catalogue)
  Future<String?> getClientId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keyClientId);
  }

  // Tenter d'activer avec un code
  Future<bool> activateKiosk(String activationCode) async {
    try {
      // 1. On cherche le code dans la collection 'activations'
      final querySnapshot = await _db
          .collection('activations')
          .where('code', isEqualTo: activationCode)
          .where('status', isEqualTo: 'active') // Sécurité supplémentaire
          .limit(1)
          .get();

      if (querySnapshot.docs.isEmpty) {
        return false; // Code invalide ou inexistant
      }

      // 2. Code trouvé ! On récupère les infos
      final data = querySnapshot.docs.first.data();
      final clientId = data['clientId'];
      final pharmacyName = data['pharmacyName'];

      // 3. On sauvegarde tout ça dans la tablette (Persistance)
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyClientId, clientId);
      await prefs.setString(_keyPharmacyName, pharmacyName);

      return true;
    } catch (e) {
      print("Erreur d'activation: $e");
      return false;
    }
  }

  // Pour déconnecter la borne (utile pour tes tests)
  Future<void> resetKiosk() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
  }
}
