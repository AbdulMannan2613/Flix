// FLIX - Stream Unlimited Movies & TV Shows
// Flutter + Firebase (Firestore) + Multi-Provider WebView Player

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:dio/dio.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';
import 'package:volume_controller/volume_controller.dart';
import 'package:webview_flutter/webview_flutter.dart';

// Light theme in the daytime (06:00-18:00), the original dark theme at night.
bool kLightMode = false;
bool computeLightMode() {
  final h = DateTime.now().hour;
  return h >= 6 && h < 18;
}
Color get kBg => kLightMode ? const Color(0xFFF4F6FA) : const Color(0xFF0B1220);
Color get kCard => kLightMode ? const Color(0xFFFFFFFF) : const Color(0xFF1A2436);
Color get kCard2 => kLightMode ? const Color(0xFFE3E8F1) : const Color(0xFF232F45);
Color get kText => kLightMode ? const Color(0xFF111827) : Colors.white;
Color get kSubText => kLightMode ? const Color(0xFF4B5563) : Colors.white70;
const Color kRed = Color(0xFFE11D2E);
const Color kBlue = Color(0xFF4A90E2);
const Color kGrey = Color(0xFF8A94A6);

const String kBuildTag = 'dev';
const String kRepo = 'AbdulMannan2613/Flix';
const String kUpiId = 'mannanbhaii@fam';
const String kUpiPayee = 'Flix';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  kLightMode = computeLightMode();
  // Keep decoded posters in memory much longer so they never blink away while scrolling / navigating.
  PaintingBinding.instance.imageCache.maximumSizeBytes = 300 << 20;
  PaintingBinding.instance.imageCache.maximumSize = 3000;
  try {
    await Firebase.initializeApp(
      options: const FirebaseOptions(
        apiKey: 'AIzaSyC12Na1MoINhZrpJjDVZqfmfyYkz96y65c',
        appId: '1:468956683510:android:501395842c28668757e0d7',
        messagingSenderId: '468956683510',
        projectId: 'flix-9a157',
        storageBucket: 'flix-9a157.firebasestorage.app',
      ),
    );
  } catch (_) {}
  await Lang.load();
  runApp(const FlixApp());
}

class UpdateChecker {
  static Future<({String tag, String apkUrl})?> fetchLatest() async {
    try {
      final res = await Dio().get('https://api.github.com/repos/$kRepo/releases/latest',
          options: Options(headers: {'Accept': 'application/vnd.github+json'}));
      final data = res.data as Map<String, dynamic>;
      final tag = (data['tag_name'] ?? '').toString();
      final assets = (data['assets'] as List?) ?? [];
      String apkUrl = '';
      for (final a in assets) {
        final m = Map<String, dynamic>.from(a as Map);
        if ((m['name'] ?? '').toString() == 'app-release.apk') {
          apkUrl = (m['browser_download_url'] ?? '').toString();
          break;
        }
      }
      if (tag.isEmpty || apkUrl.isEmpty) return null;
      return (tag: tag, apkUrl: apkUrl);
    } catch (_) {
      return null;
    }
  }

  static Future<void> checkAndPrompt(BuildContext context) async {
    if (kBuildTag == 'dev') return;
    final latest = await fetchLatest();
    if (latest == null || latest.tag == kBuildTag) return;
    final p = await SharedPreferences.getInstance();
    if (p.getString('dismissed_update_tag') == latest.tag) return;
    if (!context.mounted) return;
    final go = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: Text(Lang.t('newVersion')),
      content: Text(Lang.t('newVersionBody')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(Lang.t('later'))),
        ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: kRed, foregroundColor: Colors.white), onPressed: () => Navigator.pop(context, true), child: Text(Lang.t('downloadBtn'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
      ],
    ));
    if (go == true) {
      final uri = Uri.parse(latest.apkUrl);
      if (await canLaunchUrl(uri)) await launchUrl(uri, mode: LaunchMode.externalApplication);
    } else {
      await p.setString('dismissed_update_tag', latest.tag);
    }
  }
}

// ---------------- TMDB ----------------
const String kTmdbApiKey = '8c6fe697df81d39205f246a5b41ed3e4';
bool get kUseTmdb => kTmdbApiKey.isNotEmpty && kTmdbApiKey != 'YOUR_TMDB_API_KEY';

class Tmdb {
  static const _genres = {
    28: 'Action', 12: 'Adventure', 16: 'Animation', 35: 'Comedy',
    80: 'Crime', 99: 'Documentary', 18: 'Drama', 10751: 'Family',
    14: 'Fantasy', 36: 'History', 27: 'Horror', 10402: 'Music',
    9648: 'Mystery', 10749: 'Romance', 878: 'Science Fiction',
    10770: 'TV Movie', 53: 'Thriller', 10752: 'War', 37: 'Western',
    10759: 'Action & Adventure', 10762: 'Kids', 10763: 'News',
    10764: 'Reality', 10765: 'Sci-Fi & Fantasy', 10766: 'Soap',
    10767: 'Talk', 10768: 'War & Politics',
  };

  // TMDB has no "web series" flag. Soap / Talk / News / Reality / Kids shows are treated as TV Shows,
  // every other TV title (Drama, Crime, Thriller, ...) as a Web Series.
  static const _tvOnlyGenres = {10766, 10767, 10763, 10764, 10762};
  static bool _isWebSeries(List ids) => !ids.any((g) => _tvOnlyGenres.contains(g));

  static Movie _fromJson(Map<String, dynamic> j, bool trending, {bool hindiDubbed = false, bool isTv = false}) {
    final poster = (j['poster_path'] ?? '').toString();
    final backdrop = (j['backdrop_path'] ?? '').toString();
    final ids = (j['genre_ids'] as List?) ?? [];
    final cat = ids.isNotEmpty ? (_genres[ids.first] ?? 'Movie') : 'Movie';
    final rel = (j['release_date'] ?? j['first_air_date'] ?? '').toString();
    final year = int.tryParse(rel.length >= 4 ? rel.substring(0, 4) : '') ?? 2025;
    final lang = (j['original_language'] ?? '').toString().toUpperCase();
    return Movie(
      id: isTv ? 'tmdb_tv_${j['id']}' : 'tmdb_${j['id']}',
      title: (j['title'] ?? j['name'] ?? 'Untitled').toString(),
      description: (j['overview'] ?? '').toString(),
      category: cat,
      language: lang.isEmpty ? 'EN' : lang,
      posterUrl: poster.isEmpty ? (backdrop.isEmpty ? '' : 'https://image.tmdb.org/t/p/w342$backdrop') : 'https://image.tmdb.org/t/p/w342$poster',
      backdropUrl: backdrop.isEmpty ? '' : 'https://image.tmdb.org/t/p/w780$backdrop',
      videoUrl: '',
      type: isTv ? (_isWebSeries(ids) ? 'Web Series' : 'TV Show') : 'Movie',
      year: year,
      rating: ((j['vote_average'] ?? 7.0) as num).toDouble(),
      isTrending: trending,
      categories: [cat],
    );
  }

