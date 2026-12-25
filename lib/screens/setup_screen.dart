import 'package:catalogue_borne/services/activation_service.dart';
import 'package:catalogue_borne/widget/custom_keyboard.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'home_screen.dart';

class SetupScreen extends StatefulWidget {
  /// Callback recommandé permettant à BorneApp d'activer le gardien de licence et InactivityWrapper.
  final void Function(String ownerId)? onActivated;

  const SetupScreen({super.key, this.onActivated});

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final TextEditingController _codeController = TextEditingController();
  final ActivationService _activationService = ActivationService();
  bool _isLoading = false;
  String? _errorMessage;
  bool _showKeyboard = false;
  IconData _errorIcon = Icons.error_outline;

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  String _formatCode(String text) {
    text = text.replaceAll(RegExp(r'[-\s]'), '').toUpperCase();
    if (text.length > 8) {
      text = text.substring(0, 8);
    }
    if (text.length > 4) {
      return '${text.substring(0, 4)}-${text.substring(4)}';
    }
    return text;
  }

  Future<void> _verifyAndLinkCode() async {
    final code = _codeController.text.trim().toUpperCase();

    if (code.length != 9) {
      setState(() {
        _errorMessage = "Le code doit contenir 8 caractères (ex: ABCD-EFGH)";
        _errorIcon = Icons.edit_note_rounded;
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final result = await _activationService.activateKioskCode(code);

      if (!mounted) return;
      if (widget.onActivated != null) {
        widget.onActivated!(result.ownerId);
      } else {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(builder: (_) => HomeScreen(clientId: result.ownerId)),
        );
      }
    } on FirebaseException catch (e) {
      if (e.code == 'unavailable' ||
          e.message?.contains('offline') == true ||
          e.message?.contains('network') == true) {
        setState(() {
          _errorMessage =
              "Connexion Internet requise : impossible de vérifier la clé d'activation sans réseau.";
          _errorIcon = Icons.wifi_off_rounded;
        });
      } else {
        setState(() {
          _errorMessage = "Erreur serveur Firebase : ${e.message}";
          _errorIcon = Icons.cloud_off_rounded;
        });
      }
    } catch (e) {
      switch (e.toString()) {
        case 'TIMEOUT_INTERNET':
          setState(() {
            _errorMessage =
                "Connexion Internet trop lente ou absente. Veuillez vérifier votre réseau puis réessayer.";
            _errorIcon = Icons.wifi_off_rounded;
          });
          break;
        case 'CODE_INVALID':
          setState(() {
            _errorMessage =
                "Clé d'activation invalide : vérifiez la clé dans votre espace Apotech Manager.";
            _errorIcon = Icons.vpn_key_off_rounded;
          });
          break;
        case 'CODE_NOT_ACTIVATED':
          setState(() {
            _errorMessage =
                "Clé non configurée : ce code n'est pas encore associé à un compte pharmacien.";
            _errorIcon = Icons.no_accounts_rounded;
          });
          break;
        case 'LICENSE_FROZEN':
          setState(() {
            _errorMessage = "Licence suspendue : veuillez contacter le support Apotech.";
            _errorIcon = Icons.lock_outline_rounded;
          });
          break;
        case 'LICENSE_EXPIRED':
          setState(() {
            _errorMessage = "Licence expirée : veuillez renouveler votre abonnement.";
            _errorIcon = Icons.timer_off_outlined;
          });
          break;
        default:
          setState(() {
            _errorMessage = "Erreur d'activation : $e";
            _errorIcon = Icons.error_outline;
          });
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final primaryColor = Theme.of(context).primaryColor;

    return Scaffold(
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
                    HSLColor.fromColor(primaryColor).withLightness(0.4).toColor(),
                  ],
                ),
              ),
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 50, horizontal: 40),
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
                          style: TextStyle(color: Colors.grey[600], fontSize: 16),
                        ),
                        const SizedBox(height: 40),
                        TextField(
                          controller: _codeController,
                          textAlign: TextAlign.center,
                          maxLength: 9,
                          readOnly: true,
                          showCursor: true,
                          onTap: () => setState(() => _showKeyboard = true),
                          style: const TextStyle(
                            fontSize: 32,
                            letterSpacing: 8,
                            fontWeight: FontWeight.bold,
                            color: Colors.black87,
                          ),
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9-]')),
                            CodeFormatter(),
                          ],
                          decoration: InputDecoration(
                            counterText: '',
                            hintText: "ABCD-EFGH",
                            hintStyle: TextStyle(color: Colors.grey[300], letterSpacing: 6),
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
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
                                  Icon(_errorIcon, color: Colors.red.shade700, size: 24),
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
          if (_showKeyboard)
            CustomKeyboard(
              controller: _codeController,
              primaryColor: primaryColor,
              onClose: () => setState(() => _showKeyboard = false),
              onChange: (text) {
                final formatted = _formatCode(text);
                _codeController.value = TextEditingValue(
                  text: formatted,
                  selection: TextSelection.collapsed(offset: formatted.length),
                );
                setState(() => _errorMessage = null);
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
