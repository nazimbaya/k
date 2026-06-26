import 'package:flutter/material.dart';

class BorneBlockedScreen extends StatelessWidget {
  const BorneBlockedScreen({super.key});

  @override
  Widget build(BuildContext context) {
    // On utilise un fond blanc/neutre pour faire "Maintenance"
    return Scaffold(
      backgroundColor: Colors.white,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(50),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // Une belle image ou icône de maintenance
              Icon(Icons.settings_suggest, size: 100, color: Colors.grey[400]),
              const SizedBox(height: 30),

              const Text(
                "Borne momentanément indisponible",
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                  color: Colors.black87,
                ),
              ),
              const SizedBox(height: 20),

              const Text(
                "Une opération de maintenance est en cours sur ce terminal.\nMerci de vous adresser directement au comptoir pour vos demandes.",
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 18, color: Colors.grey, height: 1.5),
              ),

              const SizedBox(height: 60),

              // Petit logo Pharmakode en bas, discret
              const Text(
                "Pharmakode Systems",
                style: TextStyle(color: Colors.grey, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