  static Dio _dio() => Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
      ));

  static bool _hasHindiVersion(Map<String, dynamic> hi, Map<String, dynamic>? en) {
    final hiOv = (hi['overview'] ?? '').toString().trim();
    final hiTitle = ((hi['title'] ?? hi['name']) ?? '').toString().trim();
    final enTitle = ((en?['title'] ?? en?['name']) ?? '').toString().trim();
    if (en == null) return hiOv.isNotEmpty;
    if (hiTitle.isNotEmpty && enTitle.isNotEmpty && hiTitle != enTitle) return true;
    if (hiOv.isEmpty) return false;
    return hiOv != (en['overview'] ?? '').toString().trim();
  }

  static Future<List<Map<String, dynamic>>> _list(
      Dio dio, String path, Map<String, dynamic> qp) async {
    try {
      final r = await dio.get(path, queryParameters: qp)
          .timeout(const Duration(seconds: 8));
      return ((r.data?['results'] as List?) ?? [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<List<Movie>> fetchTrendingAndPopular({int hindiPages = 6}) async {
    if (!kUseTmdb) return [];
    try {
      final dio = _dio();
      final lists = await Future.wait([
        for (var p = 1; p <= hindiPages; p++)
          _list(dio, 'https://api.themoviedb.org/3/discover/movie',
              {'api_key': kTmdbApiKey, 'language': 'en-US', 'with_original_language': 'hi', 'sort_by': 'popularity.desc', 'page': p}),
        _list(dio, 'https://api.themoviedb.org/3/movie/popular',
            {'api_key': kTmdbApiKey, 'language': 'hi-IN', 'page': 1}),
        _list(dio, 'https://api.themoviedb.org/3/movie/popular',
            {'api_key': kTmdbApiKey, 'language': 'en-US', 'page': 1}),
        for (var p = 1; p <= 2; p++)
          _list(dio, 'https://api.themoviedb.org/3/discover/movie',
              {'api_key': kTmdbApiKey, 'language': 'hi-IN', 'with_original_language': 'ko', 'sort_by': 'popularity.desc', 'page': p}),
        for (var p = 1; p <= 2; p++)
          _list(dio, 'https://api.themoviedb.org/3/discover/movie',
              {'api_key': kTmdbApiKey, 'language': 'en-US', 'with_original_language': 'ko', 'sort_by': 'popularity.desc', 'page': p}),
        for (var p = 1; p <= 2; p++)
          _list(dio, 'https://api.themoviedb.org/3/discover/tv',
              {'api_key': kTmdbApiKey, 'language': 'en-US', 'with_original_language': 'hi', 'sort_by': 'popularity.desc', 'page': p}),
        _list(dio, 'https://api.themoviedb.org/3/tv/popular',
            {'api_key': kTmdbApiKey, 'language': 'hi-IN', 'page': 1}),
        _list(dio, 'https://api.themoviedb.org/3/tv/popular',
            {'api_key': kTmdbApiKey, 'language': 'en-US', 'page': 1}),
        for (var p = 1; p <= 2; p++)
          _list(dio, 'https://api.themoviedb.org/3/discover/tv',
              {'api_key': kTmdbApiKey, 'language': 'hi-IN', 'with_original_language': 'ko', 'sort_by': 'popularity.desc', 'page': p}),
        for (var p = 1; p <= 2; p++)
          _list(dio, 'https://api.themoviedb.org/3/discover/tv',
              {'api_key': kTmdbApiKey, 'language': 'en-US', 'with_original_language': 'ko', 'sort_by': 'popularity.desc', 'page': p}),
      ]).timeout(const Duration(seconds: 15));
      final popularHi = lists[hindiPages];
      final popularEn = lists[hindiPages + 1];
      final hiById = <String, Map<String, dynamic>>{
        for (final m in popularHi) '${m['id']}': m,
      };
      final koMovieHi = lists.sublist(hindiPages + 2, hindiPages + 4).expand((e) => e).toList();
      final koMovieEn = lists.sublist(hindiPages + 4, hindiPages + 6).expand((e) => e).toList();
      final tvHi = lists.sublist(hindiPages + 6, hindiPages + 8).expand((e) => e).toList();
      final tvPopHi = lists[hindiPages + 8];
      final tvPopEn = lists[hindiPages + 9];
      final koTvHi = lists.sublist(hindiPages + 10, hindiPages + 12).expand((e) => e).toList();
      final koTvEn = lists.sublist(hindiPages + 12, hindiPages + 14).expand((e) => e).toList();
      final out = <Movie>[];
      final seen = <String>{};
      void addRaw(Map<String, dynamic> j, bool hindiDubbed, {bool isTv = false}) {
        final m = _fromJson(j, false, hindiDubbed: hindiDubbed, isTv: isTv);
        if (seen.add(m.id)) out.add(m);
      }
      for (var i = 0; i < hindiPages; i++) {
        for (final j in lists[i]) {
          addRaw(j, false);
        }
      }
      if (out.isEmpty) {
        final retry = await _list(dio, 'https://api.themoviedb.org/3/discover/movie',
            {'api_key': kTmdbApiKey, 'language': 'hi-IN', 'with_original_language': 'hi', 'sort_by': 'popularity.desc', 'page': 1});
        for (final j in retry) {
          addRaw(j, false);
        }
      }
      for (final j in popularEn) {
        if ((j['original_language'] ?? '').toString() == 'hi') {
          addRaw(j, false);
        } else if (_hasHindiVersion(hiById['${j['id']}'] ?? {}, j)) {
          addRaw(j, true);
        }
      }
      for (final j in tvHi) {
        addRaw(j, false, isTv: true);
      }
      final tvHiById = <String, Map<String, dynamic>>{
        for (final m in tvPopHi) '${m['id']}': m,
      };
      for (final j in tvPopEn) {
        if ((j['original_language'] ?? '').toString() == 'hi') {
          addRaw(j, false, isTv: true);
        } else if (_hasHindiVersion(tvHiById['${j['id']}'] ?? {}, j)) {
          addRaw(j, true, isTv: true);
        }
      }
      final koMovieHiById = <String, Map<String, dynamic>>{
        for (final m in koMovieHi) '${m['id']}': m,
      };
      for (final j in koMovieEn) {
        if (_hasHindiVersion(koMovieHiById['${j['id']}'] ?? {}, j)) {
          addRaw(j, true);
        }
      }
      final koTvHiById = <String, Map<String, dynamic>>{
        for (final m in koTvHi) '${m['id']}': m,
      };
      for (final j in koTvEn) {
        if (_hasHindiVersion(koTvHiById['${j['id']}'] ?? {}, j)) {
          addRaw(j, true, isTv: true);
        }
      }
      return out;
    } catch (_) {
      return [];
    }
  }

  // Big Indian catalogue (not "trending"): everything made in India, plus the main regional languages.
  static Future<List<Movie>> fetchIndiaCatalog() async {
    if (!kUseTmdb) return [];
    try {
      final dio = _dio();
      const b = 'https://api.themoviedb.org/3';
      Future<List<Map<String, dynamic>>> go(String path, Map<String, dynamic> extra) =>
          _list(dio, '$b/$path', {'api_key': kTmdbApiKey, 'language': 'en-US', 'sort_by': 'popularity.desc', 'vote_count.gte': 5, ...extra});
      final movieJobs = <Future<List<Map<String, dynamic>>>>[];
      final tvJobs = <Future<List<Map<String, dynamic>>>>[];
      for (var p = 1; p <= 4; p++) {
        movieJobs.add(go('discover/movie', {'with_origin_country': 'IN', 'page': p}));
        tvJobs.add(go('discover/tv', {'with_origin_country': 'IN', 'page': p}));
      }
      for (final l in const ['ta', 'te', 'ml', 'kn', 'bn', 'pa', 'mr']) {
        movieJobs.add(go('discover/movie', {'with_original_language': l}));
        tvJobs.add(go('discover/tv', {'with_original_language': l}));
      }
      final movieRes = await Future.wait(movieJobs);
      final tvRes = await Future.wait(tvJobs);
      final out = <Movie>[];
      final seen = <String>{};
      for (final list in movieRes) {
        for (final j in list) {
          if (seen.add('m${j['id']}')) out.add(_fromJson(j, false));
        }
      }
      for (final list in tvRes) {
        for (final j in list) {
          if (seen.add('t${j['id']}')) out.add(_fromJson(j, false, isTv: true));
        }
      }
      return out;
    } catch (_) {
      return [];
    }
  }

  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  // Today's trending + latest Hindi releases + what is hot on Indian OTT.
  // Non-Hindi titles are kept only when a Hindi version exists. Movies and series are interleaved.
  static Future<List<Movie>> fetchIndiaTrending() async {
    if (!kUseTmdb) return [];
    try {
      final dio = _dio();
      final now = DateTime.now();
      final today = _ymd(now);
      final since = _ymd(now.subtract(const Duration(days: 120)));
      final recent = _ymd(now.subtract(const Duration(days: 14)));
      const b = 'https://api.themoviedb.org/3';
      Map<String, dynamic> q(String lang, [Map<String, dynamic> extra = const {}]) =>
          {'api_key': kTmdbApiKey, 'language': lang, ...extra};
      const ott = {'watch_region': 'IN', 'with_watch_monetization_types': 'flatrate', 'sort_by': 'popularity.desc'};
      final r = await Future.wait([
        _list(dio, '$b/discover/movie', q('en-US', {'with_original_language': 'hi', 'primary_release_date.gte': since, 'primary_release_date.lte': today, 'sort_by': 'popularity.desc'})),
        _list(dio, '$b/discover/tv', q('en-US', {'with_original_language': 'hi', 'first_air_date.gte': since, 'first_air_date.lte': today, 'sort_by': 'popularity.desc'})),
        _list(dio, '$b/trending/movie/day', q('en-US')),
        _list(dio, '$b/trending/movie/day', q('hi-IN')),
        _list(dio, '$b/trending/tv/day', q('en-US')),
        _list(dio, '$b/trending/tv/day', q('hi-IN')),
        _list(dio, '$b/discover/movie', q('en-US', ott)),
        _list(dio, '$b/discover/movie', q('hi-IN', ott)),
        _list(dio, '$b/discover/tv', q('en-US', ott)),
        _list(dio, '$b/discover/tv', q('hi-IN', ott)),
        _list(dio, '$b/discover/tv', q('en-US', {'with_original_language': 'hi', 'with_genres': '10766|10764|10767|10762', 'air_date.gte': recent, 'air_date.lte': today, 'sort_by': 'popularity.desc'})),
      ]).timeout(const Duration(seconds: 15));
      List<Movie> pick(List<Map<String, dynamic>> en, List<Map<String, dynamic>> hi, bool isTv) {
        final hiById = <String, Map<String, dynamic>>{for (final m in hi) '${m['id']}': m};
        final out = <Movie>[];
        for (final j in en) {
          if ((j['original_language'] ?? '').toString() == 'hi') {
            out.add(_fromJson(j, true, isTv: isTv));
          } else if (_hasHindiVersion(hiById['${j['id']}'] ?? {}, j)) {
            out.add(_fromJson(j, true, hindiDubbed: true, isTv: isTv));
          }
        }
        return out;
      }
      final movies = <Movie>[
        for (final j in r[0]) _fromJson(j, true),
        ...pick(r[2], r[3], false),
        ...pick(r[6], r[7], false),
      ];
      final shows = <Movie>[
        for (final j in r[1]) _fromJson(j, true, isTv: true),
        for (final j in r[10]) _fromJson(j, true, isTv: true),
        ...pick(r[4], r[5], true),
        ...pick(r[8], r[9], true),
      ];
      final out = <Movie>[];
      final seen = <String>{};
      for (var i = 0; i < movies.length || i < shows.length; i++) {
        if (i < movies.length && seen.add(movies[i].id)) out.add(movies[i]);
        if (i < shows.length && seen.add(shows[i].id)) out.add(shows[i]);
      }
      return out;
    } catch (_) {
      return [];
    }
  }

  static Future<List<Movie>> searchMovies(String query) async {
    if (!kUseTmdb || query.trim().isEmpty) return [];
    try {
      final dio = _dio();
      final results = await Future.wait([
        dio.get('https://api.themoviedb.org/3/search/movie',
            queryParameters: {'api_key': kTmdbApiKey, 'language': 'hi-IN', 'query': query, 'page': 1, 'include_adult': false}),
        dio.get('https://api.themoviedb.org/3/search/movie',
            queryParameters: {'api_key': kTmdbApiKey, 'language': 'en-US', 'query': query, 'page': 1, 'include_adult': false}),
        dio.get('https://api.themoviedb.org/3/search/tv',
            queryParameters: {'api_key': kTmdbApiKey, 'language': 'hi-IN', 'query': query, 'page': 1, 'include_adult': false}),
        dio.get('https://api.themoviedb.org/3/search/tv',
            queryParameters: {'api_key': kTmdbApiKey, 'language': 'en-US', 'query': query, 'page': 1, 'include_adult': false}),
        dio.get('https://api.themoviedb.org/3/search/movie',
            queryParameters: {'api_key': kTmdbApiKey, 'language': 'en-US', 'query': query, 'page': 2, 'include_adult': false}),
        dio.get('https://api.themoviedb.org/3/search/tv',
            queryParameters: {'api_key': kTmdbApiKey, 'language': 'en-US', 'query': query, 'page': 2, 'include_adult': false}),
      ]).timeout(const Duration(seconds: 10));
      final hiById = <String, Map<String, dynamic>>{};
      for (final raw in ((results[0].data?['results'] as List?) ?? [])) {
        final m = Map<String, dynamic>.from(raw as Map);
        hiById['${m['id']}'] = m;
      }
      final tvHiById = <String, Map<String, dynamic>>{};
      for (final raw in ((results[2].data?['results'] as List?) ?? [])) {
        final m = Map<String, dynamic>.from(raw as Map);
        tvHiById['${m['id']}'] = m;
      }
      final out = <Movie>[];
      final seen = <String>{};
      for (final raw in ((results[1].data?['results'] as List?) ?? [])) {
        final j = Map<String, dynamic>.from(raw as Map);
        final dubbed = (j['original_language'] ?? '').toString() != 'hi' &&
            _hasHindiVersion(hiById['${j['id']}'] ?? {}, j);
        final m = _fromJson(j, false, hindiDubbed: dubbed);
        if (seen.add(m.id)) out.add(m);
      }
      for (final raw in ((results[3].data?['results'] as List?) ?? [])) {
        final j = Map<String, dynamic>.from(raw as Map);
        final dubbed = (j['original_language'] ?? '').toString() != 'hi' &&
            _hasHindiVersion(tvHiById['${j['id']}'] ?? {}, j);
        final m = _fromJson(j, false, hindiDubbed: dubbed, isTv: true);
        if (seen.add(m.id)) out.add(m);
      }
      for (final raw in ((results[0].data?['results'] as List?) ?? [])) {
        final j = Map<String, dynamic>.from(raw as Map);
        final m = _fromJson(j, false);
        if (seen.add(m.id)) out.add(m);
      }
      for (final raw in ((results[2].data?['results'] as List?) ?? [])) {
        final j = Map<String, dynamic>.from(raw as Map);
        final m = _fromJson(j, false, isTv: true);
        if (seen.add(m.id)) out.add(m);
      }
      for (final raw in ((results[4].data?['results'] as List?) ?? [])) {
        final j = Map<String, dynamic>.from(raw as Map);
        final m = _fromJson(j, false);
        if (seen.add(m.id)) out.add(m);
      }
      for (final raw in ((results[5].data?['results'] as List?) ?? [])) {
        final j = Map<String, dynamic>.from(raw as Map);
        final m = _fromJson(j, false, isTv: true);
        if (seen.add(m.id)) out.add(m);
      }
      return out;
    } catch (_) {
      return [];
    }
  }
}

// ---------------- MULTI-PROVIDER HELPER ----------------
class NexStreamHelper {
  // Sab 4 servers add kiye hain
  static const List<String> providerNames = [
    'VidSrc.to', 
    'VidSrc.xyz',  
    'Vidlink.pro', 
    'VidFast', 
  ];

  static bool canPlay(Movie movie) =>
      movie.id.startsWith('tmdb_') && movie.videoUrl.isEmpty;

  static String? _tmdbId(Movie movie) {
    final raw = movie.id;
    if (raw.startsWith('tmdb_tv_')) return raw.replaceFirst('tmdb_tv_', '');
    if (raw.startsWith('tmdb_')) return raw.replaceFirst('tmdb_', '');
    return null;
  }

  static String buildEmbedUrl(Movie movie, {int providerIndex = 0, int episodeIndex = 0, int season = 1, int startSeconds = 0}) {
    final id = _tmdbId(movie);
    if (id == null) return '';
    
    final ep = episodeIndex + 1;
    final isTv = movie.type == 'TV Show' || movie.type == 'Web Series';
    final timeParam = startSeconds > 0 ? '&t=$startSeconds' : '';

    // Server 1: VidSrc.to
    if (providerIndex == 0) {
      if (isTv) return 'https://vidsrc.to/embed/tv/$id/$season/$ep';
      return 'https://vidsrc.to/embed/movie/$id$timeParam';
    }
    
    // Server 2: VidSrc.xyz
    if (providerIndex == 1) {
      if (isTv) return 'https://vidsrc.xyz/embed/tv?tmdb=$id&season=$season&episode=$ep';
      return 'https://vidsrc.xyz/embed/movie?tmdb=$id$timeParam';
    }
    
    // Server 3: VidLink.pro
    if (providerIndex == 7) {
      if (isTv) return 'https://vidlink.pro/tv/$id/$season/$ep?autoplay=true${startSeconds > 0 ? '&t=$startSeconds' : ''}';
      return 'https://vidlink.pro/movie/$id?autoplay=true${startSeconds > 0 ? '&t=$startSeconds' : ''}';
    }
    
    // Server 4: VidFast
    if (providerIndex == 5) {
      if (isTv) return 'https://vidfast.pro/tv/$id/$season/$ep';
      return 'https://vidfast.pro/movie/$id';
    }

    return '';
  }
}

// ---------------- MULTI-PROVIDER PLAYER ----------------
class NexStreamPlayerScreen extends StatefulWidget {
  final Movie movie;
  final int episodeIndex;
  const NexStreamPlayerScreen(
      {super.key, required this.movie, this.episodeIndex = 0});

  @override
  State<NexStreamPlayerScreen> createState() => _NexStreamPlayerScreenState();
}

class _NexStreamPlayerScreenState extends State<NexStreamPlayerScreen> {
  WebViewController? _controller;
  bool _loading = true;
  String? _error;
  late int _episodeIndex;
  int _providerIndex = 0; 
  Timer? _fallbackTimer;
  Timer? _progressTimer;
  int _loadGen = 0;
  double _brightness = 0.5;
  double _volume = 0.5;
  IconData _hudIcon = Icons.brightness_6;
  double? _hudValue;
  bool _hudLeft = true;
  Timer? _hudTimer;
  double _dragAcc = 0;
  bool _dragActive = false;
  String? _seekText;
  IconData _seekIcon = Icons.forward_10;
  bool _seekRight = true;
  Timer? _seekTimer;

  // ---- AD BLOCKER CONFIGURATION ----
  static const List<String> _adBlockHosts = [
    'doubleclick.net', 'googlesyndication.com', 'googleadservices.com',
    'google-analytics.com', 'googletagmanager.com', 'adservice.google.com',
    'adsafeprotected.com', 'serving-sys.com', 'adnxs.com', 'rubiconproject.com',
    'criteo.com', 'criteo.net', 'casalemedia.com', 'moatads.com',
    'adsrvr.org', 'pubmatic.com', 'openx.net', 'sharethrough.com',
    'taboola.com', 'outbrain.com', 'revcontent.com', 'popads.net',
    'popadscdn.net', 'propellerads.com', 'exoclick.com', 'trafficjunky.com',
    'adsterra.com', 'adcash.com', 'adhitz.com', 'adf.ly', 'adfoc.us',
    'shorte.st', 'sh.st', 'bc.vc', 'bit.ly', 'tinyurl.com',
    'exponential.com', 'advertising.com', 'atdmt.com', 'flickr.com',
    'quantserve.com', 'scorecardresearch.com', 'imrworldwide.com',
    'comscore.com', 'addthis.com', 'disqus.com', 'hotjar.com',
    'crazyegg.com', 'mouseflow.com', 'fullstory.com', 'sessioncam.com',
    'clxmarketing.com', 'tidaltv.com', 'spotxchange.com', 'embedly.com',
    'cloudflare.com/email-decode', 'bootstrapcdn.com',
    'kqzyfj.com', 'anrdoezrs.net', 'dpbolvw.net', 'jdoqocy.com',
    'tkqlhce.com', 'awltovhc.com', 'ltkwj.com', 'qkszng.com',
    'v11media.com', 'getthebesthere.com', 'top10key.com',
    'onclkds.com', 'clickadu.com', 'mm-cdn.com', 'himediads.com',
    'adsco.re', 'adreactor.com', 'trafficfactory.biz', 'eclkmpvn.com',
    'realsrv.com', 'bidtheatre.com', 'xapads.com', 'adexprt.com',
    'syndication.realclick.co.kr', 'syndication.exdynsrv.com',
    'go.trk.h', 'edge.quantserve.com', 'g.doubleclick.net',
    'tpc.googlesyndication.com', 'pagead2.googlesyndication.com',
    'static.doubleclick.net', 'securepubads.g.doubleclick.net',
    'adservice.google.co.in', 'adservice.google.co.uk',
  ];

  static const List<String> _adKeywords = [
    'ad', 'ads', 'advert', 'banner', 'popup', 'popunder',
    'sponsor', 'promo', 'tracking', 'analytics', 'beacon',
    'pixel', 'impression', 'clicktrack', 'affiliate',
    '/pagead/', '/ad/', '/ads/', '/banner/', '/popup/',
    'googleads', 'doubleclick', 'adservice',
    'googlesyndication', 'adnxs', 'rubicon',
    'adsrvr', 'pubmatic', 'openx', 'sharethrough',
    'taboola', 'outbrain', 'revcontent',
    'criteo', 'moatads', 'casale', 'serving-sys',
    'propeller', 'popads', 'popadscdn', 'exoclick',
    'adsterra', 'adcash', 'adhitz', 'exponential',
    'scorecard', 'imrworldwide', 'comscore',
    'quantserve', 'addthis', 'hotjar', 'crazyegg',
    'mouseflow', 'fullstory', 'sessioncam',
  ];

  static const String _adSelector = '''
    var _adSelectors = [
      'iframe[src*="doubleclick"]', 'iframe[src*="ads"]', 'iframe[src*="adservice"]',
      'iframe[id*="google_ads"]', 'iframe[id*="ad-"]', 'iframe[id*="ads-"]',
      'div[id*="google_ads"]', 'div[id*="ad-"]', 'div[id*="ads-"]',
      'div[class*="ad-"]', 'div[class*="ads-"]', 'div[class*="advert"]',
      'div[class*="banner"]', 'div[class*="popup"]', 'div[class*="sponsor"]',
      'ins.adsbygoogle', 'amp-ad', 'amp-embed',
      '[id*="banner"]', '[id*="popup"]', '[id*="sponsor"]',
      '[class*="banner_"]', '[class*="popup_"]', '[class*="sponsor_"]',
      '.advertisement', '.ad-container', '.ad-wrapper',
      '.adsbygoogle', '.adsense', '.adslot',
      'iframe[src*="propeller"]', 'iframe[src*="popad"]', 'iframe[src*="exoclick"]',
      'iframe[src*="adsterra"]', 'iframe[src*="adcash"]', 'iframe[src*="adf"]',
      'iframe[src*="adfoc"]', 'iframe[src*="shorte"]', 'iframe[src*="taboola"]',
      'iframe[src*="outbrain"]', 'iframe[src*="revcontent"]',
      'div[data-ad]', 'div[data-adunit]',
      '.ad-sponsor', '.advertisement-label', '[aria-label="Advertisement"]',
      'div[style*="z-index: 9999"]', 'div[style*="position: fixed"][style*="bottom"]',
      'div[style*="position: fixed"][style*="top"][style*="z-index"]',
      '#interstitial', '#overlay', '#popup', '#advertisement',
      '.overlay', '.modal', '.popup-overlay',
      'img[src*="ad."]', 'img[src*="banner"]',
      'a[href*="go.php"]', 'a[href*="click.php"]', 'a[href*="redirect"]',
      'a[href*="adf.ly"]', 'a[href*="shorten"]',
      'div[style*="text-align: center"][style*="margin"]:has(a[target="_blank"])',
    ];
    _adSelectors.forEach(function(s) {
      try {
        document.querySelectorAll(s).forEach(function(el) {
          if (el.tagName === 'IFRAME') {
            el.src = '';
            el.remove();
          } else {
            el.style.display = 'none';
            el.style.visibility = 'hidden';
            el.style.opacity = '0';
            el.style.pointerEvents = 'none';
            el.innerHTML = '';
          }
        });
      } catch(e) {}
    });
  ''';

  bool get _isSeries =>
      widget.movie.type == 'TV Show' || widget.movie.type == 'Web Series';

  int get _episodeCount => 100; // Unlimited episodes - server handle karega
  // Bottom episode bar mein change:
if (_isSeries && _error == null && !_loading)
  Positioned(
    bottom: 12, left: 12, right: 12,
    child: SafeArea(
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(30)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton.icon(
                onPressed: _episodeIndex > 0 ? () { setState(() { _episodeIndex--; _loading = true; }); _loadCurrent(); } : null,
                icon: const Icon(Icons.skip_previous, color: Colors.white, size: 20),
                label: const Text('Prev', style: TextStyle(color: Colors.white)),
              ),
              const SizedBox(width: 8),
              // Show actual episode number instead of /3
              Text('Ep ${_episodeIndex + 1}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              const SizedBox(width: 8),
              TextButton.icon(
                // Allow next always - server will handle if episode exists
                onPressed: () { setState(() { _episodeIndex++; _loading = true; }); _loadCurrent(); },
                icon: const Icon(Icons.skip_next, color: Colors.white, size: 20),
                label: const Text('Next', style: TextStyle(color: Colors.white)),
              ),
            ],
          ),
        ),
      ),
    ),
  ),
  @override
  void initState() {
    super.initState();
    _episodeIndex = widget.episodeIndex.clamp(0, _episodeCount - 1);
    SystemChrome.setPreferredOrientations(
        [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _loadCurrent();
    _recordWatch();
    _initLevels();
  }

  Future<void> _initLevels() async {
    try { VolumeController.instance.showSystemUI = false; } catch (_) {}
    try { _brightness = await ScreenBrightness.instance.application; } catch (_) {}
    try { _volume = await VolumeController.instance.getVolume(); } catch (_) {}
  }

  void _showHud(IconData icon, double value, bool left) {
    _hudTimer?.cancel();
    setState(() { _hudIcon = icon; _hudValue = value; _hudLeft = left; });
    _hudTimer = Timer(const Duration(milliseconds: 900), () { if (mounted) setState(() => _hudValue = null); });
  }

  Future<void> _applyBrightness(double v) async {
    try { await ScreenBrightness.instance.setApplicationScreenBrightness(v); } catch (_) {}
  }

  Future<void> _applyVolume(double v) async {
    try { await VolumeController.instance.setVolume(v); } catch (_) {}
  }

  void _swipe(DragUpdateDetails d, bool brightness) {
    _dragAcc += d.delta.dy;
    if (!_dragActive) {
      if (_dragAcc.abs() < 24) return;
      _dragActive = true;
    }
    final h = MediaQuery.of(context).size.height;
    final change = -d.delta.dy / (h * 0.6);
    if (brightness) {
      _brightness = (_brightness + change).clamp(0.02, 1.0).toDouble();
      _applyBrightness(_brightness);
      _showHud(Icons.brightness_6, _brightness, true);
    } else {
      _volume = (_volume + change).clamp(0.0, 1.0).toDouble();
      _applyVolume(_volume);
      _showHud(_volume <= 0 ? Icons.volume_off : Icons.volume_up, _volume, false);
    }
  }

  Future<bool> _seekBy(int seconds) async {
    final c = _controller;
    if (c == null) return false;
    try {
      final r = await c.runJavaScriptReturningResult(
          "(function(){var v=document.querySelector('video');"
          "if(!v){var f=document.querySelectorAll('iframe');"
          "for(var i=0;i<f.length&&!v;i++){try{v=f[i].contentDocument&&f[i].contentDocument.querySelector('video');}catch(e){}}}"
          "if(!v)return 'no';v.currentTime=Math.max(0,v.currentTime+($seconds));return 'ok';})()");
      return r.toString().contains('ok');
    } catch (_) {
      return false;
    }
  }

  Future<void> _doubleTapSeek(int seconds) async {
    final ok = await _seekBy(seconds);
    if (!mounted) return;
    _seekTimer?.cancel();
    setState(() {
      _seekRight = seconds > 0;
      _seekIcon = seconds > 0 ? Icons.forward_10 : Icons.replay_10;
      _seekText = ok ? (seconds > 0 ? '+10s' : '-10s') : 'Seek not available on this server';
    });
    _seekTimer = Timer(const Duration(milliseconds: 900), () { if (mounted) setState(() => _seekText = null); });
  }

  Future<void> _recordWatch() async {
    try {
      await rememberWatchedMovie(widget.movie);
      final hist = await getWatchHistory();
      final prev = hist.where((e) => e.movieId == widget.movie.id).toList();
      if (prev.isEmpty) {
        await saveWatchPosition(widget.movie.id, 1, 7200);
      } else {
        await saveWatchPosition(widget.movie.id, prev.first.position, prev.first.duration);
      }
    } catch (_) {}
  }

 // ---- AD BLOCKER: Clean, simple JavaScript that works ----
  String _getAdBlockJavaScript() {
    return r'''
(function() {
  // Block window.open - stop popups
  window.open = function() { return null; };

  // Block alert
  window.alert = function() {};

  // Block navigator.sendBeacon (trackers)
  navigator.sendBeacon = function() { return false; };

  // List of ad domains to block
  var blockedHosts = [
    'doubleclick.net', 'googlesyndication.com', 'googleadservices.com',
    'google-analytics.com', 'googletagmanager.com', 'adservice.google.com',
    'adsafeprotected.com', 'serving-sys.com', 'adnxs.com', 'rubiconproject.com',
    'criteo.com', 'criteo.net', 'casalemedia.com', 'moatads.com',
    'adsrvr.org', 'pubmatic.com', 'openx.net', 'sharethrough.com',
    'taboola.com', 'outbrain.com', 'revcontent.com', 'popads.net',
    'popadscdn.net', 'propellerads.com', 'exoclick.com', 'trafficjunky.com',
    'adsterra.com', 'adcash.com', 'adhitz.com', 'adf.ly', 'adfoc.us',
    'shorte.st', 'sh.st', 'bc.vc',
    'exponential.com', 'advertising.com', 'atdmt.com',
    'quantserve.com', 'scorecardresearch.com', 'imrworldwide.com',
    'comscore.com', 'addthis.com', 'disqus.com', 'hotjar.com',
    'crazyegg.com', 'mouseflow.com', 'fullstory.com', 'sessioncam.com',
    'clxmarketing.com', 'tidaltv.com', 'spotxchange.com', 'embedly.com',
    'kqzyfj.com', 'anrdoezrs.net', 'dpbolvw.net', 'jdoqocy.com',
    'tkqlhce.com', 'awltovhc.com', 'ltkwj.com', 'qkszng.com',
    'v11media.com', 'onclkds.com', 'clickadu.com', 'mm-cdn.com',
    'himediads.com', 'adsco.re', 'adreactor.com', 'trafficfactory.biz',
    'eclkmpvn.com', 'realsrv.com', 'bidtheatre.com', 'xapads.com',
    'adexprt.com', 'syndication.exdynsrv.com',
    'tpc.googlesyndication.com', 'pagead2.googlesyndication.com',
    'static.doubleclick.net', 'securepubads.g.doubleclick.net',
    'adservice.google.co.in', 'adservice.google.co.uk',
    'pagead2.googlesyndication.com',
    'go.trk.h', 'edge.quantserve.com',
    'ads-id.com', 'adition.de',
    'adzerk.net', 'adzerk.com', 'ezodn.com',
    'amazon-adsystem.com', 'aax.amazon-adsystem.com',
    'amzn.to', 'amzn.com',
    'bidswitch.net', 'bidswitch.com',
    'bluekai.com', 'blueoxtech.com',
    'contextweb.com', 'crwdcntrl.net',
    'demdex.net', 'dpm.demdex.net',
    'exelator.com', 'exelator.net',
    'fiverr.com', 'fiverr',
    'fonts.googleapis.com', 'fonts.gstatic.com',
    'googlevideo.com/ads/',
    'imasdk.googleapis.com',
    'lijit.com', 'loopme.com', 'loopme.me',
    'media.net', 'media.net',
    'mrpdata.net', 'mrpdata.com',
    'nativo.com', 'nativeads.com',
    'netseer.com', 'netseer.net',
    'onclickads.net', 'onclkads.com',
    'openx.com', 'openx.net',
    'optimizely.com', 'optimizely',
    'pubnub.com', 'pubnub.net',
    'pushcrew.com', 'pushcrew.net',
    'pushly.com', 'pushly.net',
    'pushengage.com', 'pushengage.net',
    'quora.com', 'quora',
    'revcontent.com', 'revcontent.net',
    'rubiconproject.com', 'rubiconproject.net',
    'skimresources.com', 'skimresources.net',
    'skimlinks.com', 'skimlinks.net',
    'sonobi.com', 'sonobi.net',
    'sovrn.com', 'sovrn.net',
    'spotx.tv', 'spotxchange.com',
    'stackadapt.com', 'stackadapt.net',
    'steadyhq.com', 'steadyhq.net',
    'tapad.com', 'tapad.net',
    'thetracker.com', 'thetracker.net',
    'tidaltv.com', 'tidaltv.net',
    'tracker.com', 'tracker.net',
    'tribalfusion.com', 'tribalfusion.net',
    'tritondigital.com', 'tritondigital.net',
    'turn.com', 'turn.net',
    'typekit.com', 'typekit.net',
    'udmserve.net', 'udmserve.com',
    'undertone.com', 'undertone.net',
    'usefathom.com', 'usefathom.net',
    'valueclick.com', 'valueclick.net',
    'velti.com', 'velti.net',
    'vi.ai', 'vi.net',
    'videoamp.com', 'videoamp.net',
    'vidible.tv', 'vidible.net',
    'vimeo.com', 'vimeo.net',
    'visiblemeasures.com', 'visiblemeasures.net',
    'w55c.net', 'w55c.com',
    'weborama.com', 'weborama.net',
    'widespace.com', 'widespace.net',
    'yieldmo.com', 'yieldmo.net',
    'yieldopedia.com', 'yieldopedia.net',
    'yldbt.com', 'yldbt.net',
    'zdbb.net', 'zdbb.com',
    'zypmedia.com', 'zypmedia.net',
    'outbrainimg.com', 'outbrainimg.net',
    'taboola.com/pixel/', 'taboola.com/track/',
    'revcontent.com/static/', 'revcontent.com/api/',
  ];

  function isAdUrl(url) {
    if (!url) return false;
    url = url.toLowerCase();
    // Check blocked hosts
    for (var i = 0; i < blockedHosts.length; i++) {
      if (url.indexOf(blockedHosts[i]) !== -1) return true;
    }
    // Check ad keywords in path
    var keywords = ['/pagead/', '/ad/',
      '/banner/', '/popup/', '/popunder/',
      'affiliate=', 'click=', 'track=',
      '?ad=', '&ad=', 'adunit=', 'ad_type=',
      'pixel=', 'beacon=', 'impression=',
      'utm_source', 'utm_medium', 'utm_campaign',
      'ref=', 'referrer=',
    ];
    for (var i = 0; i < keywords.length; i++) {
      if (url.indexOf(keywords[i]) !== -1) return true;
    }
    return false;
  }

  // Remove ad elements
  function removeAdElement(el) {
    try {
      if (el.tagName === 'IFRAME') {
        el.src = '';
      }
      el.style.display = 'none';
      el.style.visibility = 'hidden';
      el.style.opacity = '0';
      el.style.pointerEvents = 'none';
      el.style.width = '0';
      el.style.height = '0';
      el.style.position = 'absolute';
      el.style.zIndex = '-9999';
      if (el.parentNode) {
        el.parentNode.removeChild(el);
      }
    } catch(e) {}
  }

  function isAdElement(el) {
    if (!el || !el.tagName) return false;
    var id = (el.id || '').toLowerCase();
    var cls = (el.className || '').toLowerCase();
    var src = (el.src || '').toLowerCase();
    var href = (el.href || '').toLowerCase();

    // Check iframe sources
    if (el.tagName === 'IFRAME' && isAdUrl(src)) return true;

    // Check anchor links
    if (el.tagName === 'A' && isAdUrl(href)) return true;

    // Check id and class patterns
    var patterns = ['ad-', 'ads-', 'advert', 'banner', 'popup', 'popunder',
      'sponsor', 'promo', 'tracking', 'analytics', 'beacon',
      'overlay', 'interstitial', 'modal-backdrop'];
    for (var i = 0; i < patterns.length; i++) {
      if (id.indexOf(patterns[i]) !== -1 || cls.indexOf(patterns[i]) !== -1) return true;
    }
    return false;
  }

  // Clean the page
  function cleanAds() {
    // Remove iframes with ad sources
    var iframes = document.querySelectorAll('iframe');
    for (var i = 0; i < iframes.length; i++) {
      var src = iframes[i].src || '';
      if (isAdUrl(src)) {
        removeAdElement(iframes[i]);
      }
    }

    // Remove ad elements by selectors
    var selectors = [
      'ins.adsbygoogle', 'amp-ad', 'amp-embed',
      '.advertisement', '.ad-container', '.ad-wrapper',
      '.adsbygoogle', '.adsense', '.adslot',
      '[aria-label="Advertisement"]', '[aria-label="advertisement"]',
      '[data-ad]', '[data-adunit]',
      '#interstitial', '#overlay', '#popup-ad',
    ];
    for (var i = 0; i < selectors.length; i++) {
      try {
        var els = document.querySelectorAll(selectors[i]);
        for (var j = 0; j < els.length; j++) {
          removeAdElement(els[j]);
        }
      } catch(e) {}
    }

    // Remove full-screen overlay ads
    var all = document.querySelectorAll('div, section');
    for (var i = 0; i < all.length; i++) {
      try {
        var el = all[i];
        var zIndex = parseInt(el.style.zIndex) || 0;
        if (zIndex > 9000) {
          var rect = el.getBoundingClientRect();
          if (rect.width > window.innerWidth * 0.5 && rect.height > window.innerHeight * 0.5) {
            removeAdElement(el);
          }
        }
      } catch(e) {}
    }

    // Check all elements
    all = document.querySelectorAll('*');
    for (var i = 0; i < all.length; i++) {
      if (isAdElement(all[i])) {
        removeAdElement(all[i]);
      }
    }
  }

  // Watch for new elements
  var observer = new MutationObserver(function(mutations) {
    for (var i = 0; i < mutations.length; i++) {
      var addedNodes = mutations[i].addedNodes;
      for (var j = 0; j < addedNodes.length; j++) {
        var node = addedNodes[j];
        if (node.nodeType === 1) { // Element node
          if (isAdElement(node)) {
            removeAdElement(node);
          }
          // Check children
          if (node.querySelectorAll) {
            var children = node.querySelectorAll('*');
            for (var k = 0; k < children.length; k++) {
              if (isAdElement(children[k])) {
                removeAdElement(children[k]);
              }
            }
          }
        }
      }
    }
  });

  if (document.body) {
    observer.observe(document.body, { childList: true, subtree: true });
    cleanAds();
    setTimeout(cleanAds, 1000);
    setTimeout(cleanAds, 3000);
    setTimeout(cleanAds, 5000);
  }

  return 'AdBlock activated';
})();
''';
  }

  void _loadCurrent({int startAt = 0}) {
    _fallbackTimer?.cancel();
    _progressTimer?.cancel();

    final url = NexStreamHelper.buildEmbedUrl(
      widget.movie, 
      providerIndex: _providerIndex, 
      episodeIndex: _episodeIndex,
      startSeconds: startAt
    );

    if (url.isEmpty) {
      setState(() { _loading = false; _error = 'Stream link not available.'; });
      return;
    }

    final gen = ++_loadGen;
    final oldController = _controller;
    final embedHost = Uri.parse(url).host.toLowerCase();
    String rootOf(String h) {
      final p = h.split('.');
      return p.length <= 2 ? h : p.sublist(p.length - 2).join('.');
    }

    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..setNavigationDelegate(NavigationDelegate(
        // ---- FIXED AD BLOCKING: Block ALL ad navigation ----
           onNavigationRequest: (request) {
          final uri = Uri.tryParse(request.url);
          final scheme = uri?.scheme.toLowerCase() ?? '';

          // Block non-web schemes
          if (scheme != 'http' && scheme != 'https' && scheme != 'about' && 
              scheme != 'data' && scheme != 'blob') {
            return NavigationDecision.prevent;
          }

          // Block known ad domains
          final host = uri?.host.toLowerCase() ?? '';
          final fullUrl = request.url.toLowerCase();

          final adBlockHosts = [
            'doubleclick.net', 'googlesyndication.com', 'googleadservices.com',
            'google-analytics.com', 'googletagmanager.com', 'adservice.google.com',
            'adsafeprotected.com', 'popads.net', 'popadscdn.net',
            'propellerads.com', 'exoclick.com', 'trafficjunky.com',
            'adsterra.com', 'adcash.com', 'taboola.com', 'outbrain.com',
            'revcontent.com', 'criteo.com', 'criteo.net',
            'adnxs.com', 'rubiconproject.com', 'pubmatic.com', 'openx.net',
            'quantserve.com', 'scorecardresearch.com', 'comscore.com',
          ];

          for (final ad in adBlockHosts) {
            if (host.contains(ad) || fullUrl.contains(ad)) {
              return NavigationDecision.prevent;
            }
          }

          // Block ad keywords in URL
          final path = uri?.path.toLowerCase() ?? '';
          for (final kw in ['/pagead/', '/ads/', '/banner/', '/popup/',
                           'affiliate=', 'click=', '?ad=', '&ad=', 'pixel=']) {
            if (path.contains(kw) || fullUrl.contains(kw)) {
              return NavigationDecision.prevent;
            }
          }

          // Allow normal navigation, block cross-domain popups
          if (request.isMainFrame && uri != null) {
            final currentHost = Uri.parse(url).host;
            if (host != currentHost && !host.contains(currentHost) && !currentHost.contains(host)) {
              // Allow common CDNs
              final allowed = ['vidsrc', 'smashystream', '2embed', 'multiembed',
                              'vidfast', ' 'image.tmdb.org', 'themoviedb.org'];
              bool ok = false;
              for (final a in allowed) {
                if (host.contains(a)) { ok = true; break; }
              }
              if (!ok) return NavigationDecision.prevent;
            }
          }

          return NavigationDecision.navigate;
        },
        onPageStarted: (_) {
          if (mounted && gen == _loadGen) {
            setState(() { _loading = true; _error = null; });
          }
        },
onPageFinished: (_) {
          if (mounted && gen == _loadGen) {
            _controller?.runJavaScript("window.open=function(){return null};window.alert=function(){};");
            _controller?.runJavaScript(_getAdBlockJavaScript());
            // Extra: block center overlays continuously
            _controller?.runJavaScript("""
(function() {
  // Har second check karo koi ad to nahi aaya
  setInterval(function() {
    var all = document.querySelectorAll('div, iframe, section');
    for (var i = 0; i < all.length; i++) {
      var el = all[i];
      try {
        var style = window.getComputedStyle(el);
        var z = parseInt(style.zIndex);
        var pos = style.position;
        if (!isNaN(z) && z > 500 && (pos === 'fixed' || pos === 'absolute')) {
          var r = el.getBoundingClientRect();
          var w = r.width, h = r.height;
          var vw = window.innerWidth, vh = window.innerHeight;
          // Small square overlays (ads) in center
          if (w < 500 && h < 500 && w > 30 && h > 30) {
            var cx = r.left + w/2, cy = r.top + h/2;
            var centerX = vw/2 - w*2 < cx && cx < vw/2 + w*2;
            var centerY = vh/2 - h*2 < cy && cy < vh/2 + h*2;
            if (centerX && centerY) {
              el.remove();
              continue;
            }
          }
          // Agar page load hua lekin blank hai to next server pe jao
_controller?.runJavaScript("""
setTimeout(function() {
  var bodyText = document.body ? document.body.innerText.trim() : '';
  var hasVideo = document.querySelector('video') !== null;
  if (!hasVideo && bodyText.length < 50) {
    // Blank page ya verification page
    window._blankPage = true;
  }
}, 3000);
""");
          // Full-screen overlays
          if (w > vw * 0.5 && h > vh * 0.5) {
            el.remove();
          }
        }
        // Also check - if element has onclick that opens new window
        if (el.hasAttribute && el.hasAttribute('onclick')) {
          var oc = el.getAttribute('onclick');
          if (oc && (oc.indexOf('open') !== -1 || oc.indexOf('window') !== -1)) {
            el.removeAttribute('onclick');
          }
        }
      } catch(e) {}
    }
  }, 500);
})();
""");
            setState(() => _loading = false);
            _startProgressTracker();
          }
        },
        onWebResourceError: (e) {
          if (!mounted || gen != _loadGen) return;
          if (e.isForMainFrame == false) return;
          setState(() { _loading = false; _error = 'Server connect nahi ho paya. Internet ya server check karein.'; });
          _tryNextProvider(silent: true);
        },
      ))
      ..loadRequest(Uri.parse(url));

    try { oldController?.loadHtmlString('').catchError((_) {}); } catch (_) {}

    _fallbackTimer = Timer(const Duration(seconds: 40), () {
      if (mounted && _loading && _error == null) {
        _tryNextProvider();
      }
    });
  }

  void _startProgressTracker() {
    _progressTimer?.cancel();
    _progressTimer = Timer.periodic(const Duration(seconds: 10), (timer) async {
      if (_controller != null) {
        try {
          final timeStr = await _controller!.runJavaScriptReturningResult(
            "document.querySelector('video') ? document.querySelector('video').currentTime : 0"
          );
          final time = double.tryParse(timeStr.toString().replaceAll('"', '')) ?? 0;
          if (time > 5) {
            saveWatchPosition(widget.movie.id, time.toInt(), 7200);
          }
        } catch (_) {}
      }
    });
  }

  void _tryNextProvider({bool silent = false}) {
  if (!mounted) return;
  // Agar sirf 1-2 second mein fail ho raha hai, to wait karo
  if (_providerIndex < NexStreamHelper.providerNames.length - 1) {
    // VidSrc.xyz ke liye, dobara try karo ek baar 5 second baad
    if (NexStreamHelper.providerNames[_providerIndex] == 'VidSrc.xyz') {
      Future.delayed(const Duration(seconds: 3), () {
        if (mounted && _loading && _error == null) {
          // Phir se load karo same server pe
          _loadCurrent();
        }
      });
      return;
    }
    setState(() {
      _providerIndex++;
      _loading = true;
      _error = null;
    });
    _loadCurrent();
  } else {
    if (mounted && !silent) {
      setState(() {
        _loading = false;
        _error = 'All servers failed. Please check your internet or try again.';
      });
    }
  }
  }

  @override
  void dispose() {
    _fallbackTimer?.cancel();
    _progressTimer?.cancel();
    _hudTimer?.cancel();
    _seekTimer?.cancel();
    _loadGen++;
    try { _controller?.loadHtmlString('').catchError((_) {}); } catch (_) {}
    try { ScreenBrightness.instance.resetApplicationScreenBrightness().catchError((_) {}); } catch (_) {}
    try { VolumeController.instance.showSystemUI = true; } catch (_) {}
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        final c = _controller;
        if (c != null) {
          final canGoBack = await c.canGoBack();
          if (canGoBack) {
            await c.goBack();
          } else {
            if (context.mounted) Navigator.pop(context);
          }
        } else {
          if (context.mounted) Navigator.pop(context);
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(children: [
          if (_error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min, 
                  children: [
                    const Icon(Icons.wifi_off, color: Colors.white70, size: 64),
                    const SizedBox(height: 16),
                    Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, fontSize: 16)),
                    const SizedBox(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(backgroundColor: Colors.white24, foregroundColor: Colors.white),
                          icon: const Icon(Icons.refresh),
                          label: const Text('Resume'),
                          onPressed: () {
                            setState(() { _error = null; _loading = true; });
                            _loadCurrent();
                          },
                        ),
                        const SizedBox(width: 16),
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(backgroundColor: kRed, foregroundColor: Colors.white),
                          icon: const Icon(Icons.swap_horiz),
                          label: const Text('Switch Server'),
                          onPressed: () {
                            setState(() {
                              _providerIndex = (_providerIndex + 1) % NexStreamHelper.providerNames.length;
                              _error = null; 
                              _loading = true;
                            });
                            _loadCurrent();
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            )
          else if (_controller != null)
            WebViewWidget(key: ObjectKey(_controller), controller: _controller!),

          if (_loading && _error == null)
            const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(color: kRed),
                  SizedBox(height: 16),
                  Text("Connecting to server...", style: TextStyle(color: Colors.white)),
                ],
              ),
            ),

          if (_error == null)
            Positioned(
              left: 0, top: 64, right: 0, bottom: 96,
              child: Row(children: [
                  Expanded(flex: 3, child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onDoubleTap: () => _doubleTapSeek(-10),
                    onVerticalDragStart: (_) { _dragAcc = 0; _dragActive = false; },
                    onVerticalDragUpdate: (d) => _swipe(d, true),
                    child: const SizedBox.expand())),
                  const Spacer(flex: 4),
                  Expanded(flex: 3, child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onDoubleTap: () => _doubleTapSeek(10),
                    onVerticalDragStart: (_) { _dragAcc = 0; _dragActive = false; },
                    onVerticalDragUpdate: (d) => _swipe(d, false),
                    child: const SizedBox.expand())),
              ]),
            ),

          if (_hudValue != null)
            Positioned(
              left: _hudLeft ? 32 : null,
              top: 0,
              right: _hudLeft ? null : 32,
              bottom: 0,
              child: IgnorePointer(
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                    decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(20)),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text('${(_hudValue! * 100).round()}%', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 8),
                      Container(
                        width: 6, height: 110,
                        decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(3)),
                        alignment: Alignment.bottomCenter,
                        child: FractionallySizedBox(
                          heightFactor: _hudValue!.clamp(0.0, 1.0).toDouble(),
                          child: Container(decoration: BoxDecoration(color: kRed, borderRadius: BorderRadius.circular(3))),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Icon(_hudIcon, color: Colors.white, size: 20),
                    ]),
                  ),
                ),
              ),
            ),

          if (_seekText != null)
            Positioned(
              left: _seekRight ? null : 48,
              top: 0,
              right: _seekRight ? 48 : null,
              bottom: 0,
              child: IgnorePointer(
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(24)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(_seekIcon, color: Colors.white),
                      const SizedBox(width: 6),
                      Text(_seekText!, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                    ]),
                  ),
                ),
              ),
            ),

          Positioned(
            left: 0, top: 0, right: 0, bottom: null,
            child: SafeArea(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.black87, Colors.transparent],
                  ),
                ),
                child: Row(children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back, color: Colors.white),
                    onPressed: () => Navigator.pop(context),
                  ),
                  Expanded(
                    child: Text(
                      _isSeries ? '${widget.movie.title} • Ep ${_episodeIndex + 1}' : widget.movie.title,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                    ),
                  ),
                  PopupMenuButton<int>(
                    tooltip: 'Select Server',
                    onSelected: (index) {
                      setState(() { _providerIndex = index; _loading = true; _error = null; });
                      _loadCurrent();
                    },
                    itemBuilder: (_) => List.generate(
                      NexStreamHelper.providerNames.length,
                      (i) => PopupMenuItem(
                        value: i,
                        child: Text(
                          NexStreamHelper.providerNames[i],
                          style: TextStyle(
                            color: _providerIndex == i ? kRed : Colors.white,
                            fontWeight: _providerIndex == i ? FontWeight.bold : FontWeight.normal,
                          ),
                        ),
                      ),
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      margin: const EdgeInsets.only(right: 8),
                      decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(20)),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            NexStreamHelper.providerNames[_providerIndex],
                            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(width: 4),
                          const Icon(Icons.arrow_drop_down, color: Colors.white, size: 16),
                        ],
                      ),
                    ),
                  )
                ]),
              ),
            ),
          ),

          if (_isSeries && _error == null && !_loading)
            Positioned(
              left: 12,
              bottom: 12,
              right: 12,
              top: null,
              child: SafeArea(
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(30)),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextButton.icon(
                          onPressed: _episodeIndex > 0 ? () { setState(() { _episodeIndex--; _loading = true; }); _loadCurrent(); } : null,
                          icon: const Icon(Icons.skip_previous, color: Colors.white, size: 20),
                          label: const Text('Prev', style: TextStyle(color: Colors.white)),
                        ),
                        const SizedBox(width: 8),
                        Text('Ep ${_episodeIndex + 1}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                        const SizedBox(width: 8),
                        TextButton.icon(
                          onPressed: () { setState(() { _episodeIndex++; _loading = true; }); _loadCurrent(); },
                          icon: const Icon(Icons.skip_next, color: Colors.white, size: 20),
                          label: const Text('Next', style: TextStyle(color: Colors.white)),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

// ---------------- APP LANGUAGE ----------------
class Lang {
  static const _key = 'app_language';
  static final ValueNotifier<String> current = ValueNotifier('en');
  static String get code => current.value;
  static bool get isHindi => code == 'hi';

  static Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final saved = p.getString(_key);
      if (saved == 'hi' || saved == 'en') current.value = saved!;
    } catch (_) {}
  }

  static Future<void> set(String code) async {
    if (code != 'en' && code != 'hi') return;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_key, code);
    } catch (_) {}
    current.value = code;
  }

  static String t(String key) {
    if (isHindi) {
      final hi = _hi[key];
      if (hi != null) return hi;
    }
    return _en[key] ?? key;
  }

  static String tr(String key, String placeholder, String value) =>
      t(key).replaceAll(placeholder, value);

  static const _en = <String, String>{
    'navHome': 'Home', 'navCategories': 'Categories', 'navMe': 'Me',
    'searchHint': 'Search movies, TV shows...', 'search': 'Search',
    'refresh': 'Refresh', 'trending': 'Trending Now',
    'trendingMovies': 'Trending Movies', 'trendingWeb': 'Trending Web Series', 'trendingTv': 'Trending TV Shows',
    'popularMovies': 'Popular Movies', 'popularWeb': 'Popular Web Series', 'popularTv': 'Popular TV Shows',
    'popular': 'Popular Movies', 'loadMore': 'Aur Movies Dikhao',
    'loading': 'Loading...', 'noMovies': 'No movies yet.',
    'noMoviesHint': 'Refresh, or add one from the Admin panel.',
    'catTitle': 'Categories', 'all': 'All', 'typeMovies': 'Movies',
    'typeTv': 'TV Shows', 'typeWeb': 'Web Series',
    'noCategory': 'No movies in this category yet.\nAdd one from the Admin panel.',
    'sortPopularity': 'Popularity', 'sortLatest': 'Latest',
    'sortTop': 'Top today', 'searchFieldHint': 'Title / Actor / Director',
    'cancel': 'Cancel', 'searchHistory': 'Search History',
    'nothingSearched': 'Nothing searched yet',
    'popularSearches': 'Popular Searches',
    'noExactMatch': 'No exact match for "{q}"',
    'relatedMovies': 'Related movies you may like:',
    'watchNow': 'Watch Now', 'download': 'Download', 'share': 'Share',
    'favorite': 'Favorite', 'saved': 'Saved', 'description': 'Description',
    'episodes': 'Episodes', 'episodesIn': '{n} episodes in this {t}',
    'episode': 'Episode', 'nextEpisode': 'Next Episode',
    'lastEpisode': 'This is the last episode',
    'playingEpisode': 'Playing Episode', 'adminPin': 'Admin PIN',
    'enterPin': 'Enter admin PIN', 'unlock': 'Unlock',
    'wrongPin': 'Wrong PIN', 'meMovie': 'Movie',
    'vipJoin': 'Join VIP and enjoy ad-free viewing of all videos',
    'vipDiscount': '40%+ discount currently!', 'subscribe': 'Subscribe',
    'tileShare': 'Share', 'tileLanguage': 'Language Switching',
    'tileHistory': 'History', 'tileDownloads': 'My download',
    'tileFavorites': 'My Favorites', 'tileOrders': 'Order list',
    'tileFeedback': 'Feedback', 'tileSupport': 'Official customer service',
    'chooseLanguage': 'Choose language', 'languageSet': 'Language set to',
    'history': 'History', 'noHistory': 'No watch history yet.\nPlay a movie and it will appear here.',
    'remaining': 'Remaining', 'myDownloads': 'My download',
    'downloading': 'Downloading', 'downloaded': 'Downloaded',
    'noContent': 'No Content yet',
    'noDownloads': 'No downloaded movies yet.\nTap Download on a movie details page.',
    'downloadedTap': 'Downloaded • Tap to play offline',
    'myFavorites': 'My Favorites', 'noFavorites': 'No favorites yet.',
    'orderList': 'Order list', 'notPurchased': 'Not purchased VIP plan yet',
    'notPurchasedSub': 'You have not purchased a VIP plan yet.',
    'purchasedPlan': 'Purchased plan:', 'statusPurchased': 'Status: Purchased',
    'payment': 'Payment', 'vipBenefits': 'VIP benefits',
    'benefit1': '✓  Exempt video ads on the home page, play, download and pause.',
    'benefit2': '✓  Unlimited download opportunities',
    'benefit3': '✓  More than 5 million HD movie resources',
    'next': 'Next', 'promotion': 'Promotion',
    'promotionRecord': 'Promotion record', 'promoted': 'Promoted {n} person',
    'daysAdFree': 'You have {n} days ad-free',
    'myCode': 'My invitation code:', 'shareNow': 'Share now',
    'feedback': 'Feedback', 'feedbackHint': 'Tell us what to improve...',
    'send': 'Send', 'customerService': 'Customer Service',
    'customerServiceBody': 'Email us from the address you used for Flix. Support replies within 1-2 working days.',
    'newVersion': 'New version available',
    'newVersionBody': 'A new version of Flix is available with the latest changes.\n\nTap Download to get the new APK. The file will always be called app-release.apk - that is the new version, even if the name looks the same as the old file.',
    'later': 'Later', 'downloadBtn': 'Download',
    'noVideo': 'No video file for this TMDB listing. TMDB gives details and posters only, not a full movie file.',
    'downloadedMsg': 'Downloaded. Find it in Me > My download.',
    'tmdbOnly': 'This is a TMDB listing: details and poster only. No full-movie video file is available for it in Flix.',
    'paySecureTitle': '100% Safe & Secure',
    'paySecureBody': 'Payment happens in your UPI app (Google Pay / PhonePe / Paytm). Flix never sees your bank details or UPI PIN.',
    'scanQr': 'Scan with any UPI app', 'payInUpi': 'Pay in UPI App',
    'copyUpi': 'Copy UPI ID', 'copied': 'UPI ID copied',
    'iHavePaid': 'I Have Paid', 'confirmTitle': 'Confirm Payment',
    'utrHint': 'UTR / Transaction ID from your UPI app (optional)',
    'utrHelp': 'You will find it in your UPI app payment receipt. VIP turns on after you confirm.',
    'activate': 'Activate VIP', 'vipActivated': 'VIP activated! Ads are now off.',
    'noUpiApp': 'No UPI app found. Scan the QR with any UPI app.',
    'vipActive': 'VIP is active - enjoy ad-free viewing',
    'payExact': 'Pay the exact amount shown', 'orderAmount': 'Amount',
    'orderUtr': 'UTR / Transaction ID', 'orderDate': 'Date',
    'orderExpiry': 'Valid until',
  };

  static const _hi = <String, String>{
    'navHome': 'होम', 'navCategories': 'कैटेगरी', 'navMe': 'मैं',
    'searchHint': 'मूवी, टीवी शो खोजें...', 'search': 'खोजें',
    'refresh': 'रीफ़्रेश करें', 'trending': 'अभी ट्रेंडिंग',
    'trendingMovies': 'ट्रेंडिंग मूवीज़', 'trendingWeb': 'ट्रेंडिंग वेब सीरीज़', 'trendingTv': 'ट्रेंडिंग टीवी शोज़',
    'popularMovies': 'पॉपुलर मूवीज़', 'popularWeb': 'पॉपुलर वेब सीरीज़', 'popularTv': 'पॉपुलर टीवी शोज़',
    'popular': 'लोकप्रिय मूवीज़', 'loadMore': 'और मूवीज़ दिखाओ',
    'loading': 'लोड हो रहा है...', 'noMovies': 'अभी कोई मूवी नहीं है।',
    'noMoviesHint': 'रीफ़्रेश करें, या एडमिन पैनल से जोड़ें।',
    'catTitle': 'कैटेगरी', 'all': 'सभी', 'typeMovies': 'मूवीज़',
    'typeTv': 'टीवी शो', 'typeWeb': 'वेब सीरीज़',
    'noCategory': 'इस कैटेगरी में अभी कोई मूवी नहीं है।\nएडमिन पैनल से जोड़ें।',
    'sortPopularity': 'लोकप्रियता', 'sortLatest': 'नवीनतम',
    'sortTop': 'आज के टॉप', 'searchFieldHint': 'नाम / अभिनेता / निर्देशक',
    'cancel': 'रद्द करें', 'searchHistory': 'खोज इतिहास',
    'nothingSearched': 'अभी कुछ खोजा नहीं गया',
    'popularSearches': 'लोकप्रिय खोजें',
    'noExactMatch': '"{q}" के लिए कोई सटीक नतीजा नहीं',
    'relatedMovies': 'आपको ये संबंधित मूवीज़ पसंद आ सकती हैं:',
    'watchNow': 'अभी देखें', 'download': 'डाउनलोड',
    'share': 'शेयर करें', 'favorite': 'पसंदीदा', 'saved': 'सहेजा गया',
    'description': 'विवरण', 'episodes': 'एपिसोड',
    'episodesIn': 'इस {t} में {n} एपिसोड', 'episode': 'एपिसोड',
    'nextEpisode': 'अगला एपिसोड', 'lastEpisode': 'यह आखिरी एपिसोड है',
    'playingEpisode': 'एपिसोड चल रहा है', 'adminPin': 'एडमिन PIN',
    'enterPin': 'एडमिन PIN डालें', 'unlock': 'अनलॉक करें',
    'wrongPin': 'गलत PIN', 'meMovie': 'मूवी',
    'vipJoin': 'VIP जॉइन करें और सभी वीडियो बिना विज्ञापन देखें',
    'vipDiscount': 'अभी 40%+ छूट!', 'subscribe': 'सब्सक्राइब करें',
    'tileShare': 'शेयर करें', 'tileLanguage': 'भाषा बदलें',
    'tileHistory': 'इतिहास', 'tileDownloads': 'मेरे डाउनलोड',
    'tileFavorites': 'मेरे पसंदीदा', 'tileOrders': 'ऑर्डर सूची',
    'tileFeedback': 'प्रतिक्रिया',
    'tileSupport': 'आधिकारिक ग्राहक सेवा',
    'chooseLanguage': 'भाषा चुनें', 'languageSet': 'भाषा सेट हो गई:',
    'history': 'इतिहास',
    'noHistory': 'अभी कोई देखने का इतिहास नहीं है।\nकोई मूवी चलाएँ, वह यहाँ दिखेगी।',
    'remaining': 'बचा हुआ', 'myDownloads': 'मेरे डाउनलोड',
    'downloading': 'डाउनलोड हो रहा है', 'downloaded': 'डाउनलोड हो गया',
    'noContent': 'अभी कोई सामग्री नहीं',
    'noDownloads': 'अभी कोई मूवी डाउनलोड नहीं हुई है।\nमूवी के विवरण पेज पर डाउनलोड दबाएँ।',
    'downloadedTap': 'डाउनलोड हो गया • ऑफ़लाइन चलाने के लिए टैप करें',
    'myFavorites': 'मेरे पसंदीदा', 'noFavorites': 'अभी कोई पसंदीदा नहीं है।',
    'orderList': 'ऑर्डर सूची',
    'notPurchased': 'अभी VIP प्लान नहीं खरीदा गया है',
    'notPurchasedSub': 'आपने अभी तक VIP प्लान नहीं खरीदा है।',
    'purchasedPlan': 'खरीदा गया प्लान:',
    'statusPurchased': 'स्थिति: खरीदा गया', 'payment': 'भुगतान',
    'vipBenefits': 'VIP लाभ',
    'benefit1': '✓  होम पेज, प्ले, डाउनलोड और पॉज़ पर वीडियो विज्ञापनों से छूट।',
    'benefit2': '✓  असीमित डाउनलोड अवसर',
    'benefit3': '✓  50 लाख से ज़्यादा HD मूवी संसाधन',
    'next': 'आगे बढ़ें', 'promotion': 'प्रमोशन',
    'promotionRecord': 'प्रमोशन रिकॉर्ड',
    'promoted': '{n} व्यक्ति को प्रचारित किया',
    'daysAdFree': 'आपके पास {n} दिन विज्ञापन-मुक्त हैं',
    'myCode': 'मेरा आमंत्रण कोड:', 'shareNow': 'अभी शेयर करें',
    'feedback': 'प्रतिक्रिया', 'feedbackHint': 'बताएँ कि क्या बेहतर किया जाए...',
    'send': 'भेजें', 'customerService': 'ग्राहक सेवा',
    'customerServiceBody': 'उसी ईमेल पते से ईमेल करें जिसका उपयोग आपने Flix के लिए किया था। सहायता 1-2 कार्य दिवसों में जवाब देती है।',
    'newVersion': 'नया वर्शन उपलब्ध है',
    'newVersionBody': 'Flix का नया वर्शन नवीनतम बदलावों के साथ उपलब्ध है।\n\nनया APK पाने के लिए डाउनलोड दबाएँ। फ़ाइल का नाम हमेशा app-release.apk ही रहेगा - नाम एक जैसा दिखे, तब भी वह नया वर्शन है।',
    'later': 'बाद में', 'downloadBtn': 'डाउनलोड',
    'noVideo': 'इस TMDB सूची के लिए कोई वीडियो फ़ाइल नहीं है। TMDB केवल विवरण और पोस्टर देता है, पूरी मूवी फ़ाइल नहीं।',
    'downloadedMsg': 'डाउनलोड हो गया। Me > My download में देखें।',
    'tmdbOnly': 'यह TMDB सूची है: केवल विवरण और पोस्टर। Flix में इसके लिए कोई पूरी मूवी वीडियो फ़ाइल उपलब्ध नहीं है।',
    'paySecureTitle': '100% सुरक्षित',
    'paySecureBody': 'भुगतान आपके UPI ऐप (Google Pay / PhonePe / Paytm) में होता है। Flix आपके बैंक विवरण या UPI PIN कभी नहीं देखता।',
    'scanQr': 'किसी भी UPI ऐप से स्कैन करें',
    'payInUpi': 'UPI ऐप में भुगतान करें',
    'copyUpi': 'UPI ID कॉपी करें', 'copied': 'UPI ID कॉपी हो गया',
    'iHavePaid': 'मैंने भुगतान कर दिया है',
    'confirmTitle': 'भुगतान की पुष्टि करें',
    'utrHint': 'अपने UPI ऐप से UTR / ट्रांज़ैक्शन ID (वैकल्पिक)',
    'utrHelp': 'यह आपको अपने UPI ऐप की भुगतान रसीद में मिलेगा। पुष्टि करने के बाद VIP चालू हो जाएगा।',
    'activate': 'VIP चालू करें',
    'vipActivated': 'VIP चालू हो गया! अब विज्ञापन बंद हैं।',
    'noUpiApp': 'कोई UPI ऐप नहीं मिला। QR को किसी भी UPI ऐप से स्कैन करें।',
    'vipActive': 'VIP चालू है - बिना विज्ञापन देखें',
    'payExact': 'दिखाई गई सटीक राशि का भुगतान करें',
    'orderAmount': 'राशि', 'orderUtr': 'UTR / ट्रांज़ैक्शन ID',
    'orderDate': 'तारीख', 'orderExpiry': 'इस तारीख तक मान्य',
  };
}

