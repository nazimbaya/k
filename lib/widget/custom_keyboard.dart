import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

class CustomKeyboard extends StatelessWidget {
  final TextEditingController controller;
  final Function(String) onChange; // Pour mettre à jour la recherche
  final VoidCallback onClose;
  final Color primaryColor;

  const CustomKeyboard({
    super.key,
    required this.controller,
    required this.onChange,
    required this.onClose,
    required this.primaryColor,
  });

  @override
  Widget build(BuildContext context) {
    // 1. DÉTECTION DE LA TAILLE DE L'ÉCRAN
    // On regarde si on est sur un "grand écran" (> 600px de large)
    double screenWidth = MediaQuery.of(context).size.width;
    bool isKiosk = screenWidth > 600;

    // 2. CONFIGURATION DYNAMIQUE
    // Sur la borne, les touches sont plus hautes et le texte plus gros
    double keyHeight = isKiosk ? 85.0 : 52.0;
    double keyFontSize = isKiosk ? 32.0 : 20.0;
    double keySpacing = isKiosk ? 6.0 : 3.0;

    final keys = [
      ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0'],
      ['A', 'Z', 'E', 'R', 'T', 'Y', 'U', 'I', 'O', 'P'],
      ['Q', 'S', 'D', 'F', 'G', 'H', 'J', 'K', 'L', 'M'],
      ['W', 'X', 'C', 'V', 'B', 'N', 'SPACE', 'BACK'],
    ];

    return Container(
      color: Colors.grey[200],
      padding: EdgeInsets.fromLTRB(
        10,
        5,
        10,
        isKiosk ? 40 : 10,
      ), // Padding bas plus grand sur borne
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // BOUTON MASQUER
          Container(
            alignment: Alignment.centerRight,
            padding: const EdgeInsets.only(bottom: 10),
            child: TextButton.icon(
              onPressed: onClose,
              icon: Icon(
                Icons.keyboard_hide_rounded,
                color: primaryColor,
                size: isKiosk ? 30 : 24,
              ),
              label: Text(
                "MASQUER",
                style: GoogleFonts.montserrat(
                  fontWeight: FontWeight.bold,
                  color: primaryColor,
                  fontSize: isKiosk ? 18 : 14,
                ),
              ),
              style: TextButton.styleFrom(
                backgroundColor: Colors.white,
                padding: EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: isKiosk ? 15 : 8,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
            ),
          ),

          // GÉNÉRATION DES LIGNES
          ...keys.map((row) {
            return Padding(
              padding: EdgeInsets.only(bottom: keySpacing * 2),
              child: Row(
                children: row.map((key) {
                  return _buildKey(
                    key,
                    context,
                    height: keyHeight,
                    fontSize: keyFontSize,
                    spacing: keySpacing,
                  );
                }).toList(),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildKey(
    String key,
    BuildContext context, {
    required double height,
    required double fontSize,
    required double spacing,
  }) {
    bool isSpace = key == 'SPACE';
    bool isBack = key == 'BACK';

    // 3. LOGIQUE DES PROPORTIONS (FLEX)
    // Les lignes 1, 2, 3 ont 10 touches. Total Flex = 10.
    // La ligne 4 a 6 lettres + ESPACE + RETOUR.
    // Pour que ça s'aligne bien, il faut que le total fasse 10 aussi.
    // 6 lettres (6) + Espace (2.5) + Retour (1.5) = 10.

    int flexValue = 10; // Touche standard (x1.0)
    if (isSpace) flexValue = 25; // Espace (x2.5)
    if (isBack) flexValue = 15; // Retour (x1.5)

    return Expanded(
      flex: flexValue,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: spacing),
        child: Material(
          color: isBack ? const Color(0xFFFFEBEB) : Colors.white,
          elevation: 2,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => _handleKeyPress(key),
            splashColor: primaryColor.withOpacity(0.2),
            child: Container(
              height: height, // Hauteur dynamique
              alignment: Alignment.center,
              child: _getKeyContent(key, isBack, isSpace, fontSize),
            ),
          ),
        ),
      ),
    );
  }

  Widget _getKeyContent(
    String key,
    bool isBack,
    bool isSpace,
    double fontSize,
  ) {
    if (isBack) {
      return Icon(
        Icons.backspace_rounded,
        color: Colors.red[400],
        size: fontSize * 1.2,
      );
    }
    if (isSpace) {
      return Icon(
        Icons.space_bar_rounded,
        color: Colors.grey[600],
        size: fontSize * 1.2,
      );
    }

    return Text(
      key,
      style: GoogleFonts.montserrat(
        fontSize: fontSize,
        fontWeight: FontWeight.bold,
        color: Colors.black87,
      ),
    );
  }

  void _handleKeyPress(String key) {
    String text = controller.text;
    TextSelection selection = controller.selection;

    // Calcul de la position du curseur
    int start = selection.isValid ? selection.start : text.length;
    int end = selection.isValid ? selection.end : text.length;

    if (key == 'BACK') {
      if (start > 0 || end > start) {
        // Si on a sélectionné du texte, on efface la sélection
        // Sinon on efface le caractère avant le curseur
        int deleteStart = (start == end) ? start - 1 : start;
        String newText = text.substring(0, deleteStart) + text.substring(end);

        controller.value = TextEditingValue(
          text: newText,
          selection: TextSelection.collapsed(offset: deleteStart),
        );
      }
    } else {
      String valueToAdd = key == 'SPACE' ? ' ' : key;
      String newText =
          text.substring(0, start) + valueToAdd + text.substring(end);

      controller.value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(offset: start + 1),
      );
    }

    // Déclenche la mise à jour de la recherche
    onChange(controller.text);
  }
}
