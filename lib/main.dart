import 'package:catalogue_borne/firebase_options.dart';
import 'package:catalogue_borne/screens/blocked_screen.dart';
import 'package:catalogue_borne/screens/setup_screen.dart';
import 'package:catalogue_borne/screens/home_screen.dart';
import 'package:catalogue_borne/widget/inactivity_wrapper.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

// --- KAPSUL TECH BRAND COLORS ---
const Color kTechBlue = Color(0xFF12177B);
const Color kInnovationPink = Color(0xFFFE63EF);
const Color kPrecisionWhite = Color(0xFFEDEDED);
const Color kSimplicityBlack = Color(0xFF000000);

// 👇 VARIABLE GLOBALE POUR LE MODE PRODUCTION
const bool kProductionMode = true;

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // --- CONFIGURATION SPECIFIQUE WINDOWS (Mode Kiosque 43") ---
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
    await windowManager.ensureInitialized();

    WindowOptions windowOptions = const WindowOptions(
      // Résolution 4K Portrait
      size: Size(2160, 3840),
      center: true,
      backgroundColor: Colors.white,
      skipTaskbar: true,
      titleBarStyle: TitleBarStyle.hidden,
      alwaysOnTop: true,
    );

    await windowManager.waitUntilReadyToShow(windowOptions, () async {
      await windowManager.show();
      await windowManager.focus();
      await windowManager.setFullScreen(true);

      // Bloque la fermeture via la croix (alt+f4 reste possible sauf si intercepté)
      if (kProductionMode) {
        await windowManager.setPreventClose(true);
      }
    });
  }

  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  WakelockPlus.enable();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);

  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

  try {
    await FirebaseAppCheck.instance.activate(
      androidProvider: kReleaseMode
          ? AndroidProvider.playIntegrity
          : AndroidProvider.debug,
      webProvider: ReCaptchaV3Provider(
        '6Leta0wsAAAAABTz7FWH1RGxPjGPsW2yr16mehJd',
      ),
    );
  } catch (e) {
    debugPrint("⚠️ App Check non activé : $e");
  }

  FirebaseFirestore.instance.settings = const Settings(
    persistenceEnabled: true,
    cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
  );

  final prefs = await SharedPreferences.getInstance();
  final savedId = prefs.getString('pharmacist_id');
  final savedColorHex = prefs.getString('cached_primary_color');

  runApp(BorneApp(clientId: savedId, initialColorHex: savedColorHex));
}

class BorneApp extends StatefulWidget {
  final String? clientId;
  final String? initialColorHex;

  const BorneApp({super.key, this.clientId, this.initialColorHex});

  @override
  State<BorneApp> createState() => _BorneAppState();
}

class _BorneAppState extends State<BorneApp> {
  late Color _currentColor;
  bool _isExitDialogOpen = false;

  @override
  void initState() {
    super.initState();
    _currentColor = _hexToColor(widget.initialColorHex);
  }

  Color _hexToColor(String? hex) {
    if (hex == null || hex.isEmpty) return kTechBlue;
    try {
      return Color(int.parse(hex.replaceFirst('#', '0xFF')));
    } catch (e) {
      return kTechBlue;
    }
  }

