import 'package:catalogue_borne/firebase_options.dart';
import 'package:catalogue_borne/screens/blocked_screen.dart';
import 'package:catalogue_borne/screens/home_screen.dart';
import 'package:catalogue_borne/screens/setup_screen.dart';
import 'package:catalogue_borne/services/activation_service.dart';
import 'package:catalogue_borne/services/catalog_service.dart';
import 'package:catalogue_borne/services/panier_service.dart';
import 'package:catalogue_borne/services/sound_service.dart';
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

// ═══════════════════════════════════════════════════════════════
// KAPSUL TECH - OPTIMISÉ TOTEM 43" WINDOWS 4K PORTRAIT
// ═══════════════════════════════════════════════════════════════

const Color kTechBlue = Color(0xFF12177B);
const Color kInnovationPink = Color(0xFFFE63EF);
const Color kPrecisionWhite = Color(0xFFEDEDED);
const Color kSimplicityBlack = Color(0xFF000000);
const Color kErrorRed = Color(0xFFE53935);

const bool kProductionMode = bool.fromEnvironment('KAPSUL_PROD_KIOSK', defaultValue: true);
const Size kTotemResolution = Size(2160, 3840);
const double kTotemScaleFactor = 1.6;

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SoundService().init();

  // ═══════════════════════════════════════════════════════════
  // CONFIGURATION WINDOWS TOTEM 43" (Mode Kiosque verrouillé en production)
  // ═══════════════════════════════════════════════════════════
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
    await windowManager.ensureInitialized();

    final windowOptions = WindowOptions(
      size: kTotemResolution,
      center: true,
      backgroundColor: Colors.black,
      skipTaskbar: kProductionMode,
      alwaysOnTop: kProductionMode,
      fullScreen: kProductionMode,
    );

    await windowManager.waitUntilReadyToShow(windowOptions, () async {
      await windowManager.show();
      await windowManager.focus();
      await windowManager.setFullScreen(kProductionMode);
      await windowManager.setResizable(!kProductionMode);
      await windowManager.setMinimizable(!kProductionMode);
      await windowManager.setMaximizable(!kProductionMode);
      await windowManager.setPreventClose(kProductionMode);
      await windowManager.setSkipTaskbar(kProductionMode);
    });
  }

  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  WakelockPlus.enable();

  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

  if (kIsWeb || defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS) {
    try {
      await FirebaseAppCheck.instance.activate(
        androidProvider: kReleaseMode ? AndroidProvider.playIntegrity : AndroidProvider.debug,
        webProvider: ReCaptchaV3Provider('6Leta0wsAAAAABTz7FWH1RGxPjGPsW2yr16mehJd'),
      );
    } catch (e) {
      debugPrint('⚠️ App Check non activé : $e');
    }
  }

  FirebaseFirestore.instance.settings = const Settings(
    persistenceEnabled: true,
    cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
  );

  final activationService = ActivationService();
  final savedId = await activationService.getSavedOwnerId();
  if (savedId != null) {
    await activationService.ensureKioskAuthenticated();
  }

  final prefs = await SharedPreferences.getInstance();
  final savedColorHex = prefs.getString(ActivationService.keyCachedColor);

  runApp(BorneApp(clientId: savedId, initialColorHex: savedColorHex));
}

// ═══════════════════════════════════════════════════════════════
// BORNE APP
// ═══════════════════════════════════════════════════════════════
class BorneApp extends StatefulWidget {
  final String? clientId;
  final String? initialColorHex;

  const BorneApp({super.key, this.clientId, this.initialColorHex});

  @override
  State<BorneApp> createState() => _BorneAppState();
}

class _BorneAppState extends State<BorneApp> {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  final ActivationService _activationService = ActivationService();

  String? _clientId;
  late Color _currentColor;
  String? _kioskPinHash;
  bool _isMaintenanceDialogOpen = false;

  // Streams conservés dans le State (évite la recréation à chaque build())
  Stream<DocumentSnapshot<Map<String, dynamic>>>? _settingsStream;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _licenseStream;