class FlixApp extends StatefulWidget {
  const FlixApp({super.key});
  @override
  State<FlixApp> createState() => _FlixAppState();
}

class _FlixAppState extends State<FlixApp> with WidgetsBindingObserver {
  int _themeGen = 0;
  DateTime? _pausedAt;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _pausedAt = DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      final at = _pausedAt;
      _pausedAt = null;
      // Only switch day/night after a long break so a movie is never interrupted.
      if (at == null || DateTime.now().difference(at).inMinutes < 30) return;
      final l = computeLightMode();
      if (l != kLightMode && mounted) setState(() { kLightMode = l; _themeGen++; });
    }
  }
  @override
  Widget build(BuildContext context) {
    SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: kLightMode ? Brightness.dark : Brightness.light,
    ));
    final theme = kLightMode
        ? ThemeData.light().copyWith(
            scaffoldBackgroundColor: kBg,
            colorScheme: ColorScheme.light(primary: kRed, surface: kBg),
            appBarTheme: AppBarTheme(backgroundColor: kBg, foregroundColor: kText, elevation: 0, iconTheme: IconThemeData(color: kText)),
          )
        : ThemeData.dark().copyWith(
            scaffoldBackgroundColor: kBg,
            colorScheme: ColorScheme.dark(primary: kRed, surface: kBg),
            appBarTheme: AppBarTheme(backgroundColor: kBg, elevation: 0),
          );
    return ValueListenableBuilder<String>(
      valueListenable: Lang.current,
      builder: (context, _, __) => MaterialApp(
        key: ValueKey(_themeGen),
        debugShowCheckedModeBanner: false,
        title: 'Flix',
        theme: theme,
        home: const SplashScreen(),
      ),
    );
  }
}

