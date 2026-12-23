import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Résultat d'activation de la borne.
class KioskActivationResult {
  final String ownerId;
  final String activationCode;
  final bool authenticatedWithCustomToken;

  const KioskActivationResult({
    required this.ownerId,
    required this.activationCode,
    required this.authenticatedWithCustomToken,
  });
}

/// Service unifié d'activation, d'authentification Custom Token et de PIN maintenance.
class ActivationService {
  static const String keyPharmacistId = 'pharmacist_id';
  static const String keyActivationCode = 'activation_code';
  static const String keyCachedColor = 'cached_primary_color';
  static const String _legacyKeyClientId = 'client_id';
  static const String defaultFallbackPin = '0000';

  static const String functionsBaseUrl = String.fromEnvironment(
    'KAPSUL_FUNCTIONS_BASE_URL',
    defaultValue: 'https://europe-west1-forum-fd15c.cloudfunctions.net',
  );

  final FirebaseFirestore _db = FirebaseFirestore.instance;

  /// Migre silencieusement l'ancienne clé `client_id` vers `pharmacist_id` si nécessaire.
  Future<String?> getSavedOwnerId() async {
    final prefs = await SharedPreferences.getInstance();
    final current = prefs.getString(keyPharmacistId);
    if (current != null && current.isNotEmpty) return current;

    final legacy = prefs.getString(_legacyKeyClientId);
    if (legacy != null && legacy.isNotEmpty) {
      await prefs.setString(keyPharmacistId, legacy);
      await prefs.remove(_legacyKeyClientId);
      return legacy;
    }
    return null;
  }

  Future<String?> getSavedActivationCode() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(keyActivationCode);
  }

  /// Ré-authentifie silencieusement la borne au démarrage via Custom Token si elle possède un code.
  Future<void> ensureKioskAuthenticated() async {
    if (FirebaseAuth.instance.currentUser != null) return;
    final code = await getSavedActivationCode();
    if (code == null || code.isEmpty) return;
    try {
      await _exchangeCodeForCustomToken(code);
    } catch (e) {
      debugPrint('[AUTH] Re-authentification borne différée (hors ligne ou function non déployée): $e');
    }
  }

  /// Active la borne à partir du code XXXX-XXXX via la Cloud Function `activateKiosk`
  /// (avec fallback transitoire sur lecture directe tant que les Functions ne sont pas déployées).
  Future<KioskActivationResult> activateKioskCode(String rawCode) async {
    final code = rawCode.trim().toUpperCase();
    if (code.length != 9) {
      throw 'CODE_FORMAT_INVALID';
    }

    // 1. Voie sécurisée prioritaire : Cloud Function activateKiosk -> Custom Token cloisonné
    try {
      final tokenResult = await _exchangeCodeForCustomToken(code);
      await _persistActivation(tokenResult.ownerId, tokenResult.activationCode);
      return tokenResult;
    } on _EndpointNotDeployedException {
      debugPrint('[AUTH] Cloud Function activateKiosk non déployée : fallback lecture directe.');
    }

    // 2. Fallback transitoire pendant la migration (avant déploiement strict des firestore.rules)
    final docSnapshot = await _db
        .collection('activations')
        .doc(code)
        .get()
        .timeout(
          const Duration(seconds: 7),
          onTimeout: () => throw 'TIMEOUT_INTERNET',
        );

    if (!docSnapshot.exists) {
      throw 'CODE_INVALID';
    }

    final data = docSnapshot.data() ?? <String, dynamic>{};
    if (data['isFrozen'] == true) {
      throw 'LICENSE_FROZEN';
    }
    if (isLicenseDataExpired(data)) {
      throw 'LICENSE_EXPIRED';
    }
    final linkedUserId = data['linkedUserId']?.toString().trim();
    if (linkedUserId == null || linkedUserId.isEmpty) {
      throw 'CODE_NOT_ACTIVATED';
    }

    await _persistActivation(linkedUserId, code);
    return KioskActivationResult(
      ownerId: linkedUserId,
      activationCode: code,
      authenticatedWithCustomToken: false,
    );
  }

  Future<KioskActivationResult> _exchangeCodeForCustomToken(String code) async {
    final uri = Uri.parse('$functionsBaseUrl/activateKiosk');
    final response = await http
        .post(
          uri,
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({'code': code}),
        )
        .timeout(
          const Duration(seconds: 8),
          onTimeout: () => throw 'TIMEOUT_INTERNET',
        );

    if (response.statusCode == 404) {
      // Distingue un code introuvable renvoyé par notre JSON vs Cloud Function non déployée
      try {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        if (decoded['error'] == 'CODE_INVALID') {
          throw 'CODE_INVALID';
        }
      } catch (e) {
        if (e == 'CODE_INVALID') rethrow;
      }
      throw _EndpointNotDeployedException();
    }

    Map<String, dynamic> body;
    try {
      body = jsonDecode(response.body) as Map<String, dynamic>;
    } catch (_) {
      throw _EndpointNotDeployedException();
    }

    if (response.statusCode != 200) {
      throw (body['error'] ?? 'ACTIVATION_FAILED').toString();
    }

    final customToken = body['customToken']?.toString() ?? '';
    final ownerId = body['ownerId']?.toString() ?? '';
    final activationCode = body['activationCode']?.toString() ?? code;

    if (customToken.isEmpty || ownerId.isEmpty) {
      throw 'ACTIVATION_FAILED';
    }

    await FirebaseAuth.instance.signInWithCustomToken(customToken);
    return KioskActivationResult(
      ownerId: ownerId,
      activationCode: activationCode,
      authenticatedWithCustomToken: true,
    );
  }

  Future<void> _persistActivation(String ownerId, String code) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(keyPharmacistId, ownerId);
    await prefs.setString(keyActivationCode, code);
    await prefs.remove(_legacyKeyClientId);
  }

  /// Vérifie si une licence Firestore est expirée (champ expiresAt ou createdAt + 365j).
  static bool isLicenseDataExpired(Map<String, dynamic> data, {DateTime? now}) {
    final current = now ?? DateTime.now();
    final expiresAt = data['expiresAt'];
    if (expiresAt is Timestamp) {
      return current.isAfter(expiresAt.toDate());
    }
    final createdAt = data['createdAt'];
    if (createdAt is Timestamp) {
      return current.isAfter(createdAt.toDate().add(const Duration(days: 365)));
    }
    return false;
  }

  /// Hash SHA-256 pour le code PIN maintenance pharmacien (jamais stocké en clair).
  static String hashKioskPin(String pin) {
    final bytes = utf8.encode('kapsul_kiosk_pin_v1:${pin.trim()}');
    return sha256.convert(bytes).toString();
  }

  /// Vérifie le PIN saisi face au hash configuré (fallback "0000" uniquement si non configuré).
  static bool verifyKioskPin(String enteredPin, String? storedHash) {
    final clean = enteredPin.trim();
    if (clean.isEmpty) return false;
    if (storedHash == null || storedHash.trim().isEmpty) {
      return clean == defaultFallbackPin;
    }
    return hashKioskPin(clean) == storedHash.trim();
  }

  /// Réinitialise la borne et déconnecte la session Firebase Auth.
  Future<void> resetKiosk() async {
    try {
      await FirebaseAuth.instance.signOut();
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(keyPharmacistId);
    await prefs.remove(keyActivationCode);
    await prefs.remove(keyCachedColor);
    await prefs.remove(_legacyKeyClientId);
  }
}

class _EndpointNotDeployedException implements Exception {}
