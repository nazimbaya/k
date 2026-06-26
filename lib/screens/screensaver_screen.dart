import 'dart:async';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:carousel_slider/carousel_slider.dart';
import 'package:video_player/video_player.dart';

class ScreensaverScreen extends StatefulWidget {
  final VoidCallback onWakeUp;

  const ScreensaverScreen({super.key, required this.onWakeUp});

  @override
  State<ScreensaverScreen> createState() => _ScreensaverScreenState();
}

class _ScreensaverScreenState extends State<ScreensaverScreen> {
  final CarouselSliderController _carouselController =
      CarouselSliderController();
  List<QueryDocumentSnapshot> _slides = [];
  int _currentIndex = 0;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: widget.onWakeUp,
      behavior: HitTestBehavior.opaque,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: StreamBuilder<QuerySnapshot>(
          stream: FirebaseFirestore.instance
              .collection('ads')
              .where('isActive', isEqualTo: true)
              .snapshots(),
          builder: (context, snapshot) {
            if (!snapshot.hasData) {
              return const Center(
                child: CircularProgressIndicator(color: Colors.white),
              );
            }

            _slides = snapshot.data!.docs;

            if (_slides.isEmpty) return _buildDefaultScreensaver();

            // C'EST ICI QUE TOUT SE JOUE : LE STACK
            return Stack(
              fit: StackFit.expand,
              children: [
                // 1. COUCHE DU FOND : LE CARROUSEL (Vidéo / Image)
                CarouselSlider.builder(
                  carouselController: _carouselController,
                  itemCount: _slides.length,
                  options: CarouselOptions(
                    height: MediaQuery.of(context).size.height,
                    viewportFraction: 1.0,
                    autoPlay: false, // On gère le changement manuellement
                    enableInfiniteScroll: true,
                    scrollPhysics: const NeverScrollableScrollPhysics(),
                    onPageChanged: (index, reason) {
                      setState(() => _currentIndex = index);
                    },
                  ),
                  itemBuilder: (context, index, realIndex) {
                    final data = _slides[index].data() as Map<String, dynamic>;
                    final String url = data['imageUrl'];
                    final String type = data['type'] ?? 'image';
                    final int duration = data['duration'] ?? 10;

                    return SmartSlide(
                      url: url,
                      type: type,
                      duration: duration,
                      isActive: _currentIndex == index,
                      onFinished: () {
                        // Passe à la slide suivante quand fini
                        _carouselController.nextPage(
                          duration: const Duration(milliseconds: 800),
                          curve: Curves.easeInOut,
                        );
                      },
                    );
                  },
                ),

                // 2. COUCHE DU MILIEU : Ombre noire en bas (pour lisibilité du texte)
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  height: 200, // Hauteur du dégradé
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          Colors.black.withOpacity(0.8),
                        ],
                      ),
                    ),
                  ),
                ),

                // 3. COUCHE DU HAUT : Le Texte Clignotant
                const Positioned(
                  bottom: 50, // Positionné à 50px du bas
                  left: 0,
                  right: 0,
                  child: Center(child: BlinkingText()),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildDefaultScreensaver() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.touch_app, size: 80, color: Colors.white.withOpacity(0.5)),
          const SizedBox(height: 40),
          const BlinkingText(),
        ],
      ),
    );
  }
}

// --- SMART SLIDE (Gère Image Timer & Vidéo Player) ---
class SmartSlide extends StatefulWidget {
  final String url;
  final String type;
  final int duration;
  final bool isActive;
  final VoidCallback onFinished;

  const SmartSlide({
    super.key,
    required this.url,
    required this.type,
    required this.duration,
    required this.isActive,
    required this.onFinished,
  });

  @override
  State<SmartSlide> createState() => _SmartSlideState();
}

class _SmartSlideState extends State<SmartSlide> {
  VideoPlayerController? _videoController;
  Timer? _imageTimer;

  @override
  void initState() {
    super.initState();
    if (widget.isActive) _startPlaying();
  }

  @override
  void didUpdateWidget(SmartSlide oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      _startPlaying();
    }
    if (!widget.isActive && oldWidget.isActive) {
      _stopPlaying();
    }
  }

  @override
  void dispose() {
    _stopPlaying();
    super.dispose();
  }

  void _startPlaying() async {
    if (widget.type == 'video') {
      _videoController = VideoPlayerController.networkUrl(
        Uri.parse(widget.url),
      );
      await _videoController!.initialize();
      await _videoController!.play();
      // On s'assure que le son est coupé pour une borne (optionnel)
      await _videoController!.setVolume(0.0);
      setState(() {});

      _videoController!.addListener(() {
        if (_videoController!.value.position >=
            _videoController!.value.duration) {
          widget.onFinished();
        }
      });
    } else {
      _imageTimer = Timer(Duration(seconds: widget.duration), () {
        if (mounted) widget.onFinished();
      });
    }
  }

  void _stopPlaying() {
    _imageTimer?.cancel();
    _videoController?.dispose();
    _videoController = null;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.type == 'video') {
      if (_videoController != null && _videoController!.value.isInitialized) {
        return FittedBox(
          fit: BoxFit.cover,
          child: SizedBox(
            width: _videoController!.value.size.width,
            height: _videoController!.value.size.height,
            child: VideoPlayer(_videoController!),
          ),
        );
      } else {
        return const Center(
          child: CircularProgressIndicator(color: Colors.white),
        );
      }
    } else {
      return CachedNetworkImage(
        imageUrl: widget.url,
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
        errorWidget: (c, u, e) =>
            const Icon(Icons.broken_image, color: Colors.grey),
      );
    }
  }
}

// --- BLINKING TEXT ---
class BlinkingText extends StatefulWidget {
  const BlinkingText({super.key});
  @override
  State<BlinkingText> createState() => _BlinkingTextState();
}

class _BlinkingTextState extends State<BlinkingText>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 1),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _controller,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 15),
        decoration: BoxDecoration(
          border: Border.all(color: Colors.white, width: 2),
          borderRadius: BorderRadius.circular(50),
          color: Colors.black.withOpacity(0.3),
        ),
        child: const Text(
          "TOUCHER L'ÉCRAN POUR COMMENCER",
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Colors.white,
            fontSize: 18,
            fontWeight: FontWeight.bold,
            letterSpacing: 1.5,
          ),
        ),
      ),
    );
  }
}