class Movie {
  final String id, title, description, category, language, posterUrl, videoUrl, type;
  final String backdropUrl;
  final int year;
  final double rating;
  final bool isTrending;
  final Map<String, String> qualities;
  final List<String> episodes;
  final List<String> categories;
  Movie({
    required this.id, required this.title, required this.description,
    required this.category, required this.language, required this.posterUrl,
    required this.videoUrl, required this.type, required this.year,
    required this.rating, this.isTrending = false, this.qualities = const {},
    this.episodes = const [], this.categories = const [], this.backdropUrl = '',
  });
  String get rectangleImageUrl => backdropUrl.isNotEmpty ? backdropUrl : posterUrl;
  List<String> get allCategories => categories.isNotEmpty ? categories : [category];
  String get categoriesText => allCategories.join(' • ');
  factory Movie.fromMap(String id, Map<String, dynamic> m) => Movie(
    id: id,
    title: m['title'] ?? 'Untitled',
    description: m['description'] ?? '',
    category: m['category'] ?? 'Action',
    language: m['language'] ?? 'Hindi',
    posterUrl: m['posterUrl'] ?? '',
    videoUrl: m['videoUrl'] ?? '',
    type: m['type'] ?? 'Movie',
    year: (m['year'] ?? 2025) as int,
    rating: ((m['rating'] ?? 7.0) as num).toDouble(),
    isTrending: m['isTrending'] ?? false,
    qualities: Map<String, String>.from(m['qualities'] ?? {}),
    episodes: List<String>.from(m['episodes'] ?? []),
    categories: List<String>.from(m['categories'] ?? (m['category'] != null ? [m['category']] : [])),
    backdropUrl: m['backdropUrl'] ?? '',
  );
  Map<String, dynamic> toMap() => {
    'title': title, 'description': description, 'category': category,
    'language': language, 'posterUrl': posterUrl, 'videoUrl': videoUrl,
    'type': type, 'year': year, 'rating': rating, 'isTrending': isTrending,
    'qualities': qualities, 'episodes': episodes, 'categories': allCategories,
    'backdropUrl': backdropUrl,
  };
}

List<Movie> sampleMovies() => [];

class MovieRepo {
  static bool _isSampleId(String id) => RegExp(r'^s[0-9]$').hasMatch(id);