  Future<void> _updateColorCache(String hex) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString('cached_primary_color') != hex) {
      await prefs.setString('cached_primary_color', hex);
    }
  }

  Future<void> _confirmAndExit() async {
    if (_isExitDialogOpen) return;
    setState(() => _isExitDialogOpen = true);

    bool? shouldClose = await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            const Icon(
              Icons.warning_amber_rounded,
              color: Colors.orange,
              size: 30,
            ),
            const SizedBox(width: 10),
            const Text("Mode Maintenance"),
          ],
        ),
        content: const Text(
          "⚠️ Retour au bureau Windows ?\n\nAppuyez sur 'Fermer' pour quitter le mode Kiosque.",
          style: TextStyle(fontSize: 16),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(
              "ANNULER",
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              "FERMER L'APPLICATION",
              style: TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
    );

    setState(() => _isExitDialogOpen = false);

    if (shouldClose == true) {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
        await windowManager.destroy(); // Destroy est plus radical que close
      } else {
        SystemNavigator.pop();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // 👇 C'EST ICI QUE TOUT SE JOUE
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _confirmAndExit,
      },
      child: MouseRegion(
        // 🖱️ 1. CURSEUR INVISIBLE (Magie !)
        cursor: SystemMouseCursors.none,
        child: Focus(autofocus: true, child: _buildContent()),
      ),
    );
  }

  Widget _buildContent() {
    Widget content;

    if (widget.clientId == null) {
      content = _buildMaterialApp(_currentColor, const SetupScreen());
    } else {
      content = StreamBuilder<DocumentSnapshot>(
        stream: FirebaseFirestore.instance
            .collection('settings')
            .doc(widget.clientId)
            .snapshots(),
        builder: (context, snapshot) {
          if (snapshot.hasData && snapshot.data!.exists) {
            final data = snapshot.data!.data() as Map<String, dynamic>;
            if (data['primaryColor'] != null) {
              String newHex = data['primaryColor'];
              Color newColor = _hexToColor(newHex);
              if (newColor.value != _currentColor.value) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) {
                    setState(() => _currentColor = newColor);
                    _updateColorCache(newHex);
                  }
                });
              }
            }
          }
          return _buildMaterialApp(
            _currentColor,
            _buildStatusGuardian(widget.clientId!),
          );
        },
      );
    }

    return content;
  }

  Widget _buildStatusGuardian(String uid) {
    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance
          .collection('activations')
          .where('linkedUserId', isEqualTo: uid)
          .limit(1)
          .snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Scaffold(
            backgroundColor: kPrecisionWhite,
            body: Center(
              child: CircularProgressIndicator(color: _currentColor),
            ),
          );
        }

        if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
          return Stack(
            children: [
              HomeScreen(clientId: uid),
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: Container(
                  color: kInnovationPink,
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    "⚠️ ERROR: NO LICENSE",
                    style: GoogleFonts.montserrat(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ],
          );
        }

        final doc = snapshot.data!.docs.first;
        if (doc.get('isFrozen') ?? false) return const BorneBlockedScreen();

        return InactivityWrapper(child: HomeScreen(clientId: uid));
      },
    );
  }

  Widget _buildMaterialApp(Color primaryColor, Widget homeWidget) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Kapsul Tech',
      scrollBehavior: MyCustomScrollBehavior(),
      theme: ThemeData(
        useMaterial3: true,
        primaryColor: primaryColor,
        scaffoldBackgroundColor: kPrecisionWhite,
        colorScheme: ColorScheme.fromSeed(
          seedColor: primaryColor,
          primary: primaryColor,
          secondary: kInnovationPink,
          surface: Colors.white,
          background: kPrecisionWhite,
          onPrimary: Colors.white,
        ),
        textTheme: GoogleFonts.montserratTextTheme(Theme.of(context).textTheme),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: primaryColor,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
            textStyle: GoogleFonts.montserrat(
              fontWeight: FontWeight.bold,
              fontSize: 16,
            ),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none,
          ),
        ),
        cardTheme: CardThemeData(
          color: Colors.white,
          elevation: 4,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
        appBarTheme: AppBarTheme(
          backgroundColor: primaryColor,
          centerTitle: true,
          iconTheme: const IconThemeData(color: Colors.white),
          titleTextStyle: GoogleFonts.montserrat(
            color: Colors.white,
            fontSize: 20,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),

      // 🔒 2. LE WRAPPER DU BOUTON SECRET
      home: ExitButtonWrapper(onExit: _confirmAndExit, child: homeWidget),
    );
  }
}

// 👇 BOUTON SECRET EN HAUT A GAUCHE
// 👇 WIDGET BOUTON SECRET CORRIGÉ
class ExitButtonWrapper extends StatelessWidget {
  final Widget child;
  final VoidCallback onExit;

  const ExitButtonWrapper({
    super.key,
    required this.child,
    required this.onExit,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        // 1. L'application normale (en dessous)
        child,

        // 2. Le bouton secret (au dessus)
        Positioned(
          top: 0,
          left: 0,
          child: GestureDetector(
            // 👇 TRES IMPORTANT : Rend le widget "opaque" aux clics
            // Sans ça, le clic traverse le vide et va sur l'AppBar
            behavior: HitTestBehavior.opaque, 
            
            onLongPress: () {
              debugPrint("🔓 Menu Secret Activé");
              onExit();
            },
            child: Container(
              width: 100, 
              height: 100,
              
              // 👇 ASTUCE : Au lieu de 'transparent', on met une couleur
              // quasi-invisible (0.1% d'opacité).
              // Ça force Flutter à reconnaître qu'il y a quelque chose ici.
              color: Colors.black.withOpacity(0.001), 
              
              // ⚠️ PENDANT TES TESTS : Décommente la ligne ci-dessous (ROUGE)
              // pour être sûr de savoir où cliquer. Remets la ligne du dessus après.
              // color: Colors.red.withOpacity(0.5), 
            ),
          ),
        ),
      ],
    );
  }
}

class MyCustomScrollBehavior extends MaterialScrollBehavior {
  @override
  Set<PointerDeviceKind> get dragDevices => {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
  };
}
