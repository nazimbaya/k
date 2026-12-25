import 'dart:async';
import 'package:catalogue_borne/services/analytics_service.dart';
import 'package:catalogue_borne/services/catalog_service.dart';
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
  final CarouselSliderController _carouselController = CarouselSliderController();
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _adsStream;
  int _currentIndex = 0;

  @override
  void initState() {
    super.initState();
    _adsStream = FirebaseFirestore.instance
        .collection('ads')
        .where('isActive', isEqualTo: true)
        .snapshots();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: widget.onWakeUp,
      behavior: HitTestBehavior.opaque,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: _adsStream,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return _buildDefaultScreensaver();
            }
            if (!snapshot.hasData) {
              return const Center(
                child: CircularProgressIndicator(color: Colors.white),
              );
            }

            final now = DateTime.now();
            final slides = snapshot.data!.docs.where((doc) {
              final d = doc.data();
              final url = (d['imageUrl'] ?? '').toString().trim();
              if (url.isEmpty) return false;
              // Filtrage optionnel par dates de campagne DOOH
              if (d['startDate'] is Timestamp && now.isBefore((d['startDate'] as Timestamp).toDate())) {
                return false;
              }
              if (d['endDate'] is Timestamp && now.isAfter((d['endDate'] as Timestamp).toDate())) {
                return false;
              }
              return true;
            }).toList();

            if (slides.isEmpty) return _buildDefaultScreensaver();

            return Stack(
              fit: StackFit.expand,
              children: [
                CarouselSlider.builder(
                  carouselController: _carouselController,
                  itemCount: slides.length,
                  options: CarouselOptions(
                    height: MediaQuery.of(context).size.height,
                    viewportFraction: 1.0,
                    autoPlay: false,
                    enableInfiniteScroll: slides.length > 1,
                    scrollPhysics: const NeverScrollableScrollPhysics(),
                    onPageChanged: (index, reason) {
                      if (mounted) setState(() => _currentIndex = index);
                      final ownerId = CatalogService().boundOwnerId ?? '';
                      if (ownerId.isNotEmpty && index < slides.length) {
                        AnalyticsService().trackAdImpression(ownerId, slides[index].id);
                      }
                    },
                  ),
                  itemBuilder: (context, index, realIndex) {
                    final data = slides[index].data();
                    final String url = (data['imageUrl'] ?? '').toString().trim();
                    final String type = (data['type'] ?? 'image').toString();
                    final int duration = (data['duration'] is num)
                        ? (data['duration'] as num).toInt().clamp(3, 120)
                        : 10;

                    return SmartSlide(
                      url: url,
                      type: type,
                      duration: duration,
                      isActive: _currentIndex == index,
                      onFinished: () {
                        if (!mounted || slides.length <= 1) return;
                        _carouselController.nextPage(
                          duration: const Duration(milliseconds: 800),
                          curve: Curves.easeInOut,
                        );
                      },
                    );
                  },
                ),
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  height: 200,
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
                const Positioned(
                  bottom: 50,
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
  bool _finishedDispatched = false;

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
    } else if (!widget.isActive && oldWidget.isActive) {
      _stopPlaying();
    }
  }

  @override
  void dispose() {
    _stopPlaying();
    super.dispose();
  }

  void _dispatchFinishedOnce() {
    if (_finishedDispatched || !mounted) return;
    _finishedDispatched = true;
    widget.onFinished();
  }

  Future<void> _startPlaying() async {
    _stopPlaying();
    _finishedDispatched = false;

    if (widget.type == 'video') {
      final controller = VideoPlayerController.networkUrl(Uri.parse(widget.url));
      _videoController = controller;
      try {
        await controller.initialize();
        if (!mounted || _videoController != controller) {
          await controller.dispose();
          return;
        }
        await controller.setVolume(0.0);
        await controller.play();
        if (!mounted) return;
        setState(() {});

        controller.addListener(() {
          final val = controller.value;
          if (val.isInitialized &&
              val.duration > Duration.zero &&
              val.position >= val.duration) {
            _dispatchFinishedOnce();
          }
        });
      } catch (e) {
        debugPrint('[SCREENSAVER] Erreur lecture vidéo : $e');
        _imageTimer = Timer(Duration(seconds: widget.duration), _dispatchFinishedOnce);
      }
    } else {
      _imageTimer = Timer(Duration(seconds: widget.duration), _dispatchFinishedOnce);
    }
  }

  void _stopPlaying() {
    _imageTimer?.cancel();
    _imageTimer = null;
    final old = _videoController;
    _videoController = null;
    old?.dispose();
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
      }
      return const Center(
        child: CircularProgressIndicator(color: Colors.white),
      );
    }

    return CachedNetworkImage(
      imageUrl: widget.url,
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      errorWidget: (c, u, e) => const Icon(Icons.broken_image, color: Colors.grey),
    );
  }
}

class BlinkingText extends StatefulWidget {
  const BlinkingText({super.key});
  @override
  State<BlinkingText> createState() => _BlinkingTextState();
}

class _BlinkingTextState extends State<BlinkingText> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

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
          style: const TextStyle(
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