  static Future<List<Movie>> getCached() async {
    final local = await _localMovies();
    List<Movie> base = local;
    try {
      if (Firebase.apps.isNotEmpty) {
        final snap = await FirebaseFirestore.instance
            .collection('movies')
            .get(const GetOptions(source: Source.cache))
            .timeout(const Duration(seconds: 3));
        if (snap.docs.isNotEmpty) {
          final fire = snap.docs.map((d) => Movie.fromMap(d.id, d.data())).toList();
          final ids = fire.map((m) => m.id).toSet();
          base = [...fire, ...local.where((m) => !ids.contains(m.id))];
        }
      }
    } catch (_) {}
    base = base
        .where((m) => !_isSampleId(m.id) && !m.id.startsWith('tmdb_'))
        .toList();
    final cached = await _loadTmdbCache();
    if (cached.isNotEmpty) {
      final ids = cached.map((m) => m.id).toSet();
      return [...cached, ...base.where((m) => !ids.contains(m.id))];
    }
    return base;
  }

  static List<Movie>? _memAll;
  static int _memPages = 0;
  static Future<List<Movie>>? _inflightAll;
  static int _inflightPages = 0;

  // Fetched once per app launch and shared by every screen; a fresh fetch happens on the next app start.
  static Future<List<Movie>> getAll({int hindiPages = 6}) {
    final m = _memAll;
    if (m != null && hindiPages <= _memPages) return Future.value(m);
    final f = _inflightAll;
    if (f != null && hindiPages <= _inflightPages) return f;
    _inflightPages = hindiPages;
    final job = _getAllImpl(hindiPages: hindiPages).then((r) {
      if (r.any((x) => x.id.startsWith('tmdb_'))) {
        _memAll = r;
        _memPages = hindiPages;
        ImgCache.prefetch(r.where((x) => x.posterUrl.isNotEmpty).take(90).map((x) => x.posterUrl));
      }
      return r;
    });
    _inflightAll = job;
    job.catchError((_) => <Movie>[]).whenComplete(() {
      if (identical(_inflightAll, job)) _inflightAll = null;
    });
    return job;
  }

  static void invalidate() { _memAll = null; }

  static Future<List<Movie>> _getAllImpl({int hindiPages = 6}) async {
    // Start TMDB right away so a slow Firestore read can't delay it.
    final tmdbJob = Future.wait<List<Movie>>([
      Tmdb.fetchTrendingAndPopular(hindiPages: hindiPages),
      Tmdb.fetchIndiaTrending().timeout(const Duration(seconds: 12), onTimeout: () => <Movie>[]),
      Tmdb.fetchIndiaCatalog().timeout(const Duration(seconds: 16), onTimeout: () => <Movie>[]),
    ]);
    final local = await _localMovies();
    List<Movie> base;
    try {
      if (Firebase.apps.isNotEmpty) {
        QuerySnapshot<Map<String, dynamic>>? snap;
        try {
          snap = await FirebaseFirestore.instance.collection('movies').get().timeout(const Duration(seconds: 15));
        } catch (_) {
          try {
            snap = await FirebaseFirestore.instance.collection('movies').get(const GetOptions(source: Source.cache)).timeout(const Duration(seconds: 3));
          } catch (_) {}
        }
        if (snap != null && snap.docs.isNotEmpty) {
          final fire = snap.docs.map((d) => Movie.fromMap(d.id, d.data())).toList();
          final ids = fire.map((m) => m.id).toSet();
          base = [...fire, ...local.where((m) => !ids.contains(m.id))];
        } else {
          base = local;
        }
      } else {
        base = local;
      }
    } catch (_) {
      base = local;
    }
    base = base
        .where((m) => !_isSampleId(m.id) && !m.id.startsWith('tmdb_'))
        .toList();
    try {
      final fetched = await tmdbJob.timeout(const Duration(seconds: 18));
      final trendingIds = fetched[1].map((m) => m.id).toSet();
      final tmdb = <Movie>[...fetched[1], ...fetched[0].where((m) => !trendingIds.contains(m.id))];
      final have = tmdb.map((m) => m.id).toSet();
      for (final m in fetched[2]) {
        if (have.add(m.id)) tmdb.add(m);
      }
      if (tmdb.isNotEmpty) {
        await _saveTmdbCache(tmdb);
        final ids = tmdb.map((m) => m.id).toSet();
        return [...tmdb, ...base.where((m) => !ids.contains(m.id))];
      }
    } catch (_) {}
    final cached = await _loadTmdbCache();
    if (cached.isNotEmpty) {
      final ids = cached.map((m) => m.id).toSet();
      return [...cached, ...base.where((m) => !ids.contains(m.id))];
    }
    return base;
  }

  static Future<void> _saveTmdbCache(List<Movie> movies) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = movies.map((m) => {...m.toMap(), 'id': m.id}).toList();
      await prefs.setString('tmdb_cache_v2', jsonEncode(list));
    } catch (_) {}
  }

  static Future<void> _syncTmdbToFirestore(List<Movie> movies) async {
    if (Firebase.apps.isEmpty) return;
    final db = FirebaseFirestore.instance;
    final batch = db.batch();
    for (final m in movies) {
      batch.set(db.collection('movies').doc(m.id), m.toMap());
    }
    await batch.commit();
  }

  static Future<List<Movie>> _loadTmdbCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('tmdb_cache_v2');
      if (raw == null) return [];
      final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
      return list.map((m) => Movie.fromMap(m['id'] ?? '', m)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<List<Movie>> _localMovies() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('admin_movies');
    if (raw == null) return [];
    try {
      final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
      return list
          .map((m) => Movie.fromMap(m['id'] ?? '', m))
          .where((m) => !_isSampleId(m.id))
          .toList();
    } catch (_) { return []; }
  }

  static Future<void> saveLocal(List<Movie> movies) async {
    final prefs = await SharedPreferences.getInstance();
    final list = movies.map((m) => {...m.toMap(), 'id': m.id}).toList();
    await prefs.setString('admin_movies', jsonEncode(list));
  }

  static Future<void> addMovie(Movie m) async {
    invalidate();
    try {
      if (Firebase.apps.isNotEmpty) {
        await FirebaseFirestore.instance.collection('movies').add(m.toMap());
      }
    } catch (_) {}
    final all = await _localMovies();
    final base = all.where((x) => !x.id.startsWith('s')).toList();
    await saveLocal([...base, m]);
  }

  static Future<void> deleteMovie(String id) async {
    invalidate();
    try {
      if (Firebase.apps.isNotEmpty) {
        await FirebaseFirestore.instance.collection('movies').doc(id).delete();
      }
    } catch (_) {}
    final all = await _localMovies();
    await saveLocal(all.where((m) => m.id != id).toList());
  }

  static Future<void> setTrending(List<String> trendingIds) async {
    invalidate();
    final all = await getAll();
    final updated = all.map((m) => Movie(
      id: m.id, title: m.title, description: m.description, category: m.category,
      language: m.language, posterUrl: m.posterUrl, videoUrl: m.videoUrl,
      type: m.type, year: m.year, rating: m.rating,
      isTrending: trendingIds.contains(m.id), qualities: m.qualities,
      episodes: m.episodes, categories: m.categories,
    )).toList();
    await saveLocal(updated);
    try {
      if (Firebase.apps.isNotEmpty) {
        for (final m in updated) {
          await FirebaseFirestore.instance.collection('movies').doc(m.id).set(m.toMap(), SetOptions(merge: true));
        }
      }
    } catch (_) {}
  }
}

class Prefs {
  static Future<List<String>> searchHistory() async {
    final p = await SharedPreferences.getInstance();
    return p.getStringList('search_history') ?? [];
  }
  static Future<void> addSearch(String q) async {
    if (q.trim().isEmpty) return;
    final p = await SharedPreferences.getInstance();
    final h = await searchHistory();
    h.remove(q); h.insert(0, q);
    await p.setStringList('search_history', h.take(20).toList());
  }
  static Future<void> removeSearch(String q) async {
    final p = await SharedPreferences.getInstance();
    final h = await searchHistory(); h.remove(q);
    await p.setStringList('search_history', h);
  }
  static Future<void> clearSearch() async {
    final p = await SharedPreferences.getInstance();
    await p.remove('search_history');
  }
  static Future<String> username() async {
    final p = await SharedPreferences.getInstance();
    var u = p.getString('username');
    if (u == null) {
      u = 'flix_user_${1000 + DateTime.now().millisecond % 9000}';
      await p.setString('username', u);
    }
    return u;
  }
  static Future<String> adminPin() async {
    final p = await SharedPreferences.getInstance();
    return p.getString('admin_pin') ?? '1234';
  }
  static Future<void> setAdminPin(String pin) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('admin_pin', pin);
  }
  static Future<String> downloadLink() async {
    final p = await SharedPreferences.getInstance();
    return p.getString('download_link') ?? '';
  }
  static Future<void> setDownloadLink(String link) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('download_link', link);
  }
  static Future<String?> vipPlan() async {
    final p = await SharedPreferences.getInstance();
    return p.getString('vip_plan');
  }
  static Future<void> saveVipOrder({required String plan, required int amount, required int months, String utr = ''}) async {
    final p = await SharedPreferences.getInstance();
    final expiry = DateTime.now().add(Duration(days: months * 30));
    await p.setString('vip_plan', plan);
    await p.setInt('vip_amount', amount);
    await p.setInt('vip_expiry', expiry.millisecondsSinceEpoch);
    await p.setString('vip_utr', utr);
    await p.setString('vip_date', DateTime.now().toIso8601String());
  }
  static Future<bool> isVipActive() async {
    final p = await SharedPreferences.getInstance();
    final expiry = p.getInt('vip_expiry');
    if (expiry != null) return DateTime.now().millisecondsSinceEpoch < expiry;
    final plan = p.getString('vip_plan');
    return plan != null && plan.isNotEmpty;
  }
  static Future<Map<String, String>> vipOrder() async {
    final p = await SharedPreferences.getInstance();
    return {
      'plan': p.getString('vip_plan') ?? '',
      'amount': '${p.getInt('vip_amount') ?? 0}',
      'utr': p.getString('vip_utr') ?? '',
      'date': p.getString('vip_date') ?? '',
      'expiry': '${p.getInt('vip_expiry') ?? 0}',
    };
  }
  static Future<int> invitedCount() async {
    final p = await SharedPreferences.getInstance();
    return p.getInt('invited_count') ?? 0;
  }
  static Future<void> addInvite() async {
    final p = await SharedPreferences.getInstance();
    await p.setInt('invited_count', await invitedCount() + 1);
  }
  static int adFreeDays(int invited) {
    var d = 0;
    if (invited >= 1) d += 3;
    if (invited >= 3) d += 5;
    if (invited >= 5) d += 10;
    if (invited >= 7) d += 15;
    if (invited >= 10) d += 3650;
    return d;
  }
}

class WatchEntry {
  final String movieId; final int position, duration;
  WatchEntry(this.movieId, this.position, this.duration);
  Map<String, dynamic> toMap() => {'movieId': movieId, 'position': position, 'duration': duration};
  factory WatchEntry.fromMap(Map<String, dynamic> m) =>
      WatchEntry(m['movieId'], m['position'] ?? 0, m['duration'] ?? 0);
}
Future<List<WatchEntry>> getWatchHistory() async {
  final p = await SharedPreferences.getInstance();
  final raw = p.getString('watch_history');
  if (raw == null) return [];
  try { return (jsonDecode(raw) as List).map((e) => WatchEntry.fromMap(Map<String, dynamic>.from(e))).toList(); } catch (_) { return []; }
}
Future<void> saveWatchPosition(String movieId, int pos, int dur) async {
  if (dur <= 0 || pos <= 0) return;
  final p = await SharedPreferences.getInstance();
  final list = await getWatchHistory();
  list.removeWhere((e) => e.movieId == movieId);
  list.insert(0, WatchEntry(movieId, pos, dur));
  await p.setString('watch_history', jsonEncode(list.map((e) => e.toMap()).toList()));
}
// Keeps a copy of every movie that was played, so History can show titles that are not in the main list
// (for example ones opened from search).
Future<void> rememberWatchedMovie(Movie m) async {
  try {
    final p = await SharedPreferences.getInstance();
    Map<String, dynamic> all = {};
    try { all = Map<String, dynamic>.from(jsonDecode(p.getString('watched_movies_v1') ?? '{}') as Map); } catch (_) {}
    all[m.id] = {...m.toMap(), 'id': m.id};
    await p.setString('watched_movies_v1', jsonEncode(all));
  } catch (_) {}
}
Future<Map<String, Movie>> loadWatchedMovies() async {
  try {
    final p = await SharedPreferences.getInstance();
    final all = Map<String, dynamic>.from(jsonDecode(p.getString('watched_movies_v1') ?? '{}') as Map);
    return {for (final e in all.entries) e.key: Movie.fromMap(e.key, Map<String, dynamic>.from(e.value as Map))};
  } catch (_) {
    return {};
  }
}
Future<void> removeWatch(String movieId) async {
  final p = await SharedPreferences.getInstance();
  final list = await getWatchHistory();
  list.removeWhere((e) => e.movieId == movieId);
  await p.setString('watch_history', jsonEncode(list.map((e) => e.toMap()).toList()));
}
String fmtTime(int seconds) {
  final h = seconds ~/ 3600, m = (seconds % 3600) ~/ 60, s = seconds % 60;
  if (h > 0) return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
}

// ---------------- Poster disk cache ----------------
// Every poster is downloaded once, saved on the phone and then always served from the file.
// It survives screen changes AND app restarts, so posters never blink or reload.
class ImgCache {
  static Future<Directory?>? _dirF;
  static final Map<String, File> _mem = {};
  static final Map<String, Future<File?>> _inflight = {};
  static final List<Completer<void>> _waiters = [];
  static int _active = 0;
  static final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 25),
  ));

  static Future<Directory?> _open() async {
    try {
      final base = await getApplicationSupportDirectory();
      final d = Directory('${base.path}/img_cache');
      if (!await d.exists()) await d.create(recursive: true);
      _trim(d);
      return d;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _trim(Directory d) async {
    try {
      final cutoff = DateTime.now().subtract(const Duration(days: 21));
      await for (final e in d.list()) {
        if (e is File) {
          final st = await e.stat();
          if (st.modified.isBefore(cutoff)) await e.delete();
        }
      }
    } catch (_) {}
  }

  static String _name(String url) {
    var a = 5381, b = 7;
    for (final c in url.codeUnits) {
      a = ((a * 33) ^ c) & 0x7fffffff;
      b = ((b * 131) + c) & 0x7fffffff;
    }
    return '${a.toRadixString(16)}_${b.toRadixString(16)}_${url.length}';
  }

  static File? peek(String url) => _mem[url];

  static Future<File?> fetch(String url) {
    final hit = _mem[url];
    if (hit != null) return Future.value(hit);
    final running = _inflight[url];
    if (running != null) return running;
    final job = _load(url);
    _inflight[url] = job;
    job.whenComplete(() => _inflight.remove(url));
    return job;
  }

  static void prefetch(Iterable<String> urls) {
    for (final u in urls) {
      if (u.isNotEmpty && !_mem.containsKey(u)) fetch(u);
    }
  }

  static Future<void> evict(String url) async {
    final f = _mem.remove(url);
    try { if (f != null && await f.exists()) await f.delete(); } catch (_) {}
  }

  static Future<void> _acquire() async {
    if (_active < 6) { _active++; return; }
    final c = Completer<void>();
    _waiters.add(c);
    await c.future;
  }

  static void _release() {
    // Newest request first: that is the poster the user is looking at right now.
    if (_waiters.isNotEmpty) {
      _waiters.removeLast().complete();
    } else {
      _active--;
    }
  }

  static Future<File?> _load(String url) async {
    final dir = await (_dirF ??= _open());
    if (dir == null) return null;
    final f = File('${dir.path}/${_name(url)}');
    try {
      if (await f.exists() && await f.length() > 0) {
        _mem[url] = f;
        return f;
      }
    } catch (_) {}
    for (var attempt = 0; attempt < 3; attempt++) {
      await _acquire();
      try {
        final tmp = File('${f.path}.tmp');
        await _dio.download(url, tmp.path);
        if (await tmp.length() > 0) {
          await tmp.rename(f.path);
          _mem[url] = f;
          return f;
        }
      } catch (_) {
      } finally {
        _release();
      }
      await Future.delayed(Duration(seconds: 2 * (attempt + 1)));
    }
    return null;
  }
}

class CachedPoster extends StatefulWidget {
  final String url;
  final double? width, height;
  final BoxFit fit;
  final int cacheWidth;
  const CachedPoster({super.key, required this.url, this.width, this.height, this.fit = BoxFit.cover, this.cacheWidth = 360});
  @override
  State<CachedPoster> createState() => _CachedPosterState();
}

class _CachedPosterState extends State<CachedPoster> {
  File? _file;
  bool _failed = false;
  bool _fixedOnce = false;
  Timer? _retry;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(CachedPoster old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      _retry?.cancel();
      _file = null;
      _failed = false;
      _fixedOnce = false;
      _resolve();
    }
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  void _resolve() {
    final url = widget.url;
    if (url.isEmpty) { _failed = true; return; }
    final hit = ImgCache.peek(url);
    if (hit != null) { _file = hit; return; }
    ImgCache.fetch(url).then((f) {
      if (!mounted || widget.url != url) return;
      setState(() { _file = f; _failed = f == null; });
      if (f == null) _scheduleRetry();
    });
  }

  void _scheduleRetry() {
    _retry?.cancel();
    _retry = Timer(const Duration(seconds: 8), () {
      if (!mounted) return;
      setState(() => _failed = false);
      _resolve();
    });
  }

  Widget _placeholder(bool failed) => Container(
        width: widget.width, height: widget.height, color: kCard2,
        child: failed ? const Center(child: Icon(Icons.movie, color: kGrey)) : null,
      );

  @override
  Widget build(BuildContext context) {
    final f = _file;
    if (f == null) return _placeholder(_failed);
    return Image.file(
      f,
      width: widget.width, height: widget.height, fit: widget.fit,
      cacheWidth: widget.cacheWidth,
      gaplessPlayback: true,
      errorBuilder: (_, __, ___) {
        if (!_fixedOnce) {
          _fixedOnce = true;
          final url = widget.url;
          WidgetsBinding.instance.addPostFrameCallback((_) async {
            await ImgCache.evict(url);
            if (!mounted) return;
            setState(() { _file = null; _failed = false; });
            _resolve();
          });
        }
        return _placeholder(false);
      },
    );
  }
}

class FitRectangleImage extends StatelessWidget {
  final String url;
  const FitRectangleImage({super.key, required this.url});
  @override
  Widget build(BuildContext context) {
    if (url.isEmpty) return Container(color: kCard2);
    return Container(
      color: Colors.black,
      child: Stack(children: [
        Positioned.fill(child: CachedPoster(url: url, fit: BoxFit.cover, cacheWidth: 800)),
        Positioned.fill(child: CachedPoster(url: url, fit: BoxFit.contain, cacheWidth: 800)),
      ]),
    );
  }
}

class MovieCard extends StatelessWidget {
  final Movie movie; final double width;
  const MovieCard({super.key, required this.movie, this.width = 110});
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final w = constraints.maxWidth.isFinite ? constraints.maxWidth : (width.isFinite ? width : 110.0);
      return GestureDetector(
        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DetailsScreen(movie: movie))),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: CachedPoster(url: movie.posterUrl, width: w, height: w * 1.45),
                ),
                Positioned(top: 0, left: 0, child: Container(color: kBlue, padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2), child: Text(movie.language, style: const TextStyle(fontSize: 10, color: Colors.white)))),
                Positioned(bottom: 4, right: 4, child: Text(movie.rating.toStringAsFixed(1), style: const TextStyle(color: Colors.red, fontWeight: FontWeight.bold, fontSize: 13))),
              ],
            ),
            const SizedBox(height: 4),
            SizedBox(width: w, child: Text(movie.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13))),
          ],
        ),
      );
    });
  }
}

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});
  @override
  State<SplashScreen> createState() => _SplashScreenState();
}
class _SplashScreenState extends State<SplashScreen> {
  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(milliseconds: 450), () {
      if (mounted) Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const MainShell()));
    });
  }
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      body: const Center(
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          CircleAvatar(radius: 32, backgroundColor: kRed, child: Icon(Icons.play_arrow, color: Colors.black, size: 38)),
          SizedBox(width: 12),
          Text('FLIX', style: TextStyle(color: kRed, fontSize: 52, fontWeight: FontWeight.w900, letterSpacing: 2)),
        ]),
      ),
    );
  }
}