  @override
  void initState() {
    super.initState();
    _clientId = widget.clientId;
    _currentColor = _hexToColor(widget.initialColorHex);
    _bindClientStreams(_clientId);
  }

  void _bindClientStreams(String? uid) {
    if (uid == null || uid.isEmpty) {
      _settingsStream = null;
      _licenseStream = null;
      _kioskPinHash = null;
      return;
    }
    _settingsStream = FirebaseFirestore.instance.collection('settings').doc(uid).snapshots();
    _licenseStream = FirebaseFirestore.instance
        .collection('activations')
        .where('linkedUserId', isEqualTo: uid)
        .limit(1)
        .snapshots();
  }

  void _onKioskActivated(String ownerId) {
    setState(() {
      _clientId = ownerId;
      _bindClientStreams(ownerId);
    });
  }

  Future<void> _resetAndDisconnectKiosk() async {
    CartService().clearCart();
    CatalogService().clear();
    await _activationService.resetKiosk();
    if (!mounted) return;
    setState(() {
      _clientId = null;
      _bindClientStreams(null);
    });
    _navigatorKey.currentState?.popUntil((route) => route.isFirst);
  }

  Color _hexToColor(String? hex) {
    if (hex == null || hex.isEmpty) return kTechBlue;
    try {
      String cleaned = hex.replaceFirst('#', '').trim();
      if (cleaned.length == 6) cleaned = 'FF$cleaned';
      return Color(int.parse(cleaned, radix: 16));
    } catch (_) {
      return kTechBlue;
    }
  }

