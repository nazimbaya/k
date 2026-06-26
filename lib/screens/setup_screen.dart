import 'package:catalogue_borne/widget/custom_keyboard.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'home_screen.dart';

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final TextEditingController _codeController = TextEditingController();
  bool _isLoading = false;
  String? _errorMessage;

  // 👇 ETAT DU CLAVIER
  bool _showKeyboard = false;

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  String _formatCode(String text) {
    // Supprimer tous les tirets et espaces pour traiter le brut
    text = text.replaceAll(RegExp(r'[-\s]'), '').toUpperCase();

    // Limiter à 8 caractères
    if (text.length > 8) {
      text = text.substring(0, 8);
    }

    // Ajouter le tiret après les 4 premiers caractères
    if (text.length > 4) {
      return '${text.substring(0, 4)}-${text.substring(4)}';
    }

    return text;
  }

  Future<void> _verifyAndLinkCode() async {
    final code = _codeController.text.trim().toUpperCase();

    if (code.length != 9) {
      setState(() => _errorMessage = "Le code doit contenir 8 caractères");
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final docSnapshot = await FirebaseFirestore.instance
          .collection('activations')
          .doc(code)
          .get();

      if (!docSnapshot.exists) throw "Code introuvable.";

      final data = docSnapshot.data() as Map<String, dynamic>;
      final linkedUserId = data['linkedUserId'];

      if (linkedUserId == null) throw "Code non activé.";

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('pharmacist_id', linkedUserId);
      await prefs.setString('activation_code', code);

      if (mounted) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(builder: (_) => HomeScreen(clientId: linkedUserId)),
        );
      }
    } catch (e) {
      setState(() => _errorMessage = e.toString());
    } finally {
      setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final primaryColor = Theme.of(context).primaryColor;

    return Scaffold(
      // Utilisation d'une Column pour pousser le clavier en bas
      body: Column(
        children: [
          Expanded(
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    primaryColor,
                    HSLColor.fromColor(
                      primaryColor,
                    ).withLightness(0.4).toColor(),
                  ],
                ),
              ),
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      vertical: 50,
                      horizontal: 40,
                    ),
                    width: 550,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(24),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.15),
                          blurRadius: 30,
                          offset: const Offset(0, 10),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // LOGO
                        Container(
                          width: 130,
                          height: 130,
                          decoration: BoxDecoration(
                            color: primaryColor,
                            shape: BoxShape.circle,
                          ),
                          child: ClipOval(
                            child: Padding(
                              padding: const EdgeInsets.all(20.0),
                              child: Image.asset(
                                'assets/splash.png',
                                fit: BoxFit.contain,
                                errorBuilder: (c, e, s) => const Icon(
                                  Icons.local_pharmacy,
                                  color: Colors.white,
                                  size: 50,
                                ),
                              ),
                            ),
                          ),
                        ),

                        const SizedBox(height: 30),
                        const Text(
                          "Activation de la borne",
                          style: TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.bold,
                            color: Colors.black87,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          "Entrez le code unique fourni dans votre espace administrateur.",
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.grey[600],
                            fontSize: 16,
                          ),
                        ),
                        const SizedBox(height: 40),

                        // CHAMP DE TEXTE
                        TextField(
                          controller: _codeController,
                          textAlign: TextAlign.center,
                          maxLength: 9,
                          // 👇 MODIF 1 : Empêcher le clavier Windows
                          readOnly: true,
                          showCursor: true,
                          onTap: () {
                            setState(() => _showKeyboard = true);
                          },
                          // ----------------------------------------
                          style: const TextStyle(
                            fontSize: 32,
                            letterSpacing: 8,
                            fontWeight: FontWeight.bold,
                            color: Colors.black87,
                          ),
                          // On garde les formatters pour le cas où un clavier physique est branché
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(
                              RegExp(r'[A-Za-z0-9-]'),
                            ),
                            CodeFormatter(),
                          ],
                          decoration: InputDecoration(
                            counterText: '',
                            hintText: "ABCD-EFGH",
                            hintStyle: TextStyle(
                              color: Colors.grey[300],
                              letterSpacing: 6,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),

                        if (_errorMessage != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 20),
                            child: Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.red[50],
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.error_outline,
                                    color: Colors.red,
                                    size: 20,
                                  ),
                                  const SizedBox(width: 10),
                                  Flexible(
                                    child: Text(
                                      _errorMessage!,
                                      style: const TextStyle(
                                        color: Colors.red,
                                        fontWeight: FontWeight.bold,
                                      ),
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),

                        const SizedBox(height: 40),

                        // BOUTON
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton(
                            onPressed: _isLoading ? null : _verifyAndLinkCode,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: primaryColor,
                              side: BorderSide(color: primaryColor, width: 2),
                              padding: const EdgeInsets.symmetric(vertical: 16),
                            ),
                            child: _isLoading
                                ? CircularProgressIndicator(color: primaryColor)
                                : const Text(
                                    "ACTIVER LA BORNE",
                                    style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 1,
                                    ),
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

          // 👇 MODIF 2 : LE CLAVIER EN BAS
          if (_showKeyboard)
            CustomKeyboard(
              controller: _codeController,
              primaryColor: primaryColor,
              onClose: () {
                setState(() => _showKeyboard = false);
              },
              onChange: (text) {
                // Ici, on force le formatage (le tiret) même via le clavier tactile
                String formatted = _formatCode(text);

                // On met à jour le controller avec le texte formaté
                _codeController.value = TextEditingValue(
                  text: formatted,
                  selection: TextSelection.collapsed(offset: formatted.length),
                );

                setState(() => _errorMessage = null);

                // Si le code est complet, on lance la vérif automatiquement
                if (formatted.length == 9) {
                  // Optionnel : fermer le clavier ?
                  // setState(() => _showKeyboard = false);
                }
              },
            ),
        ],
      ),
    );
  }
}

class CodeFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    String text = newValue.text.replaceAll(RegExp(r'[-\s]'), '').toUpperCase();
    if (text.length > 8) text = text.substring(0, 8);
    String formatted = text;
    if (text.length > 4) {
      formatted = '${text.substring(0, 4)}-${text.substring(4)}';
    }
    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
  }
}