class MainShell extends StatefulWidget {
  const MainShell({super.key});
  @override
  State<MainShell> createState() => _MainShellState();
}
class _MainShellState extends State<MainShell> {
  int _index = 0;
  final Set<int> _visited = {0};
  @override
  Widget build(BuildContext context) {
    const pages = [HomeScreen(), CategoriesScreen(), MeScreen()];
    return Scaffold(
      // IndexedStack keeps each tab alive, so Home does not reload every time you come back to it.
      // A tab is only built the first time it is opened.
      body: IndexedStack(
        index: _index,
        children: [for (var i = 0; i < pages.length; i++) _visited.contains(i) ? pages[i] : const SizedBox.shrink()],
      ),
      bottomNavigationBar: BottomNavigationBar(
        backgroundColor: kLightMode ? Colors.white : const Color(0xFF111827),
        selectedItemColor: kLightMode ? kRed : Colors.white, unselectedItemColor: kGrey,
        currentIndex: _index,
        onTap: (i) => setState(() { _index = i; _visited.add(i); }),
        items: [
          BottomNavigationBarItem(icon: const Icon(Icons.home), label: Lang.t('navHome')),
          BottomNavigationBarItem(icon: const Icon(Icons.folder), label: Lang.t('navCategories')),
          BottomNavigationBarItem(icon: const Icon(Icons.person), label: Lang.t('navMe')),
        ],
      ),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}
class _HomeScreenState extends State<HomeScreen> {
  late Future<List<Movie>> _future;
  final _page = PageController();
  int _pageIndex = 0;
  int _hindiPages = 6;
  bool _loadingMore = false;
  Timer? _timer;
  int _loadGen = 0;
  bool _refreshing = true;
  bool _started = false;
  int _retries = 0;
  int _gridLimit = 60;

  void _refreshInBackground() {
    final gen = ++_loadGen;
    if (_started && mounted) {
      setState(() => _refreshing = true);
    } else {
      _refreshing = true;
    }
    MovieRepo.getAll(hindiPages: _hindiPages).then((movies) {
      if (!mounted || gen != _loadGen) return;
      if (movies.isEmpty && _retries < 2) {
        // Network was probably slow on first launch: try again instead of showing "No movies yet".
        _retries++;
        Future.delayed(const Duration(seconds: 3), () { if (mounted && gen == _loadGen) _refreshInBackground(); });
        return;
      }
      setState(() { _future = Future.value(movies); _refreshing = false; });
    }).catchError((_) {
      if (mounted && gen == _loadGen) setState(() => _refreshing = false);
    });
  }

  Widget _sectionTitle(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: Text(text, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
      );

  Widget _row(List<Movie> list) => SizedBox(
        height: 200,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          itemCount: list.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (context, i) => SizedBox(width: 110, child: MovieCard(movie: list[i], width: 110)),
        ),
      );

  Widget _grid(List<Movie> list) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: GridView.builder(
          shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, childAspectRatio: 0.62, crossAxisSpacing: 8, mainAxisSpacing: 12),
          itemCount: list.length,
          itemBuilder: (context, i) => MovieCard(movie: list[i], width: double.infinity),
        ),
      );

  // Latest first (trending rows), then everything popular below, split by Movies / Web Series / TV Shows.
  List<Widget> _sections(List<Movie> all) {
    final withPoster = all.where((m) => m.posterUrl.isNotEmpty).toList();
    List<Movie> of(String type, bool trending) =>
        withPoster.where((m) => m.type == type && m.isTrending == trending).toList();
    final out = <Widget>[];
    void add(String titleKey, List<Movie> list, {bool row = false}) {
      if (list.isEmpty) return;
      out.add(_sectionTitle(Lang.t(titleKey)));
      out.add(row ? _row(list) : _grid(list));
      out.add(const SizedBox(height: 20));
    }
    add('trendingMovies', of('Movie', true).take(20).toList(), row: true);
    add('trendingWeb', of('Web Series', true).take(20).toList(), row: true);
    add('trendingTv', of('TV Show', true).take(20).toList(), row: true);
    add('popularMovies', of('Movie', false).take(_gridLimit).toList());
    add('popularWeb', of('Web Series', false).take(_gridLimit).toList());
    add('popularTv', of('TV Show', false).take(_gridLimit).toList());
    return out;
  }

  Future<void> _loadMore() async {
    if (_loadingMore) return;
    setState(() => _gridLimit += 60);
    if (_hindiPages >= 10) return;
    ++_loadGen;
    setState(() {
      _loadingMore = true;
      _hindiPages += 4;
      _future = MovieRepo.getAll(hindiPages: _hindiPages);
    });
    try { await _future; } catch (_) {}
    if (mounted) setState(() => _loadingMore = false);
  }

  @override
  void initState() {
    super.initState();
    _future = MovieRepo.getCached();
    _refreshInBackground();
    _started = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future.delayed(const Duration(seconds: 2), () {
        if (mounted) UpdateChecker.checkAndPrompt(context);
      });
    });
    _timer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!_page.hasClients) return;
      _future.then((movies) {
        final tmdb = movies.where((m) => m.id.startsWith('tmdb_')).toList();
        final t = movies.where((m) => m.isTrending).toList();
        final list = tmdb.isNotEmpty ? tmdb.take(5).toList() : (t.isEmpty ? movies : t);
        if (list.isEmpty) return;
        final next = (_pageIndex + 1) % list.length;
        _page.animateToPage(next, duration: const Duration(milliseconds: 500), curve: Curves.easeInOut);
      });
    });
  }
  @override
  void dispose() { _timer?.cancel(); _page.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: FutureBuilder<List<Movie>>(
        future: _future,
        builder: (context, snap) {
          if (!snap.hasData) return const Center(child: CircularProgressIndicator(color: kRed));
          final movies = snap.data!;
          if (movies.isEmpty && _refreshing) return const Center(child: CircularProgressIndicator(color: kRed));
          if (movies.isEmpty) {
            return Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.movie_outlined, size: 64, color: kGrey),
                const SizedBox(height: 12),
                Text(Lang.t('noMovies'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                Text(Lang.t('noMoviesHint'), style: const TextStyle(color: kGrey), textAlign: TextAlign.center),
                const SizedBox(height: 16),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: kRed, foregroundColor: Colors.white),
                  onPressed: _refreshInBackground,
                  child: Text(Lang.t('refresh'), style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
                TextButton(
                  onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SearchScreen())),
                  child: Text(Lang.t('search')),
                ),
              ]),
            );
          }
          final trending = movies.where((m) => m.isTrending).toList();
          final tmdbMovies = movies.where((m) => m.id.startsWith('tmdb_')).toList();
          final slider = tmdbMovies.isNotEmpty
              ? tmdbMovies.take(5).toList()
              : (trending.isEmpty ? movies.take(5).toList() : trending.take(5).toList());
          return SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: Row(children: [
                  Expanded(
                    child: GestureDetector(
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SearchScreen())),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                        decoration: BoxDecoration(color: kCard2, borderRadius: BorderRadius.circular(10)),
                        child: Row(children: [const Icon(Icons.search, color: kGrey), const SizedBox(width: 8), Text(Lang.t('searchHint'), style: const TextStyle(color: kGrey))]),
                      ),
                    ),
                  ),
                  IconButton(icon: const Icon(Icons.refresh), onPressed: _refreshInBackground),
                  IconButton(icon: const Icon(Icons.history), onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const HistoryScreen()))),
                  IconButton(icon: const Icon(Icons.download), onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DownloadsScreen()))),
                ]),
              ),
              Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text(Lang.t('trending'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold))),
              const SizedBox(height: 10),
              SizedBox(
                height: 220,
                child: PageView.builder(
                  controller: _page,
                  onPageChanged: (i) => setState(() => _pageIndex = i),
                  itemCount: slider.length,
                  itemBuilder: (context, i) {
                    final m = slider[i];
                    return GestureDetector(
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DetailsScreen(movie: m))),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Stack(children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: SizedBox(width: double.infinity, height: 220, child: FitRectangleImage(url: m.rectangleImageUrl)),
                          ),
                          Positioned(left: 12, bottom: 12, child: Text(m.title, style: const TextStyle(fontSize: 20, color: Colors.white, fontWeight: FontWeight.bold, shadows: [Shadow(blurRadius: 8, color: Colors.black)]))),
                        ]),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: List.generate(slider.length, (i) => Container(margin: const EdgeInsets.symmetric(horizontal: 3), width: _pageIndex == i ? 18.0 : 7.0, height: 7, decoration: BoxDecoration(color: _pageIndex == i ? kRed : kGrey, borderRadius: BorderRadius.circular(4))))),
              const SizedBox(height: 20),
              ..._sections(movies),
              Padding(
                  padding: const EdgeInsets.fromLTRB(12, 16, 12, 0),
                  child: SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(backgroundColor: kRed, foregroundColor: Colors.white),
                      onPressed: _loadingMore ? null : _loadMore,
                      child: Text(_loadingMore ? Lang.t('loading') : Lang.t('loadMore'), style: const TextStyle(fontWeight: FontWeight.bold)),
                    ),
                  ),
                ),
              const SizedBox(height: 16),
            ]),
          );
        },
      ),
    );
  }
}

class CategoriesScreen extends StatefulWidget {
  const CategoriesScreen({super.key});
  @override
  State<CategoriesScreen> createState() => _CategoriesScreenState();
}
class _CategoriesScreenState extends State<CategoriesScreen> {
  final Future<List<Movie>> _moviesFuture = MovieRepo.getAll();
  String _type = 'Movies';
  final Set<String> _genresSelected = {};
  String _year = 'All';
  String _sort = 'Popularity';
  final _genres = ['Adventure', 'Romance', 'Horror', 'Family', 'Action', 'Thriller', 'Comedy', 'Drama'];
  final _years = ['All', '2026', '2025', '2024', '2023', '2022'];
  final _sorts = ['Popularity', 'Latest', 'Top today'];

  String _chipLabel(String e) {
    if (e == 'All') return Lang.t('all');
    if (e == 'Popularity') return Lang.t('sortPopularity');
    if (e == 'Latest') return Lang.t('sortLatest');
    if (e == 'Top today') return Lang.t('sortTop');
    return e;
  }

  Widget _chips(List<String> items, String selected, ValueChanged<String> onPick) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: items.map((e) => Padding(
        padding: const EdgeInsets.only(right: 10),
        child: ChoiceChip(
          label: Text(_chipLabel(e)), selected: selected == e,
          selectedColor: kCard2, backgroundColor: Colors.transparent,
          labelStyle: TextStyle(color: selected == e ? kText : kGrey, fontWeight: selected == e ? FontWeight.bold : FontWeight.normal),
          onSelected: (_) => setState(() => onPick(e)),
        ),
      )).toList()),
    );
  }

  Widget _genreChips() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        Padding(
          padding: const EdgeInsets.only(right: 10),
          child: FilterChip(
            label: Text(Lang.t('all')), selected: _genresSelected.isEmpty,
            selectedColor: kCard2, backgroundColor: Colors.transparent,
            labelStyle: TextStyle(color: _genresSelected.isEmpty ? kText : kGrey, fontWeight: _genresSelected.isEmpty ? FontWeight.bold : FontWeight.normal),
            onSelected: (_) => setState(() => _genresSelected.clear()),
          ),
        ),
        ..._genres.map((e) => Padding(
          padding: const EdgeInsets.only(right: 10),
          child: FilterChip(
            label: Text(e), selected: _genresSelected.contains(e),
            selectedColor: kCard2, backgroundColor: Colors.transparent,
            labelStyle: TextStyle(color: _genresSelected.contains(e) ? kText : kGrey, fontWeight: _genresSelected.contains(e) ? FontWeight.bold : FontWeight.normal),
            onSelected: (_) => setState(() {
              if (_genresSelected.contains(e)) { _genresSelected.remove(e); } else { _genresSelected.add(e); }
            }),
          ),
        )),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            Expanded(child: Center(child: Text(Lang.t('catTitle'), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)))),
            IconButton(icon: const Icon(Icons.search), onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SearchScreen()))),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(children: [
            Row(children: [
              ChoiceChip(label: Text(Lang.t('typeMovies')), selected: _type == 'Movies', selectedColor: kCard2, onSelected: (_) => setState(() => _type = 'Movies')),
              const SizedBox(width: 10),
              ChoiceChip(label: Text(Lang.t('typeTv')), selected: _type == 'TV Shows', selectedColor: kCard2, onSelected: (_) => setState(() => _type = 'TV Shows')),
              const SizedBox(width: 10),
              ChoiceChip(label: Text(Lang.t('typeWeb')), selected: _type == 'Web Series', selectedColor: kCard2, onSelected: (_) => setState(() => _type = 'Web Series')),
            ]),
            const SizedBox(height: 10),
            _genreChips(),
            const SizedBox(height: 10),
            _chips(_years, _year, (v) => _year = v),
            const SizedBox(height: 10),
            _chips(_sorts, _sort, (v) => _sort = v),
          ]),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: FutureBuilder<List<Movie>>(
            future: _moviesFuture,
            builder: (context, snap) {
              if (!snap.hasData) return const Center(child: CircularProgressIndicator(color: kRed));
              final wantedType = _type == 'Movies' ? 'Movie' : _type == 'TV Shows' ? 'TV Show' : 'Web Series';
              var list = snap.data!.where((m) => m.type == wantedType && m.posterUrl.isNotEmpty).toList();
              if (_genresSelected.isNotEmpty) list = list.where((m) => m.allCategories.any((c) => _genresSelected.contains(c) || c.split(' & ').any(_genresSelected.contains))).toList();
              if (_year != 'All') list = list.where((m) => m.year.toString() == _year).toList();
              if (_sort == 'Latest') list.sort((a, b) => b.year.compareTo(a.year));
              else list.sort((a, b) => b.rating.compareTo(a.rating));
              if (list.isEmpty) return Center(child: Text(Lang.t('noCategory'), textAlign: TextAlign.center, style: const TextStyle(color: kGrey)));
              return GridView.builder(
                padding: const EdgeInsets.all(12),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 4, childAspectRatio: 0.58, crossAxisSpacing: 8, mainAxisSpacing: 12),
                itemCount: list.length,
                itemBuilder: (context, i) => MovieCard(movie: list[i], width: double.infinity),
              );
            },
          ),
        ),
      ]),
    );
  }
}

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});
  @override
  State<SearchScreen> createState() => _SearchScreenState();
}
class _SearchScreenState extends State<SearchScreen> {
  String _q = '';
  final _ctrl = TextEditingController();
  List<String> _history = [];
  List<Movie> _all = [];
  List<Movie> _tmdbResults = [];
  int _searchSeq = 0;
  Timer? _deb;
  @override
  void initState() {
    super.initState();
    _load();
  }
  @override
  void dispose() {
    _deb?.cancel();
    _ctrl.dispose();
    super.dispose();
  }
  Future<void> _load() async {
    _history = await Prefs.searchHistory();
    if (mounted) setState(() {});
    // Show what is already on the phone straight away, then upgrade to the full catalogue.
    final cached = await MovieRepo.getCached();
    if (mounted && _all.isEmpty && cached.isNotEmpty) setState(() => _all = cached);
    final full = await MovieRepo.getAll();
    if (mounted) setState(() => _all = full);
  }
  void _onChanged(String v) {
    setState(() => _q = v);
    _deb?.cancel();
    if (v.trim().length < 2) {
      _searchSeq++;
      if (_tmdbResults.isNotEmpty) setState(() => _tmdbResults = []);
      return;
    }
    // Local results update on every letter; the online lookup waits until typing pauses a moment.
    _deb = Timer(const Duration(milliseconds: 280), () => _searchTmdb(v));
  }
  static final RegExp _sep = RegExp(r'[^a-z0-9\u0900-\u097F]+');
  static String _norm(String s) => s.toLowerCase().replaceAll(_sep, '');
  Future<void> _searchTmdb(String q) async {
    final seq = ++_searchSeq;
    if (q.trim().isEmpty) {
      if (mounted) setState(() => _tmdbResults = []);
      return;
    }
    final found = await Tmdb.searchMovies(q);
    if (!mounted || seq != _searchSeq) return;
    setState(() => _tmdbResults = found);
  }
  List<Movie> get _results {
    if (_q.isEmpty) return [];
    final q = _q.trim().toLowerCase();
    if (q.isEmpty) return [];
    final nq = _norm(q);
    final seen = <String>{};
    final starts = <Movie>[], words = <Movie>[], inside = <Movie>[], cats = <Movie>[], online = <Movie>[];
    void sortTop(List<Movie> l) => l.sort((a, b) => b.rating.compareTo(a.rating));
    void classify(Movie m, bool fromOnline) {
      if (m.posterUrl.isEmpty || !seen.add(m.id)) return;
      final t = m.title.toLowerCase();
      final nt = _norm(t);
      if (t.startsWith(q) || (nq.isNotEmpty && nt.startsWith(nq))) {
        starts.add(m);
      } else if (t.split(_sep).any((w) => w.isNotEmpty && w.startsWith(q))) {
        words.add(m);
      } else if (t.contains(q) || (nq.length >= 2 && nt.contains(nq))) {
        inside.add(m);
      } else if (!fromOnline && q.length >= 3 && m.categoriesText.toLowerCase().contains(q)) {
        cats.add(m);
      } else if (fromOnline) {
        online.add(m);
      }
    }
    for (final m in _all) { classify(m, false); }
    for (final m in _tmdbResults) { classify(m, true); }
    sortTop(starts); sortTop(words); sortTop(inside);
    return [...starts, ...words, ...inside, ...cats, ...online];
  }
  Future<void> _open(Movie m) async {
    await Prefs.addSearch(_q.isEmpty ? m.title : _q);
    if (!mounted) return;
    Navigator.push(context, MaterialPageRoute(builder: (_) => DetailsScreen(movie: m)));
  }
  @override
  Widget build(BuildContext context) {
    final results = _results;
    final popular = [..._all]..sort((a, b) => b.rating.compareTo(a.rating));
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _ctrl,
          autofocus: true,
          decoration: InputDecoration(hintText: Lang.t('searchFieldHint'), border: InputBorder.none, hintStyle: const TextStyle(color: kGrey)),
          onChanged: _onChanged,
          onSubmitted: (v) { Prefs.addSearch(v); },
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(Lang.t('cancel'), style: TextStyle(color: kText)))],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (_q.isEmpty) ...[
            Row(children: [
              Expanded(child: Text(Lang.t('searchHistory'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold))),
              IconButton(icon: const Icon(Icons.delete_outline, color: kGrey), onPressed: () async { await Prefs.clearSearch(); _load(); }),
            ]),
            const SizedBox(height: 8),
            if (_history.isEmpty)
              Text(Lang.t('nothingSearched'), style: const TextStyle(color: kGrey))
            else
              Wrap(spacing: 8, runSpacing: 8, children: _history.map((h) => InputChip(
                label: Text(h), backgroundColor: kCard2,
                deleteIcon: const Icon(Icons.close, size: 16),
                onDeleted: () async { await Prefs.removeSearch(h); _load(); },
                onPressed: () { _ctrl.text = h; setState(() => _q = h); _searchTmdb(h); },
              )).toList()),
            const SizedBox(height: 24),
            Text(Lang.t('popularSearches'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            ...popular.take(7).map((m) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: ClipRRect(borderRadius: BorderRadius.circular(6), child: CachedPoster(url: m.posterUrl, width: 50, height: 70, cacheWidth: 200)),
              title: Row(children: [Expanded(child: Text(m.title)), Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2), decoration: BoxDecoration(color: m.rating >= 8.5 ? Colors.red : Colors.orange.shade200, borderRadius: BorderRadius.circular(4)), child: Text(m.rating >= 8.5 ? 'HOT' : 'TOP', style: const TextStyle(fontSize: 11, color: Colors.black, fontWeight: FontWeight.bold)))]),
              subtitle: Text(m.category),
              trailing: IconButton(icon: Icon(Icons.play_arrow, color: kText), onPressed: () => _open(m)),
              onTap: () => _open(m),
            )),
          ] else ...[
            if (results.isEmpty) ...[
              Text(Lang.tr('noExactMatch', '{q}', _q), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              Text(Lang.t('relatedMovies'), style: const TextStyle(color: kGrey)),
              const SizedBox(height: 12),
              GridView.builder(
                shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, childAspectRatio: 0.62, crossAxisSpacing: 8, mainAxisSpacing: 12),
                itemCount: popular.length,
                itemBuilder: (context, i) => MovieCard(movie: popular[i], width: double.infinity),
              ),
            ] else
              GridView.builder(
                shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, childAspectRatio: 0.62, crossAxisSpacing: 8, mainAxisSpacing: 12),
                itemCount: results.length,
                itemBuilder: (context, i) => MovieCard(movie: results[i], width: double.infinity),
              ),
          ],
        ]),
      ),
    );
  }
}