  Future<void> _updateColorCache(String hex) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(ActivationService.keyCachedColor) != hex) {
      await prefs.setString(ActivationService.keyCachedColor, hex);
    }
  }

  // ═══════════════════════════════════════════════════════════
  // MENU MAINTENANCE SÉCURISÉ PAR CODE PIN PHARMACIEN
  // ═══════════════════════════════════════════════════════════
  Future<void> _openMaintenanceMenu() async {
    if (_isMaintenanceDialogOpen) return;
    final navContext = _navigatorKey.currentContext;
    if (navContext == null) return;

    setState(() => _isMaintenanceDialogOpen = true);
    final pinController = TextEditingController();
    String? pinError;

    try {
      final String? action = await showDialog<String>(
        context: navContext,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(
          builder: (dialogCtx, setDialogState) => AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
            title: Row(
              children: [
                const Icon(Icons.admin_panel_settings_rounded, color: Colors.orange, size: 42),
                const SizedBox(width: 16),
                Text(
                  "Mode Maintenance",
                  style: GoogleFonts.montserrat(fontSize: 28, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            content: SizedBox(
              width: 520,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    "Saisissez le code PIN pharmacien pour quitter ou dissocier la borne.",
                    style: GoogleFonts.montserrat(fontSize: 18, color: Colors.black87),
                  ),
                  if (_kioskPinHash == null || _kioskPinHash!.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        "PIN par défaut : 0000 (configurez un PIN personnel dans Kapsul Manager).",
                        style: GoogleFonts.montserrat(fontSize: 14, color: Colors.orange.shade800),
                      ),
                    ),
                  const SizedBox(height: 20),
                  TextField(
                    controller: pinController,
                    obscureText: true,
                    autofocus: true,
                    keyboardType: TextInputType.number,
                    maxLength: 8,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    style: GoogleFonts.montserrat(fontSize: 26, letterSpacing: 6, fontWeight: FontWeight.bold),
                    decoration: InputDecoration(
                      labelText: "Code PIN",
                      counterText: '',
                      errorText: pinError,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, null),
                child: Text(
                  "ANNULER",
                  style: GoogleFonts.montserrat(fontWeight: FontWeight.bold, fontSize: 18, color: Colors.grey[700]),
                ),
              ),
              if (_clientId != null)
                OutlinedButton(
                  onPressed: () {
                    if (ActivationService.verifyKioskPin(pinController.text, _kioskPinHash)) {
                      Navigator.pop(ctx, 'logout');
                    } else {
                      setDialogState(() => pinError = "Code PIN incorrect");
                    }
                  },
                  child: Text(
                    "DISSOCIER BORNE",
                    style: GoogleFonts.montserrat(fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: kErrorRed,
                  padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: () {
                  if (ActivationService.verifyKioskPin(pinController.text, _kioskPinHash)) {
                    Navigator.pop(ctx, 'exit');
                  } else {
                    setDialogState(() => pinError = "Code PIN incorrect");
                  }
                },
                child: Text(
                  "FERMER L'APP",
                  style: GoogleFonts.montserrat(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18),
                ),
              ),
            ],
          ),
        ),
      );

      if (action == 'exit') {
        await _forceExit();
      } else if (action == 'logout') {
        await _resetAndDisconnectKiosk();
      }
    } finally {
      pinController.dispose();
      if (mounted) {
        setState(() => _isMaintenanceDialogOpen = false);
      }
    }
  }

  Future<void> _forceExit() async {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      await windowManager.setPreventClose(false);
      await windowManager.setAlwaysOnTop(false);
      await windowManager.setSkipTaskbar(false);
      await windowManager.setFullScreen(false);
      await windowManager.close();
      await Future.delayed(const Duration(milliseconds: 500));
      await windowManager.destroy();
    } else {
      SystemNavigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _openMaintenanceMenu,
        const SingleActivator(LogicalKeyboardKey.f11): () {},
      },
      child: Focus(
        autofocus: true,
        child: _buildContent(),
      ),
    );
  }

  Widget _buildContent() {
    if (_clientId == null || _settingsStream == null) {
      return _buildMaterialApp(
        _currentColor,
        SetupScreen(onActivated: _onKioskActivated),
      );
    }

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: _settingsStream,
      builder: (context, snapshot) {
        if (snapshot.hasData && snapshot.data!.exists) {
          final data = snapshot.data!.data() ?? <String, dynamic>{};
          _kioskPinHash = data['kioskPinHash']?.toString();
          final rawHex = data['primaryColor']?.toString();
          if (rawHex != null && rawHex.isNotEmpty) {
            final newColor = _hexToColor(rawHex);
            if (newColor.value != _currentColor.value) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) {
                  setState(() => _currentColor = newColor);
                  _updateColorCache(rawHex);
                }
              });
            }
          }
        }
        return _buildMaterialApp(
          _currentColor,
          _buildStatusGuardian(_clientId!),
        );
      },
    );
  }

  // ═══════════════════════════════════════════════════════════
  // GARDIEN DE LICENCE STRICT (Gel, Expiration, Absence)
  // ═══════════════════════════════════════════════════════════
  Widget _buildStatusGuardian(String uid) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _licenseStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Scaffold(
            backgroundColor: kPrecisionWhite,
            body: Center(
              child: SizedBox(
                width: 80,
                height: 80,
                child: CircularProgressIndicator(color: _currentColor, strokeWidth: 6),
              ),
            ),
          );
        }

        // En cas d'erreur réseau temporaire, ne bloque pas si l'activation locale existe déjà
        if (snapshot.hasError) {
          return InactivityWrapper(child: HomeScreen(clientId: uid));
        }

        if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
          // Si la réponse provient du serveur (pas d'un cache vide), licence révoquée -> blocage réel
          if (snapshot.hasData && !snapshot.data!.metadata.isFromCache) {
            return const BorneBlockedScreen();
          }
          return InactivityWrapper(child: HomeScreen(clientId: uid));
        }

        final data = snapshot.data!.docs.first.data();
        final bool isFrozen = data['isFrozen'] == true;
        final bool isExpired = ActivationService.isLicenseDataExpired(data);

        if (isFrozen || isExpired) {
          return const BorneBlockedScreen();
        }

        return InactivityWrapper(child: HomeScreen(clientId: uid));
      },
    );
  }

  // ═══════════════════════════════════════════════════════════
  // THEME MATERIAL ADAPTÉ 43"
  // ═══════════════════════════════════════════════════════════
  Widget _buildMaterialApp(Color primaryColor, Widget homeWidget) {
    final baseTextTheme = GoogleFonts.montserratTextTheme();

    return MaterialApp(
      navigatorKey: _navigatorKey,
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
          onPrimary: Colors.white,
        ),
        textTheme: baseTextTheme.copyWith(
          displayLarge: baseTextTheme.displayLarge?.copyWith(fontSize: 72 * kTotemScaleFactor),
          displayMedium: baseTextTheme.displayMedium?.copyWith(fontSize: 56 * kTotemScaleFactor),
          displaySmall: baseTextTheme.displaySmall?.copyWith(fontSize: 44 * kTotemScaleFactor),
          headlineLarge: baseTextTheme.headlineLarge?.copyWith(fontSize: 40 * kTotemScaleFactor),
          headlineMedium: baseTextTheme.headlineMedium?.copyWith(fontSize: 34 * kTotemScaleFactor),
          headlineSmall: baseTextTheme.headlineSmall?.copyWith(fontSize: 28 * kTotemScaleFactor),
          titleLarge: baseTextTheme.titleLarge?.copyWith(fontSize: 26 * kTotemScaleFactor),
          titleMedium: baseTextTheme.titleMedium?.copyWith(fontSize: 22 * kTotemScaleFactor),
          titleSmall: baseTextTheme.titleSmall?.copyWith(fontSize: 20 * kTotemScaleFactor),
          bodyLarge: baseTextTheme.bodyLarge?.copyWith(fontSize: 22 * kTotemScaleFactor),
          bodyMedium: baseTextTheme.bodyMedium?.copyWith(fontSize: 20 * kTotemScaleFactor),
          bodySmall: baseTextTheme.bodySmall?.copyWith(fontSize: 18 * kTotemScaleFactor),
          labelLarge: baseTextTheme.labelLarge?.copyWith(fontSize: 20 * kTotemScaleFactor),
          labelMedium: baseTextTheme.labelMedium?.copyWith(fontSize: 18 * kTotemScaleFactor),
          labelSmall: baseTextTheme.labelSmall?.copyWith(fontSize: 16 * kTotemScaleFactor),
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: primaryColor,
            foregroundColor: Colors.white,
            minimumSize: const Size(200, 80),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 48),
            textStyle: GoogleFonts.montserrat(fontWeight: FontWeight.bold, fontSize: 24),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          contentPadding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(20),
            borderSide: BorderSide.none,
          ),
          hintStyle: GoogleFonts.montserrat(fontSize: 22),
        ),
        cardTheme: CardThemeData(
          color: Colors.white,
          elevation: 6,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          margin: const EdgeInsets.all(16),
        ),
        appBarTheme: AppBarTheme(
          backgroundColor: primaryColor,
          centerTitle: true,
          toolbarHeight: 100,
          iconTheme: const IconThemeData(color: Colors.white, size: 32),
          titleTextStyle: GoogleFonts.montserrat(
            color: Colors.white,
            fontSize: 32,
            fontWeight: FontWeight.bold,
          ),
        ),
        iconTheme: const IconThemeData(size: 32),
      ),
      home: ExitButtonWrapper(onExit: _openMaintenanceMenu, child: homeWidget),
    );
  }
}

// ═══════════════════════════════════════════════════════════════
// ZONE SECRÈTE MAINTENANCE (Appui long coin supérieur gauche -> PIN)
// ═══════════════════════════════════════════════════════════════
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
        child,
        Positioned(
          top: 0,
          left: 0,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onLongPress: () {
              debugPrint("🔓 Menu Maintenance demandé (PIN requis)");
              onExit();
            },
            child: Container(
              width: 150,
              height: 150,
              color: Colors.transparent,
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