class DetailsScreen extends StatefulWidget {
  final Movie movie;
  const DetailsScreen({super.key, required this.movie});
  @override
  State<DetailsScreen> createState() => _DetailsScreenState();
}
class _DetailsScreenState extends State<DetailsScreen> {
  bool _fav = false;
  @override
  void initState() {
    super.initState();
    _loadFav();
  }
  Future<void> _loadFav() async {
    final p = await SharedPreferences.getInstance();
    setState(() => _fav = (p.getStringList('favorites') ?? []).contains(widget.movie.id));
  }
  Future<void> _toggleFav() async {
    final p = await SharedPreferences.getInstance();
    final list = p.getStringList('favorites') ?? [];
    if (list.contains(widget.movie.id)) { list.remove(widget.movie.id); } else { list.add(widget.movie.id); }
    await p.setStringList('favorites', list);
    setState(() => _fav = !_fav);
  }
  Future<void> _download() async {
    if (widget.movie.videoUrl.isEmpty && widget.movie.episodes.isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(Lang.t('noVideo'))));
      return;
    }
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/flix_${widget.movie.id}.mp4');
      await Dio().download(widget.movie.videoUrl, file.path);
      final p = await SharedPreferences.getInstance();
      final list = p.getStringList('downloaded') ?? [];
      if (!list.contains(widget.movie.id)) list.add(widget.movie.id);
      await p.setStringList('downloaded', list);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(Lang.t('downloadedMsg'))));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Download failed: $e')));
    }
  }

  void _playNow({int episodeIndex = 0}) async {
    final m = widget.movie;
    if (NexStreamHelper.canPlay(m)) {
      Navigator.push(context, MaterialPageRoute(
          builder: (_) => NexStreamPlayerScreen(movie: m, episodeIndex: episodeIndex)));
      return;
    }
    if (m.videoUrl.isEmpty && m.episodes.isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(Lang.t('tmdbOnly'))));
      return;
    }
    final hist = await getWatchHistory();
    final entry = hist.where((e) => e.movieId == m.id).toList();
    final start = entry.isEmpty ? 0 : entry.first.position;
    if (!mounted) return;
    Navigator.push(context, MaterialPageRoute(
        builder: (_) => PlayerScreen(movie: m, startAt: start, episodeIndex: episodeIndex)));
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.movie;
    return Scaffold(
      appBar: AppBar(title: Text(m.title)),
      body: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: FitRectangleImage(url: m.rectangleImageUrl),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(m.title, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              Row(children: [const Icon(Icons.star, color: Colors.amber, size: 18), Text(' ${m.rating}   '), Expanded(child: Text('${m.year}  •  ${m.categoriesText}  •  ${m.language}  •  ${m.type}'))]),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(backgroundColor: kRed, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 14)),
                  onPressed: () => _playNow(),
                  icon: const Icon(Icons.play_arrow, color: Colors.white),
                  label: Text(Lang.t('watchNow'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white)),
                ),
              ),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(child: OutlinedButton.icon(onPressed: _toggleFav, icon: Icon(_fav ? Icons.favorite : Icons.favorite_border, color: kRed), label: Text(_fav ? Lang.t('saved') : Lang.t('favorite')))),
                const SizedBox(width: 10),
                if (!NexStreamHelper.canPlay(m))
                  Expanded(child: OutlinedButton.icon(onPressed: _download, icon: const Icon(Icons.download), label: Text(Lang.t('download')))),
              ]),
              const SizedBox(height: 20),
              Text(Lang.t('description'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text(m.description, style: TextStyle(color: kSubText, height: 1.5)),
              if (m.type == 'TV Show' || m.type == 'Web Series') ...[
                const SizedBox(height: 20),
                Text('${Lang.t('episodes')} (${m.episodes.isNotEmpty ? m.episodes.length : 3})', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                Text(Lang.tr('episodesIn', '{n}', '${m.episodes.isNotEmpty ? m.episodes.length : 3}').replaceAll('{t}', m.type.toLowerCase()), style: const TextStyle(color: kGrey)),
                ...List.generate(m.episodes.isNotEmpty ? m.episodes.length : 3, (i) => ListTile(
                  leading: const Icon(Icons.play_circle_fill, color: kRed),
                  title: Text('${Lang.t('episode')} ${i + 1}'),
                  subtitle: Text(m.type),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _playNow(episodeIndex: i),
                )),
              ],
            ]),
          ),
        ]),
      ),
    );
  }
}

// ---------------- NATIVE PLAYER (Admin Movies) ----------------
class PlayerScreen extends StatefulWidget {
  final Movie movie; final int startAt; final int episodeIndex;
  const PlayerScreen({super.key, required this.movie, this.startAt = 0, this.episodeIndex = 0});
  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}
class _PlayerScreenState extends State<PlayerScreen> {
  VideoPlayerController? _c;
  bool _showControls = true;
  String _quality = 'Auto';
  late int _episodeIndex;
  String? _flash;
  Timer? _flashTimer;
  bool _advancing = false;
  List<String> get _episodeUrls => widget.movie.episodes.isNotEmpty ? widget.movie.episodes : [widget.movie.videoUrl];
  bool get _isSeries => widget.movie.type == 'TV Show' || widget.movie.type == 'Web Series';
  @override
  void initState() {
    super.initState();
    _episodeIndex = widget.episodeIndex.clamp(0, _episodeUrls.length - 1);
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    _init(_episodeUrls[_episodeIndex]);
  }
  Future<void> _init(String url) async {
    final old = _c; await old?.dispose();
    final c = VideoPlayerController.networkUrl(Uri.parse(url));
    await c.initialize();
    if (widget.startAt > 0 && _episodeIndex == widget.episodeIndex) await c.seekTo(Duration(seconds: widget.startAt));
    c.play();
    c.addListener(() {
      if (!mounted) return;
      if (c.value.isInitialized && c.value.duration.inSeconds > 0 &&
          c.value.position.inSeconds >= c.value.duration.inSeconds &&
          !c.value.isPlaying && !_advancing) {
        _playNext(auto: true);
      }
      if (mounted) setState(() {});
    });
    setState(() => _c = c);
  }
  Future<void> _playEpisode(int index) async {
    if (index < 0 || index >= _episodeUrls.length) return;
    _advancing = true;
    setState(() => _episodeIndex = index);
    await _init(_episodeUrls[index]);
    _advancing = false;
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${Lang.t('playingEpisode')} ${index + 1}'), duration: const Duration(seconds: 2)));
  }
  void _playNext({bool auto = false}) {
    if (_episodeIndex + 1 < _episodeUrls.length) {
      _playEpisode(_episodeIndex + 1);
    } else if (!auto && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(Lang.t('lastEpisode'))));
    }
  }
  @override
  void dispose() {
    _flashTimer?.cancel();
    final c = _c;
    if (c != null && c.value.isInitialized) {
      saveWatchPosition(widget.movie.id, c.value.position.inSeconds, c.value.duration.inSeconds);
    }
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    c?.dispose();
    super.dispose();
  }
  void _seek(int seconds) {
    final c = _c; if (c == null) return;
    final target = c.value.position + Duration(seconds: seconds);
    c.seekTo(target < Duration.zero ? Duration.zero : target);
    _flashTimer?.cancel();
    setState(() => _flash = seconds < 0 ? '-10s' : '+10s');
    _flashTimer = Timer(const Duration(milliseconds: 800), () { if (mounted) setState(() => _flash = null); });
  }
  @override
  Widget build(BuildContext context) {
    final c = _c;
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        onTap: () => setState(() => _showControls = !_showControls),
        onDoubleTapDown: (details) {
          final width = MediaQuery.of(context).size.width;
          _seek(details.globalPosition.dx < width / 2 ? -10 : 10);
          setState(() => _showControls = true);
        },
        child: Stack(children: [
          Center(child: c == null || !c.value.isInitialized ? const CircularProgressIndicator(color: kRed) : AspectRatio(aspectRatio: c.value.aspectRatio, child: VideoPlayer(c))),
          if (_flash != null)
            Center(child: Container(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8), decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(20)), child: Text(_flash!, style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)))),
          if (_showControls && c != null && c.value.isInitialized) ...[
            Positioned(top: 16, left: 12, child: Row(children: [
              IconButton(icon: const Icon(Icons.arrow_back, color: Colors.white), onPressed: () => Navigator.pop(context)),
              Expanded(child: Text(_isSeries ? '${widget.movie.title} • ${Lang.t('episode')} ${_episodeIndex + 1}' : widget.movie.title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold), overflow: TextOverflow.ellipsis)),
              PopupMenuButton<String>(
                icon: const Icon(Icons.settings, color: Colors.white),
                onSelected: (q) {
                  setState(() => _quality = q);
                  if (q != 'Auto' && widget.movie.qualities.containsKey(q)) {
                    final pos = c.value.position.inSeconds;
                    _init(widget.movie.qualities[q]!).then((_) => _c?.seekTo(Duration(seconds: pos)));
                  }
                },
                itemBuilder: (_) => ['Auto', ...widget.movie.qualities.keys].map((q) => PopupMenuItem(value: q, child: Text(q))).toList(),
              ),
            ])),
            Center(
              child: IconButton(iconSize: 72, icon: Icon(c.value.isPlaying ? Icons.pause_circle_filled : Icons.play_circle_filled, color: Colors.white), onPressed: () => c.value.isPlaying ? c.pause() : c.play()),
            ),
            Positioned(bottom: 12, left: 16, right: 16, child: Column(children: [
              Row(children: [
                Text(fmtTime(c.value.position.inSeconds), style: const TextStyle(color: Colors.white)),
                Expanded(child: Slider(
                  value: c.value.position.inSeconds.toDouble().clamp(0.0, c.value.duration.inSeconds.toDouble()).toDouble(),
                  max: c.value.duration.inSeconds.toDouble() == 0 ? 1.0 : c.value.duration.inSeconds.toDouble(),
                  activeColor: kRed,
                  onChanged: (v) => c.seekTo(Duration(seconds: v.toInt())),
                )),
                Text(fmtTime(c.value.duration.inSeconds), style: const TextStyle(color: Colors.white)),
                const SizedBox(width: 8),
                Text(_quality, style: const TextStyle(color: Colors.white70, fontSize: 12)),
              ]),
              if (_isSeries)
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Text('${Lang.t('episode')} ${_episodeIndex + 1} of ${_episodeUrls.length}', style: const TextStyle(color: Colors.white70)),
                  if (_episodeIndex + 1 < _episodeUrls.length) ...[
                    const SizedBox(width: 12),
                    TextButton.icon(onPressed: () => _playNext(), icon: const Icon(Icons.skip_next, color: Colors.white, size: 18), label: Text(Lang.t('nextEpisode'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
                  ],
                ]),
            ])),
          ],
        ]),
      ),
    );
  }
}

class MeScreen extends StatefulWidget {
  const MeScreen({super.key});
  @override
  State<MeScreen> createState() => _MeScreenState();
}
class _MeScreenState extends State<MeScreen> {
  String _username = '...';
  int _taps = 0;
  bool _vipActive = false;
  @override
  void initState() {
    super.initState();
    Prefs.username().then((u) { if (mounted) setState(() => _username = u); });
    Prefs.isVipActive().then((v) { if (mounted) setState(() => _vipActive = v); });
  }
  void _onAvatarTap() async {
    _taps++;
    if (_taps >= 5) {
      _taps = 0;
      final pinCtrl = TextEditingController();
      final entered = await showDialog<String>(context: context, builder: (_) => AlertDialog(
        title: Text(Lang.t('adminPin')),
        content: TextField(controller: pinCtrl, obscureText: true, keyboardType: TextInputType.number, decoration: InputDecoration(hintText: Lang.t('enterPin'))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(Lang.t('cancel'))),
          TextButton(onPressed: () => Navigator.pop(context, pinCtrl.text), child: Text(Lang.t('unlock'))),
        ],
      ));
      if (entered == null) return;
      final correct = await Prefs.adminPin();
      if (!mounted) return;
      if (entered == correct) {
        Navigator.push(context, MaterialPageRoute(builder: (_) => const AdminScreen()));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(Lang.t('wrongPin'))));
      }
    }
  }
  Widget _tile(IconData icon, String title, VoidCallback onTap) => ListTile(
    leading: Icon(icon, color: kGrey), title: Text(title),
    trailing: const Icon(Icons.chevron_right, color: kGrey), onTap: onTap,
  );
  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        child: Column(children: [
          const SizedBox(height: 16),
          GestureDetector(
            onTap: _onAvatarTap,
            child: CircleAvatar(radius: 40, backgroundColor: kCard2, child: Icon(Icons.person, size: 44, color: kGrey)),
          ),
          const SizedBox(height: 8),
          Text(_username, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          Text(Lang.t('meMovie'), style: const TextStyle(color: kGrey)),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFFE8C88A), Color(0xFFD9A86A)]), borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_vipActive ? Lang.t('vipActive') : Lang.t('vipJoin'), style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
                  if (!_vipActive) Text(Lang.t('vipDiscount'), style: const TextStyle(color: Colors.black54)),
                ])),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.white),
                  onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => _vipActive ? const OrderListScreen() : const VipScreen())),
                  child: Text(_vipActive ? Lang.t('orderList') : Lang.t('subscribe'), style: const TextStyle(color: Colors.black)),
                ),
              ]),
            ),
          ),
          const SizedBox(height: 16),
          _tile(Icons.share, Lang.t('tileShare'), () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ShareScreen()))),
          _tile(Icons.language, Lang.t('tileLanguage'), () async {
            final code = await showDialog<String>(context: context, builder: (_) => SimpleDialog(
              title: Text(Lang.t('chooseLanguage')),
              children: [
                SimpleDialogOption(child: const Text('English'), onPressed: () => Navigator.pop(context, 'en')),
                SimpleDialogOption(child: const Text('हिन्दी (Hindi)'), onPressed: () => Navigator.pop(context, 'hi')),
              ],
            ));
            if (code != null) {
              await Lang.set(code);
              if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${Lang.t('languageSet')} ${code == 'hi' ? 'Hindi' : 'English'}')));
            }
          }),
          _tile(Icons.history, Lang.t('tileHistory'), () => Navigator.push(context, MaterialPageRoute(builder: (_) => const HistoryScreen()))),
          _tile(Icons.download, Lang.t('tileDownloads'), () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DownloadsScreen()))),
          _tile(Icons.favorite_border, Lang.t('tileFavorites'), () => Navigator.push(context, MaterialPageRoute(builder: (_) => const FavoritesScreen()))),
          _tile(Icons.receipt_long, Lang.t('tileOrders'), () => Navigator.push(context, MaterialPageRoute(builder: (_) => const OrderListScreen()))),
          _tile(Icons.feedback_outlined, Lang.t('tileFeedback'), () {
            showDialog(context: context, builder: (_) => AlertDialog(title: Text(Lang.t('feedback')), content: TextField(decoration: InputDecoration(hintText: Lang.t('feedbackHint'))), actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(Lang.t('send')))]));
          }),
          _tile(Icons.support_agent, Lang.t('tileSupport'), () {
            showDialog(context: context, builder: (_) => AlertDialog(title: Text(Lang.t('customerService')), content: Text(Lang.t('customerServiceBody'))));
          }),
        ]),
      ),
    );
  }
}

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});
  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}
class _HistoryScreenState extends State<HistoryScreen> {
  List<Movie> _movies = [];
  List<WatchEntry> _entries = [];
  Map<String, Movie> _watched = {};
  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    _entries = await getWatchHistory();
    _watched = await loadWatchedMovies();
    if (mounted) setState(() {});
    _movies = await MovieRepo.getAll();
    if (mounted) setState(() {});
  }
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(Lang.t('history')), actions: [IconButton(icon: const Icon(Icons.edit), onPressed: () async { final p = await SharedPreferences.getInstance(); await p.remove('watch_history'); _load(); })]),
      body: _entries.isEmpty
          ? Center(child: Text(Lang.t('noHistory'), textAlign: TextAlign.center, style: const TextStyle(color: kGrey)))
          : ListView.builder(
              itemCount: _entries.length,
              itemBuilder: (context, i) {
                final e = _entries[i];
                final m = _movies.where((x) => x.id == e.movieId).toList();
                final movie = m.isNotEmpty ? m.first : _watched[e.movieId];
                if (movie == null) return const SizedBox.shrink();
                final remaining = (e.duration - e.position).clamp(0, e.duration).toInt();
                return ListTile(
                  leading: ClipRRect(borderRadius: BorderRadius.circular(6), child: CachedPoster(url: movie.posterUrl, width: 60, height: 85, cacheWidth: 200)),
                  title: Text(movie.title),
                  subtitle: Text('${Lang.t('remaining')} ${fmtTime(remaining)}', style: const TextStyle(color: Colors.red)),
                  trailing: IconButton(icon: const Icon(Icons.delete_outline, color: kGrey), onPressed: () async { await removeWatch(e.movieId); _load(); }),
                  onTap: () {
                    Navigator.push(context, MaterialPageRoute(builder: (_) => DetailsScreen(movie: movie)));
                  },
                );
              },
            ),
    );
  }
}

class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({super.key});
  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}
class _DownloadsScreenState extends State<DownloadsScreen> {
  List<Movie> _movies = [];
  List<String> _downloaded = [];
  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    _movies = await MovieRepo.getAll();
    final p = await SharedPreferences.getInstance();
    _downloaded = p.getStringList('downloaded') ?? [];
    if (mounted) setState(() {});
  }
  @override
  Widget build(BuildContext context) {
    final downloadedMovies = _movies.where((m) => _downloaded.contains(m.id)).toList();
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(title: Text(Lang.t('myDownloads')), actions: [TextButton(onPressed: () {}, child: Text('Edit', style: TextStyle(color: kText)) )], bottom: TabBar(tabs: [Tab(text: Lang.t('downloading')), Tab(text: Lang.t('downloaded'))])),
        body: TabBarView(children: [
          Center(child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [const Icon(Icons.movie, size: 64, color: kGrey), const SizedBox(height: 12), Text(Lang.t('noContent'), style: const TextStyle(color: kGrey))])),
          downloadedMovies.isEmpty
              ? Center(child: Text(Lang.t('noDownloads'), textAlign: TextAlign.center, style: const TextStyle(color: kGrey)))
              : ListView.builder(itemCount: downloadedMovies.length, itemBuilder: (context, i) {
                  final m = downloadedMovies[i];
                  return ListTile(
                    leading: ClipRRect(borderRadius: BorderRadius.circular(6), child: CachedPoster(url: m.posterUrl, width: 60, height: 85, cacheWidth: 200)),
                    title: Text(m.title), subtitle: Text(Lang.t('downloadedTap')),
                    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DetailsScreen(movie: m))),
                  );
                }),
        ]),
      ),
    );
  }
}

class FavoritesScreen extends StatelessWidget {
  const FavoritesScreen({super.key});
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(Lang.t('myFavorites'))),
      body: FutureBuilder<List<Movie>>(
        future: MovieRepo.getAll(),
        builder: (context, snap) {
          if (!snap.hasData) return const Center(child: CircularProgressIndicator(color: kRed));
          return FutureBuilder<List<String>>(
            future: SharedPreferences.getInstance().then((p) => p.getStringList('favorites') ?? []),
            builder: (context, favSnap) {
              final favs = snap.data!.where((m) => (favSnap.data ?? []).contains(m.id)).toList();
              if (favs.isEmpty) return Center(child: Text(Lang.t('noFavorites'), style: const TextStyle(color: kGrey)));
              return GridView.builder(padding: const EdgeInsets.all(12), gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, childAspectRatio: 0.62, crossAxisSpacing: 8, mainAxisSpacing: 12), itemCount: favs.length, itemBuilder: (context, i) => MovieCard(movie: favs[i], width: double.infinity));
            },
          );
        },
      ),
    );
  }
}

class OrderListScreen extends StatelessWidget {
  const OrderListScreen({super.key});

  String _dateOnly(String iso) => iso.isEmpty ? '-' : iso.split('T').first;
  String _expiryDate(String ms) {
    final v = int.tryParse(ms) ?? 0;
    if (v <= 0) return '-';
    return DateTime.fromMillisecondsSinceEpoch(v).toString().split(' ').first;
  }

  Widget _row(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          Expanded(child: Text(label, style: const TextStyle(color: kGrey))),
          Text(value, style: const TextStyle(fontWeight: FontWeight.bold)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(Lang.t('orderList'))),
      body: FutureBuilder<Map<String, String>>(
        future: Prefs.vipOrder(),
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator(color: kRed));
          }
          final order = snap.data ?? {};
          final plan = order['plan'] ?? '';
          if (plan.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  const Icon(Icons.receipt_long, size: 64, color: kGrey),
                  const SizedBox(height: 16),
                  Text(Lang.t('notPurchased'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold), textAlign: TextAlign.center),
                  const SizedBox(height: 8),
                  Text(Lang.t('notPurchasedSub'), style: const TextStyle(color: kGrey), textAlign: TextAlign.center),
                ]),
              ),
            );
          }
          final amount = order['amount'] ?? '0';
          final utr = order['utr'] ?? '';
          final date = _dateOnly(order['date'] ?? '');
          final expiry = _expiryDate(order['expiry'] ?? '0');
          return Padding(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(color: kCard2, borderRadius: BorderRadius.circular(12)),
                child: Row(children: [
                  const Icon(Icons.workspace_premium, color: Colors.amber, size: 40),
                  const SizedBox(width: 16),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${Lang.t('purchasedPlan')} $plan', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                    Text(Lang.t('statusPurchased'), style: const TextStyle(color: Colors.green)),
                  ])),
                ]),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(color: kCard2, borderRadius: BorderRadius.circular(12)),
                child: Column(children: [
                  _row(Lang.t('orderAmount'), '\u20B9$amount.00'),
                  const Divider(color: kGrey),
                  _row(Lang.t('orderDate'), date),
                  const Divider(color: kGrey),
                  _row(Lang.t('orderExpiry'), expiry),
                  if (utr.isNotEmpty) ...[
                    const Divider(color: kGrey),
                    _row(Lang.t('orderUtr'), utr),
                  ],
                ]),
              ),
            ]),
          );
        },
      ),
    );
  }
}

class VipScreen extends StatefulWidget {
  const VipScreen({super.key});
  @override
  State<VipScreen> createState() => _VipScreenState();
}
class _VipScreenState extends State<VipScreen> {
  int _selected = 2;
  final _plans = [
    ('1 Month', 50, 100, 1), ('3 Months', 150, 300, 3),
    ('6 Months', 300, 600, 6), ('12 Months', 600, 1200, 12),
  ];

  String _upiUri() {
    final plan = _plans[_selected];
    return 'upi://pay?pa=${Uri.encodeComponent(kUpiId)}'
        '&pn=${Uri.encodeComponent(kUpiPayee)}'
        '&am=${plan.$2}.00&cu=INR'
        '&tn=${Uri.encodeComponent('Flix VIP ${plan.$1}')}';
  }

  Future<void> _payViaUpi() async {
    final uri = Uri.parse(_upiUri());
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(Lang.t('noUpiApp'))));
    }
  }

  Future<void> _confirmPayment() async {
    final plan = _plans[_selected];
    final utrCtrl = TextEditingController();
    final utr = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(Lang.t('confirmTitle')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${Lang.t('payExact')}: \u20B9${plan.$2}.00'),
            const SizedBox(height: 12),
            TextField(
              controller: utrCtrl,
              decoration: InputDecoration(hintText: Lang.t('utrHint'), border: const OutlineInputBorder()),
            ),
            const SizedBox(height: 8),
            Text(Lang.t('utrHelp'), style: const TextStyle(color: kGrey, fontSize: 12)),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(Lang.t('cancel'))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: kRed, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(context, utrCtrl.text.trim()),
            child: Text(Lang.t('activate')),
          ),
        ],
      ),
    );
    if (utr == null) return;
    await Prefs.saveVipOrder(plan: plan.$1, amount: plan.$2, months: plan.$4, utr: utr);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(Lang.t('vipActivated'))));
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plans[_selected];
    return Scaffold(
      appBar: AppBar(title: Text(Lang.t('payment'))),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [Color(0xFFE8C88A), Color(0xFFD9A86A)]),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Center(child: Text(Lang.t('vipBenefits'), style: const TextStyle(color: Colors.brown, fontSize: 20, fontWeight: FontWeight.bold))),
              const SizedBox(height: 16),
              Text(Lang.t('benefit1'), style: const TextStyle(color: Colors.brown)),
              const SizedBox(height: 8),
              Text(Lang.t('benefit2'), style: const TextStyle(color: Colors.brown)),
              const SizedBox(height: 8),
              Text(Lang.t('benefit3'), style: const TextStyle(color: Colors.brown)),
            ]),
          ),
          const SizedBox(height: 16),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, childAspectRatio: 1.4, crossAxisSpacing: 12, mainAxisSpacing: 12),
            itemCount: _plans.length,
            itemBuilder: (context, i) {
              final p = _plans[i];
              final sel = i == _selected;
              return GestureDetector(
                onTap: () => setState(() => _selected = i),
                child: Container(
                  decoration: BoxDecoration(color: sel ? Colors.white : const Color(0xFF1E2A4A), borderRadius: BorderRadius.circular(12)),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Text(p.$1, style: TextStyle(color: sel ? Colors.brown : Colors.white)),
                    Text('\u20B9 ${p.$2}.00', style: TextStyle(color: Colors.orange.shade700, fontSize: 20, fontWeight: FontWeight.bold)),
                    Text('\u20B9${p.$3}.00', style: TextStyle(color: sel ? Colors.grey : Colors.white54, decoration: TextDecoration.lineThrough)),
                  ]),
                ),
              );
            },
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(color: kCard2, borderRadius: BorderRadius.circular(16)),
            child: Column(children: [
              Text('\u20B9 ${plan.$2}.00   ${plan.$1}', style: const TextStyle(color: Colors.red, fontWeight: FontWeight.bold, fontSize: 20)),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                child: QrImageView(
                  data: _upiUri(),
                  version: QrVersions.auto,
                  size: 200,
                  backgroundColor: Colors.white,
                ),
              ),
              const SizedBox(height: 8),
              Text(Lang.t('scanQr'), style: const TextStyle(color: kGrey)),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    decoration: BoxDecoration(color: kBg, borderRadius: BorderRadius.circular(10)),
                    child: Text(kUpiId, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  icon: Icon(Icons.copy, color: kText),
                  tooltip: Lang.t('copyUpi'),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: kUpiId));
                    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(Lang.t('copied'))));
                  },
                ),
              ]),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: Colors.green.withOpacity(0.12), borderRadius: BorderRadius.circular(12)),
                child: Row(children: [
                  const Icon(Icons.verified_user, color: Colors.green),
                  const SizedBox(width: 10),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(Lang.t('paySecureTitle'), style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 2),
                    Text(Lang.t('paySecureBody'), style: const TextStyle(color: kGrey, fontSize: 12)),
                  ])),
                ]),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: kRed, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 14)),
                  onPressed: _payViaUpi,
                  child: Text(Lang.t('payInUpi'), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed: _confirmPayment,
                  child: Text(Lang.t('iHavePaid'), style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
              ),
              const SizedBox(height: 8),
              Text('${Lang.t('payExact')}: \u20B9${plan.$2}.00', style: const TextStyle(color: kGrey, fontSize: 12), textAlign: TextAlign.center),
            ]),
          ),
        ]),
      ),
    );
  }
}

class ShareScreen extends StatefulWidget {
  const ShareScreen({super.key});
  @override
  State<ShareScreen> createState() => _ShareScreenState();
}
class _ShareScreenState extends State<ShareScreen> {
  String _username = '';
  String _downloadLink = '';
  int _invited = 0;
  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    _username = await Prefs.username();
    _invited = await Prefs.invitedCount();
    _downloadLink = await Prefs.downloadLink();
    if (mounted) setState(() {});
  }
  @override
  Widget build(BuildContext context) {
    final days = Prefs.adFreeDays(_invited);
    return Scaffold(
      appBar: AppBar(title: Text(Lang.t('promotion')), actions: [TextButton(onPressed: () {}, child: Text(Lang.t('promotionRecord'), style: TextStyle(color: kText)))]),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(color: kCard2, borderRadius: BorderRadius.circular(16)),
            child: Column(children: [
              Text(Lang.tr('promoted', '{n}', '$_invited'), style: const TextStyle(fontSize: 18)),
              Text(Lang.tr('daysAdFree', '{n}', '$days'), style: const TextStyle(color: kGrey)),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                child: Column(children: [
                  QrImageView(
                    data: _username.isEmpty ? 'FLIX' : _username.toUpperCase(),
                    version: QrVersions.auto,
                    size: 180,
                    backgroundColor: Colors.white,
                    eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Colors.black),
                    dataModuleStyle: const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: Colors.black),
                  ),
                  const SizedBox(height: 8),
                  Text('${Lang.t('myCode')} ${_username.toUpperCase()}', style: const TextStyle(color: Colors.grey)),
                ]),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: kRed, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 14)),
                  onPressed: () async {
                    final code = _username.toUpperCase();
                    final latest = await UpdateChecker.fetchLatest();
                    final apkLink = latest?.apkUrl ?? (_downloadLink.isNotEmpty ? _downloadLink : '');
                    final linkLine = apkLink.isNotEmpty
                        ? 'Download Flix APK here: $apkLink'
                        : 'Download link: no release APK yet. Download the latest flix-apk artifact from GitHub Actions, or set a link in Admin > App download link.';
                    final message = 'Hey! Download Flix and watch movies, TV shows and web series.\n\n'
                        'Use my invitation code: $code\n'
                        'When you download with my code, I get ad-free days, and you get Flix too.\n\n'
                        '$linkLine\n\n'
                        'Join Flix now and start watching!';
                    await SharePlus.instance.share(ShareParams(text: message));
                  },
                  child: Text(Lang.t('shareNow'), style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white)),
                ),
              ),
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('The share message uses the direct APK download link from the latest GitHub release. If no release exists yet, set a link in Admin panel > App download link as a backup.', textAlign: TextAlign.center, style: TextStyle(color: kGrey, fontSize: 12)),
              ),
              TextButton(onPressed: () async { await Prefs.addInvite(); _load(); }, child: const Text('Demo: mark 1 friend as joined', style: TextStyle(color: kGrey))),
            ]),
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(color: kCard2, borderRadius: BorderRadius.circular(16)),
            child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Center(child: Text('Promotion Description', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold))),
              SizedBox(height: 12),
              Text('1. For every successful promotion of 1 person, 3 days of free advertising will be given, which can be stacked infinitely~'),
              SizedBox(height: 10),
              Text('2. A total of 3 people have been promoted, and an extra 5 days of free advertising~'),
              SizedBox(height: 10),
              Text('3. A total of 5 people have been promoted, and an extra 10 days of free advertising~'),
              SizedBox(height: 10),
              Text('4. A total of 7 people have been promoted, and an extra 15 days of free advertising~'),
              SizedBox(height: 10),
              Text('5. A total of 10 people have been promoted, and an extra 3650 days of free advertising~'),
            ]),
          ),
        ]),
      ),
    );
  }
}

class AdminScreen extends StatefulWidget {
  const AdminScreen({super.key});
  @override
  State<AdminScreen> createState() => _AdminScreenState();
}
class _AdminScreenState extends State<AdminScreen> {
  final _title = TextEditingController();
  final _desc = TextEditingController();
  final _year = TextEditingController(text: '2025');
  final _lang = TextEditingController(text: 'Hindi');
  final _rating = TextEditingController(text: '8.0');
  final _poster = TextEditingController();
  final _video = TextEditingController();
  final _q720 = TextEditingController();
  final _q1080 = TextEditingController();
  final _episodes = TextEditingController();
  final _pin = TextEditingController();
  final _downloadLink = TextEditingController();
  final Set<String> _selectedCategories = {'Action'};
  String _type = 'Movie';
  bool _trending = false;
  List<Movie> _movies = [];
  final _categories = ['Action', 'Romance', 'Thriller', 'Adventure', 'Horror', 'Family', 'Comedy', 'Drama'];

  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    _movies = await MovieRepo.getAll();
    _downloadLink.text = await Prefs.downloadLink();
    if (mounted) setState(() {});
  }

  Widget _field(TextEditingController c, String label) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: TextField(controller: c, decoration: InputDecoration(labelText: label, border: const OutlineInputBorder())),
  );

  Future<void> _addMovie() async {
    if (_title.text.isEmpty || _video.text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Title and Video link are required')));
      return;
    }
    final qualities = <String, String>{};
    if (_q720.text.isNotEmpty) qualities['720p'] = _q720.text;
    if (_q1080.text.isNotEmpty) qualities['1080p'] = _q1080.text;
    final episodeLinks = _episodes.text.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (_selectedCategories.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Select at least one category')));
      return;
    }
    final cats = _selectedCategories.toList();
    final m = Movie(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      title: _title.text, description: _desc.text, category: cats.first,
      language: _lang.text, posterUrl: _poster.text, videoUrl: _video.text,
      type: _type, year: int.tryParse(_year.text) ?? 2025,
      rating: double.tryParse(_rating.text) ?? 8.0, isTrending: _trending, qualities: qualities,
      episodes: episodeLinks, categories: cats,
    );
    await MovieRepo.addMovie(m);
    _title.clear(); _desc.clear(); _poster.clear(); _video.clear(); _q720.clear(); _q1080.clear(); _episodes.clear();
    setState(() => _trending = false);
    _load();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Movie added. It will now appear on Home / Categories.')));
  }

  @override
  Widget build(BuildContext context) {
    final trendingCount = _movies.where((m) => m.isTrending).length;
    return Scaffold(
      appBar: AppBar(title: const Text('Admin Panel')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Add Movie / Web Series', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
          const Text('Video link = YOUR hosted video link (Firebase Storage / your server). Only add videos you own or have a licence for.', style: TextStyle(color: kGrey, fontSize: 12)),
          const SizedBox(height: 12),
          _field(_title, 'Title'),
          _field(_desc, 'Description'),
          DropdownButtonFormField<String>(value: _type, decoration: const InputDecoration(labelText: 'Type', border: OutlineInputBorder()), items: const [DropdownMenuItem(value: 'Movie', child: Text('Movie')), DropdownMenuItem(value: 'TV Show', child: Text('TV Show')), DropdownMenuItem(value: 'Web Series', child: Text('Web Series'))], onChanged: (v) => setState(() => _type = v!)),
          const SizedBox(height: 12),
          const Text('Categories (tap to select more than one, e.g. Romance + Thriller)', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: _categories.map((c) => FilterChip(
            label: Text(c), selected: _selectedCategories.contains(c),
            selectedColor: kCard2,
            labelStyle: TextStyle(color: _selectedCategories.contains(c) ? kText : kGrey, fontWeight: _selectedCategories.contains(c) ? FontWeight.bold : FontWeight.normal),
            onSelected: (_) => setState(() {
              if (_selectedCategories.contains(c)) { _selectedCategories.remove(c); } else { _selectedCategories.add(c); }
            }),
          )).toList()),
          const SizedBox(height: 10),
          Row(children: [Expanded(child: _field(_year, 'Year')), const SizedBox(width: 10), Expanded(child: _field(_lang, 'Language')), const SizedBox(width: 10), Expanded(child: _field(_rating, 'Rating'))]),
          _field(_poster, 'Poster image link'),
          _field(_video, 'Video link (movie website / hosted video link)'),
          _field(_q720, 'Quality 720p link (optional)'),
          _field(_q1080, 'Quality 1080p link (optional)'),
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: TextField(controller: _episodes, maxLines: 4, decoration: const InputDecoration(labelText: 'Episode links for TV Show / Web Series (one link per line)', border: OutlineInputBorder())),
          ),
          SwitchListTile(title: const Text('Add to Trending (max 5)'), value: _trending, activeColor: kRed, onChanged: (v) => setState(() => _trending = v)),
          SizedBox(width: double.infinity, child: ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: kRed, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 14)), onPressed: _addMovie, child: const Text('Add Movie', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white)))),
          const SizedBox(height: 16),
          const Text('App download link (used in the Share message)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: TextField(controller: _downloadLink, decoration: const InputDecoration(labelText: 'Download page / file link', border: OutlineInputBorder()))),
            const SizedBox(width: 10),
            ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: kRed, foregroundColor: Colors.white), onPressed: () async {
              await Prefs.setDownloadLink(_downloadLink.text.trim());
              if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Download link saved')));
            }, child: const Text('Save link', style: TextStyle(color: Colors.white))),
          ]),
          const SizedBox(height: 16),
          const Text('Change Admin PIN', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: TextField(controller: _pin, obscureText: true, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'New PIN (at least 4 digits)', border: OutlineInputBorder()))),
            const SizedBox(width: 10),
            ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: kRed, foregroundColor: Colors.white), onPressed: () async {
              if (_pin.text.length < 4) { ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('PIN must be at least 4 digits'))); return; }
              await Prefs.setAdminPin(_pin.text);
              _pin.clear();
              if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Admin PIN changed')));
            }, child: const Text('Save PIN', style: TextStyle(color: Colors.white))),
          ]),
          const SizedBox(height: 24),
          Text('Trending Movies ($trendingCount / 5) - tap star to add / remove', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          ..._movies.map((m) => ListTile(
            leading: ClipRRect(borderRadius: BorderRadius.circular(6), child: CachedPoster(url: m.posterUrl, width: 40, height: 60, cacheWidth: 200)),
            title: Text(m.title), subtitle: Text('${m.categoriesText} • ${m.year}'),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(icon: Icon(m.isTrending ? Icons.star : Icons.star_border, color: m.isTrending ? Colors.amber : kGrey), onPressed: () async {
                var ids = _movies.where((x) => x.isTrending).map((x) => x.id).toList();
                if (m.isTrending) { ids.remove(m.id); } else {
                  if (ids.length >= 5) { ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Trending is full - remove one first (max 5)'))); return; }
                  ids.add(m.id);
                }
                await MovieRepo.setTrending(ids); _load();
              }),
              IconButton(icon: const Icon(Icons.delete_outline, color: Colors.red), onPressed: () async { await MovieRepo.deleteMovie(m.id); _load(); }),
            ]),
          )),
        ]),
      ),
    );
  }
}
