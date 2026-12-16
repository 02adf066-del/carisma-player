import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await JustAudioBackground.init(
    androidNotificationChannelId: 'com.carisma.player.audio',
    androidNotificationChannelName: 'Carisma Player Oynatıcı',
    androidNotificationOngoing: true,
  );
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
  runApp(const CarismaPlayerApp());
}

class CarismaPlayerApp extends StatelessWidget {
  const CarismaPlayerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Carisma Player',
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: Colors.black,
      ),
      home: const CarismaPlayerScreen(),
    );
  }
}

class CarismaPlayerScreen extends StatefulWidget {
  const CarismaPlayerScreen({super.key});

  @override
  State<CarismaPlayerScreen> createState() => _CarismaPlayerScreenState();
}

class _CarismaPlayerScreenState extends State<CarismaPlayerScreen>
    with SingleTickerProviderStateMixin {
  final AndroidEqualizer _equalizer = AndroidEqualizer();
  late final AudioPlayer _player;

  List<File> _allTracks = [];
  List<File> _filteredTracks = [];
  List<String> _folders = ['TÜMÜ', '★ FAVORİLER'];
  Set<String> _favoritePaths = {};
  Map<String, List<String>> _customPlaylists = {};
  String _selectedFolder = 'TÜMÜ';
  String _searchQuery = '';
  bool _showVoiceRecordings = false;

  int _currentIndex = -1;
  bool _isPlaying = false;
  bool _isShuffle = false;
  bool _isRepeat = false;
  bool _showEq = false;
  bool _isTurquoise = false;

  Timer? _sleepTimer;
  int _sleepRemainingMinutes = 0;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _volume = 1.0;

  List<double> _eqBands = [0.0, 0.0, 0.0, 0.0, 0.0];
  String _selectedPreset = 'Düz';

  late AnimationController _vizController;
  final math.Random _rng = math.Random();
  final List<double> _bars = List.filled(18, 0.1);

  final TextEditingController _searchCtrl = TextEditingController();
  final ScrollController _marqueeCtrl = ScrollController();
  Timer? _marqueeTimer;

  Color get _ledColor =>
      _isTurquoise ? const Color(0xFF00E5FF) : const Color(0xFF00FF41);
  Color get _ledDim =>
      _isTurquoise ? const Color(0xFF004D56) : const Color(0xFF004D14);
  Color get _bezelBorder => const Color(0xFF2B2F36);
  Color get _bezelBg => const Color(0xFF111317);

  bool _isVoiceRecording(File file) {
    final name = file.path.split('/').last.toLowerCase();
    final path = file.path.toLowerCase();
    if (RegExp(r'^\d{8}_\d{6}\.(aac|m4a|amr|3gp|wav)$').hasMatch(name)) {
      return true;
    }
    if (path.contains('/record') ||
        path.contains('/call') ||
        path.contains('/voice') ||
        path.contains('whatsapp voice')) {
      return true;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    _player = AudioPlayer(
      audioPipeline: AudioPipeline(androidAudioEffects: [_equalizer]),
    );
    _loadPrefs();
    _initAudioListeners();
    _requestAndScan();

    _vizController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 110),
    )..addListener(() {
        if (!mounted) return;
        setState(() {
          if (_isPlaying) {
            for (int i = 0; i < _bars.length; i++) {
              final target = 0.15 + _rng.nextDouble() * 0.85;
              _bars[i] = _bars[i] * 0.4 + target * 0.6;
            }
          } else {
            for (int i = 0; i < _bars.length; i++) {
              _bars[i] = (_bars[i] * 0.7).clamp(0.05, 1.0);
            }
          }
        });
      });
    _vizController.repeat();

    _marqueeTimer = Timer.periodic(const Duration(milliseconds: 60), (_) {
      if (!_marqueeCtrl.hasClients || !_isPlaying) return;
      final max = _marqueeCtrl.position.maxScrollExtent;
      if (max <= 0) return;
      final next = _marqueeCtrl.offset + 1.5;
      if (next >= max) {
        _marqueeCtrl.jumpTo(0);
      } else {
        _marqueeCtrl.jumpTo(next);
      }
    });
  }

  @override
  void dispose() {
    _sleepTimer?.cancel();
    _marqueeTimer?.cancel();
    _marqueeCtrl.dispose();
    _searchCtrl.dispose();
    _vizController.dispose();
    _player.dispose();
    super.dispose();
  }

  Future<void> _loadPrefs() async {
    final sp = await SharedPreferences.getInstance();
    if (!mounted) return;
    final rawPlaylists = sp.getString('cp_custom_playlists');
    Map<String, List<String>> loadedPlaylists = {};
    if (rawPlaylists != null && rawPlaylists.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawPlaylists) as Map<String, dynamic>;
        loadedPlaylists = decoded.map(
          (k, v) => MapEntry(k, List<String>.from(v as List)),
        );
      } catch (_) {}
    }
    setState(() {
      _isTurquoise = sp.getBool('cp_turquoise') ?? false;
      _isShuffle = sp.getBool('cp_shuffle') ?? false;
      _isRepeat = sp.getBool('cp_repeat') ?? false;
      _showEq = sp.getBool('cp_show_eq') ?? false;
      _showVoiceRecordings = sp.getBool('cp_show_recordings') ?? false;
      _favoritePaths = (sp.getStringList('cp_favorites') ?? []).toSet();
      _customPlaylists = loadedPlaylists;
      _rebuildFoldersAndFilter();
    });
  }

  Future<void> _saveCustomPlaylists() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString('cp_custom_playlists', jsonEncode(_customPlaylists));
  }
    Future<void> _toggleTheme() async {
    setState(() => _isTurquoise = !_isTurquoise);
    final sp = await SharedPreferences.getInstance();
    await sp.setBool('cp_turquoise', _isTurquoise);
  }

  Future<void> _toggleRecordings() async {
    setState(() {
      _showVoiceRecordings = !_showVoiceRecordings;
      _currentIndex = -1;
      _rebuildFoldersAndFilter();
    });
    final sp = await SharedPreferences.getInstance();
    await sp.setBool('cp_show_recordings', _showVoiceRecordings);
  }

  Future<void> _toggleFavorite(String path) async {
    setState(() {
      if (_favoritePaths.contains(path)) {
        _favoritePaths.remove(path);
      } else {
        _favoritePaths.add(path);
      }
      _applyFilters();
    });
    final sp = await SharedPreferences.getInstance();
    await sp.setStringList('cp_favorites', _favoritePaths.toList());
  }

  void _createNewPlaylistDialog() {
    final ctrl = TextEditingController();
    int nextNum = 1;
    while (_customPlaylists.containsKey('Çalma Listesi $nextNum')) {
      nextNum++;
    }
    final defaultName = 'Çalma Listesi $nextNum';

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _bezelBg,
        title: Text(
          'Yeni Çalma Listesi',
          style: TextStyle(fontFamily: 'monospace', color: _ledColor, fontSize: 15),
        ),
        content: TextField(
          controller: ctrl,
          style: TextStyle(fontFamily: 'monospace', color: _ledColor, fontSize: 13),
          decoration: InputDecoration(
            hintText: defaultName,
            hintStyle: const TextStyle(color: Colors.white38, fontSize: 12),
            filled: true,
            fillColor: Colors.black,
            border: OutlineInputBorder(borderSide: BorderSide(color: _bezelBorder)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('İptal', style: TextStyle(color: Colors.white54)),
          ),
          TextButton(
            onPressed: () async {
              final name = ctrl.text.trim().isEmpty ? defaultName : ctrl.text.trim();
              setState(() {
                _customPlaylists.putIfAbsent(name, () => []);
                _selectedFolder = name;
                _currentIndex = -1;
                _rebuildFoldersAndFilter();
              });
              await _saveCustomPlaylists();
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: Text(
              'Oluştur',
              style: TextStyle(
                fontFamily: 'monospace',
                fontWeight: FontWeight.bold,
                color: _ledColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _confirmDeletePlaylist(String playlistName) {
    if (!_customPlaylists.containsKey(playlistName)) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _bezelBg,
        title: Text(
          'Listeyi Sil',
          style: TextStyle(fontFamily: 'monospace', color: _ledColor, fontSize: 15),
        ),
        content: Text(
          '"$playlistName" listesini silmek istiyor musunuz? (Şarkılar cihazdan silinmez)',
          style: const TextStyle(fontFamily: 'monospace', color: Colors.white70, fontSize: 12),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Vazgeç', style: TextStyle(color: Colors.white54)),
          ),
          TextButton(
            onPressed: () async {
              setState(() {
                _customPlaylists.remove(playlistName);
                if (_selectedFolder == playlistName) _selectedFolder = 'TÜMÜ';
                _currentIndex = -1;
                _rebuildFoldersAndFilter();
              });
              await _saveCustomPlaylists();
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Sil', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
  }

  void _setSleepTimer(int minutes) {
    _sleepTimer?.cancel();
    if (minutes <= 0) {
      setState(() => _sleepRemainingMinutes = 0);
      return;
    }
    setState(() => _sleepRemainingMinutes = minutes);
    _sleepTimer = Timer.periodic(const Duration(minutes: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() => _sleepRemainingMinutes--);
      if (_sleepRemainingMinutes <= 0) {
        timer.cancel();
        _player.pause();
      }
    });
  }

  void _showSleepTimerDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _bezelBg,
        title: Text(
          'Uyku Zamanlayıcısı',
          style: TextStyle(fontFamily: 'monospace', color: _ledColor, fontSize: 15),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [0, 15, 30, 45, 60].map((m) {
            return ListTile(
              dense: true,
              title: Text(
                m == 0 ? 'Zamanlayıcıyı Kapat' : '$m Dakika Sonra Durdur',
                style: TextStyle(fontFamily: 'monospace', color: _ledColor, fontSize: 13),
              ),
              onTap: () {
                _setSleepTimer(m);
                Navigator.pop(ctx);
              },
            );
          }).toList(),
        ),
      ),
    );
  }

  void _showTrackOptions(File file) {
    final isFav = _favoritePaths.contains(file.path);
    final name = file.path.split('/').last;
    showModalBottomSheet(
      context: context,
      backgroundColor: _bezelBg,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.bold,
                    color: _ledColor,
                  ),
                ),
              ),
              ListTile(
                leading: Icon(isFav ? Icons.star : Icons.star_border, color: _ledColor),
                title: Text(
                  isFav ? 'Favorilerden Çıkar' : 'Favorilere Ekle',
                  style: TextStyle(fontFamily: 'monospace', color: _ledColor),
                ),
                onTap: () {
                  _toggleFavorite(file.path);
                  Navigator.pop(ctx);
                },
              ),
              ..._customPlaylists.keys.map((plName) {
                final inList = _customPlaylists[plName]?.contains(file.path) ?? false;
                return ListTile(
                  leading: Icon(
                    inList ? Icons.playlist_add_check : Icons.playlist_add,
                    color: _ledColor,
                  ),
                  title: Text(
                    inList ? '"$plName" Listesinden Çıkar' : '"$plName" Listesine Ekle',
                    style: TextStyle(fontFamily: 'monospace', color: _ledColor, fontSize: 13),
                  ),
                  onTap: () async {
                    setState(() {
                      final list = _customPlaylists[plName] ?? [];
                      if (inList) {
                        list.remove(file.path);
                      } else {
                        list.add(file.path);
                      }
                      _customPlaylists[plName] = list;
                      _applyFilters();
                    });
                    await _saveCustomPlaylists();
                    if (ctx.mounted) Navigator.pop(ctx);
                  },
                );
              }),
              ListTile(
                leading: const Icon(Icons.delete_forever, color: Colors.redAccent),
                title: const Text(
                  'Dosyayı Cihazdan Sil',
                  style: TextStyle(fontFamily: 'monospace', color: Colors.redAccent),
                ),
                onTap: () async {
                  Navigator.pop(ctx);
                  try {
                    if (await file.exists()) await file.delete();
                    setState(() {
                      _allTracks.removeWhere((f) => f.path == file.path);
                      _favoritePaths.remove(file.path);
                      for (final list in _customPlaylists.values) {
                        list.remove(file.path);
                      }
                      _rebuildFoldersAndFilter();
                    });
                    await _saveCustomPlaylists();
                  } catch (e) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Silinemedi: $e')),
                      );
                    }
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

    void _initAudioListeners() {
    _player.playerStateStream.listen((state) {
      if (!mounted) return;
      setState(() => _isPlaying = state.playing);
      if (state.processingState == ProcessingState.completed) {
        _playNext(auto: true);
      }
    });

    _player.positionStream.listen((pos) {
      if (mounted) setState(() => _position = pos);
    });

    _player.durationStream.listen((dur) {
      if (mounted) setState(() => _duration = dur ?? Duration.zero);
    });
  }

  Future<void> _requestAndScan() async {
    final perms = <Permission>[Permission.audio, Permission.notification];
    if (await Permission.storage.isDenied) perms.add(Permission.storage);
    if (await Permission.manageExternalStorage.isDenied) {
      perms.add(Permission.manageExternalStorage);
    }
    await perms.request();
    await _scanMusic();
  }

  Future<void> _scanMusic() async {
    final Map<String, File> found = {};
    final extRegex = RegExp(
      r'\.(mp3|m4a|mp4|wav|flac|ogg|aac|opus|wma)$',
      caseSensitive: false,
    );

    final roots = <String>['/storage/emulated/0'];

    try {
      final storageDir = Directory('/storage');
      if (await storageDir.exists()) {
        await for (final d
            in storageDir.list(followLinks: false).handleError((_) {})) {
          if (d is Directory &&
              !d.path.endsWith('emulated') &&
              !d.path.endsWith('self')) {
            roots.add(d.path);
          }
        }
      }
    } catch (_) {}

    for (final root in roots) {
      try {
        final dir = Directory(root);
        if (!await dir.exists()) continue;
        await for (final entity in dir
            .list(recursive: true, followLinks: false)
            .handleError((_) {})) {
          if (entity is File &&
              !entity.path.contains('/Android/') &&
              extRegex.hasMatch(entity.path)) {
            found[entity.path] = entity;
          }
        }
      } catch (_) {}
    }

    final sortedTracks = found.values.toList()
      ..sort((a, b) => a.path.split('/').last.toLowerCase().compareTo(
            b.path.split('/').last.toLowerCase(),
          ));

    if (!mounted) return;
    setState(() {
      _allTracks = sortedTracks;
      _rebuildFoldersAndFilter();
    });
  }

  void _rebuildFoldersAndFilter() {
    final Set<String> folderNames = {
      'TÜMÜ',
      '★ FAVORİLER',
      ..._customPlaylists.keys,
    };
    for (final file in _allTracks) {
      if (!_showVoiceRecordings && _isVoiceRecording(file)) continue;
      final parentName = file.parent.path.split('/').last;
      if (parentName.isNotEmpty && parentName != '0') {
        folderNames.add(parentName);
      }
    }
    _folders = folderNames.toList();
    if (!_folders.contains(_selectedFolder)) {
      _selectedFolder = 'TÜMÜ';
    }
    _applyFilters();
  }

  void _applyFilters() {
    _filteredTracks = _allTracks.where((file) {
      if (!_showVoiceRecordings && _isVoiceRecording(file)) return false;

      final fileName = file.path.split('/').last.toLowerCase();
      final parentFolder = file.parent.path.split('/').last;

      final bool matchFolder;
      if (_selectedFolder == 'TÜMÜ') {
        matchFolder = true;
      } else if (_selectedFolder == '★ FAVORİLER') {
        matchFolder = _favoritePaths.contains(file.path);
      } else if (_customPlaylists.containsKey(_selectedFolder)) {
        matchFolder =
            _customPlaylists[_selectedFolder]?.contains(file.path) ?? false;
      } else {
        matchFolder = parentFolder == _selectedFolder;
      }

      final matchQuery =
          _searchQuery.isEmpty || fileName.contains(_searchQuery.toLowerCase());
      return matchFolder && matchQuery;
    }).toList();
  }

  Future<void> _playAt(int index) async {
    if (_filteredTracks.isEmpty) return;
    final target = index < 0
        ? _filteredTracks.length - 1
        : index % _filteredTracks.length;
    setState(() => _currentIndex = target);
    final file = _filteredTracks[target];
    final title = file.path.split('/').last;
    final folder = file.parent.path.split('/').last;
    try {
      await _player.setAudioSource(
        AudioSource.file(
          file.path,
          tag: MediaItem(
            id: file.path,
            album: folder,
            title: title,
            artist: 'Carisma Player',
          ),
        ),
      );
      await _player.play();
      await _applyEqualizerValues();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Dosya çalınamadı: $e')),
        );
      }
    }
  }

  void _playNext({bool auto = false}) {
    if (_filteredTracks.isEmpty) return;
    if (auto && _isRepeat) {
      _playAt(_currentIndex);
      return;
    }
    if (_isShuffle && _filteredTracks.length > 1) {
      int next;
      do {
        next = _rng.nextInt(_filteredTracks.length);
      } while (next == _currentIndex);
      _playAt(next);
    } else {
      _playAt(_currentIndex + 1);
    }
  }

  void _playPrev() {
    if (_filteredTracks.isEmpty) return;
    if (_position.inSeconds > 3) {
      _player.seek(Duration.zero);
    } else {
      _playAt(_currentIndex - 1);
    }
  }

  Future<void> _applyEqualizerValues() async {
    try {
      await _equalizer.setEnabled(true);
      final params = await _equalizer.parameters;
      final bands = params.bands;
      for (int i = 0; i < bands.length && i < _eqBands.length; i++) {
        final gain = _eqBands[i].clamp(params.minDecibels, params.maxDecibels);
        await bands[i].setGain(gain);
      }
    } catch (_) {}
  }

  void _selectPreset(String name) {
    setState(() {
      _selectedPreset = name;
      switch (name) {
        case 'Bass Boost':
          _eqBands = [8.0, 5.0, 0.0, 1.0, 2.0];
          break;
        case 'Rock':
          _eqBands = [5.0, 2.0, -2.0, 3.0, 6.0];
          break;
        case 'Pop':
          _eqBands = [-1.0, 3.0, 5.0, 2.0, -1.0];
          break;
        case 'Arabesk':
          _eqBands = [6.0, 3.0, -1.0, 4.0, 5.0];
          break;
        default:
          _eqBands = [0.0, 0.0, 0.0, 0.0, 0.0];
      }
    });
    _applyEqualizerValues();
  }

  String _formatDuration(Duration d) {
    final mins = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final secs = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  String get _currentTitle {
    if (_currentIndex < 0 || _currentIndex >= _filteredTracks.length) {
      return 'CARISMA PLAYER  ***  ŞARKI SEÇİNİZ  ***';
    }
    final raw = _filteredTracks[_currentIndex].path.split('/').last;
    return '${_currentIndex + 1}. $raw   ***   ';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            _buildHeader(),
            _buildMainDeck(),
            if (_showEq) _buildEqualizerDeck(),
            _buildPlaylistHeader(),
            Expanded(child: _buildPlaylist()),
          ],
        ),
      ),
    );
  }

    Widget _buildHeader() {
    return Container(
      margin: const EdgeInsets.fromLTRB(6, 6, 6, 2),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [_ledDim, const Color(0xFF1A1D24), _ledDim],
        ),
        border: Border.all(color: _bezelBorder, width: 1.5),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
      ),
      child: Row(
        children: [
          Icon(Icons.bolt, color: _ledColor, size: 18),
          const SizedBox(width: 4),
          Text(
            'CARISMA PLAYER',
            style: TextStyle(
              fontFamily: 'monospace',
              fontWeight: FontWeight.w900,
              fontSize: 12,
              letterSpacing: 1.5,
              color: _ledColor,
            ),
          ),
          const Spacer(),
          GestureDetector(
            onTap: _showSleepTimerDialog,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                color: _sleepRemainingMinutes > 0 ? _ledDim : Colors.black,
                border: Border.all(
                  color: _sleepRemainingMinutes > 0 ? _ledColor : _bezelBorder,
                ),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Row(
                children: [
                  Icon(Icons.bedtime, size: 12, color: _ledColor),
                  if (_sleepRemainingMinutes > 0) ...[
                    const SizedBox(width: 3),
                    Text(
                      '${_sleepRemainingMinutes}dk',
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                        color: _ledColor,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: 5),
          GestureDetector(
            onTap: _toggleRecordings,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                color: _showVoiceRecordings ? _ledDim : Colors.black,
                border: Border.all(
                  color: _showVoiceRecordings ? _ledColor : _bezelBorder,
                ),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Icon(
                _showVoiceRecordings ? Icons.mic : Icons.mic_off,
                size: 13,
                color: _showVoiceRecordings ? _ledColor : Colors.white54,
              ),
            ),
          ),
          const SizedBox(width: 5),
          GestureDetector(
            onTap: _toggleTheme,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: Colors.black,
                border: Border.all(color: _ledColor, width: 1),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: _ledColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _isTurquoise ? 'TURKUAZ' : 'YEŞİL',
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 9,
                      fontWeight: FontWeight.bold,
                      color: _ledColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          GestureDetector(
            onTap: _scanMusic,
            child: Icon(Icons.refresh, color: _ledColor, size: 18),
          ),
        ],
      ),
    );
    }
    Widget _buildMainDeck() {
    final maxMs = _duration.inMilliseconds > 0
        ? _duration.inMilliseconds.toDouble()
        : 1.0;
    final curMs = _position.inMilliseconds.toDouble().clamp(0.0, maxMs);

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 6),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: _bezelBg,
        border: Border.all(color: _bezelBorder, width: 1.5),
      ),
      child: Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 122,
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: Colors.black,
                  border: Border.all(color: _bezelBorder, width: 1.5),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Icon(
                          _isPlaying ? Icons.play_arrow : Icons.pause,
                          size: 13,
                          color: _ledColor,
                        ),
                        Text(
                          _formatDuration(_position),
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 22,
                            fontWeight: FontWeight.w900,
                            color: _ledColor,
                            letterSpacing: 1,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 26,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: _bars.map((val) {
                          return Container(
                            width: 4,
                            height: 26 * val,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.bottomCenter,
                                end: Alignment.topCenter,
                                colors: [
                                  _ledColor,
                                  val > 0.8 ? Colors.redAccent : _ledColor,
                                ],
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      height: 28,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      alignment: Alignment.centerLeft,
                      decoration: BoxDecoration(
                        color: Colors.black,
                        border: Border.all(color: _bezelBorder, width: 1.5),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: SingleChildScrollView(
                        controller: _marqueeCtrl,
                        scrollDirection: Axis.horizontal,
                        child: Text(
                          _currentTitle,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: _ledColor,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 5),
                    Row(
                      children: [
                        _badge('128', 'kbps'),
                        const SizedBox(width: 4),
                        _badge('44', 'kHz'),
                        const Spacer(),
                        Text(
                          'STEREO',
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: _ledColor,
                          ),
                        ),
                      ],
                    ),
                                        const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(Icons.volume_up, size: 15, color: _ledColor),
                        Expanded(
                          child: SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              trackHeight: 3,
                              thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 6),
                              overlayShape: SliderComponentShape.noOverlay,
                            ),
                            child: Slider(
                              value: _volume,
                              activeColor: _ledColor,
                              inactiveColor: _ledDim,
                              onChanged: (v) {
                                setState(() => _volume = v);
                                _player.setVolume(v);
                              },
                            ),
                          ),
                        ),
                        GestureDetector(
                          onTap: () async {
                            setState(() => _showEq = !_showEq);
                            final sp = await SharedPreferences.getInstance();
                            await sp.setBool('cp_show_eq', _showEq);
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: _showEq ? _ledDim : Colors.black,
                              border: Border.all(
                                  color: _showEq ? _ledColor : _bezelBorder),
                              borderRadius: BorderRadius.circular(3),
                            ),
                            child: Text(
                              'EQ',
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: _showEq ? _ledColor : Colors.white54,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 5,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 7),
                    overlayShape: SliderComponentShape.noOverlay,
                  ),
                  child: Slider(
                    value: curMs,
                    min: 0,
                    max: maxMs,
                    activeColor: _ledColor,
                    inactiveColor: Colors.black,
                    onChanged: (val) {
                      _player.seek(Duration(milliseconds: val.toInt()));
                    },
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                _formatDuration(_duration),
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11,
                  color: _ledColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _retroBtn(Icons.skip_previous, _playPrev),
              const SizedBox(width: 4),
              _retroBtn(Icons.play_arrow, () {
                if (_currentIndex < 0) {
                  _playAt(0);
                } else {
                  _player.play();
                }
              }),
              const SizedBox(width: 4),
              _retroBtn(Icons.pause, () => _player.pause()),
              const SizedBox(width: 4),
              _retroBtn(Icons.stop, () async {
                await _player.stop();
                await _player.seek(Duration.zero);
              }),
              const SizedBox(width: 4),
              _retroBtn(Icons.skip_next, () => _playNext()),
              const Spacer(),
              _toggleChip('SHUFFLE', _isShuffle, () async {
                setState(() => _isShuffle = !_isShuffle);
                final sp = await SharedPreferences.getInstance();
                await sp.setBool('cp_shuffle', _isShuffle);
              }),
              const SizedBox(width: 4),
              _toggleChip('REPEAT', _isRepeat, () async {
                setState(() => _isRepeat = !_isRepeat);
                final sp = await SharedPreferences.getInstance();
                await sp.setBool('cp_repeat', _isRepeat);
              }),
            ],
          ),
        ],
      ),
    );
    }
  
    Widget _buildEqualizerDeck() {
    const labels = ['60Hz', '230Hz', '910Hz', '3.6k', '14k'];
    const presets = ['Düz', 'Bass Boost', 'Rock', 'Pop', 'Arabesk'];

    return Container(
      margin: const EdgeInsets.fromLTRB(6, 2, 6, 0),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: _bezelBg,
        border: Border.all(color: _bezelBorder, width: 1.5),
      ),
      child: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: presets.map((p) {
                final active = _selectedPreset == p;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: GestureDetector(
                    onTap: () => _selectPreset(p),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: active ? _ledDim : Colors.black,
                        border: Border.all(
                            color: active ? _ledColor : _bezelBorder),
                        borderRadius: BorderRadius.circular(3),
                      ),
                      child: Text(
                        p,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: active ? _ledColor : Colors.white60,
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: List.generate(5, (i) {
              return Column(
                children: [
                  SizedBox(
                    height: 85,
                    child: RotatedBox(
                      quarterTurns: 3,
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 3,
                          thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6),
                          overlayShape: SliderComponentShape.noOverlay,
                        ),
                        child: Slider(
                          value: _eqBands[i],
                          min: -10.0,
                          max: 10.0,
                          activeColor: _ledColor,
                          inactiveColor: Colors.black,
                          onChanged: (v) {
                            setState(() {
                              _selectedPreset = 'Özel';
                              _eqBands[i] = v;
                            });
                            _applyEqualizerValues();
                          },
                        ),
                      ),
                    ),
                  ),
                  Text(
                    labels[i],
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 9,
                      color: _ledColor,
                    ),
                  ),
                ],
              );
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildPlaylistHeader() {
    return Container(
      margin: const EdgeInsets.fromLTRB(6, 4, 6, 0),
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: _bezelBg,
        border: Border.all(color: _bezelBorder, width: 1.5),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Text(
                'PLAYLIST (${_filteredTracks.length})',
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: _ledColor,
                ),
              ),
              const SizedBox(width: 6),
              GestureDetector(
                onTap: _createNewPlaylistDialog,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: _ledDim,
                    border: Border.all(color: _ledColor),
                    borderRadius: BorderRadius.circular(3),
                  ),
                  child: Text(
                    '+ LİSTE',
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: _ledColor,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: SizedBox(
                  height: 28,
                  child: TextField(
                    controller: _searchCtrl,
                    style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                        color: _ledColor),
                    decoration: InputDecoration(
                      hintText: 'Şarkı ara...',
                      hintStyle:
                          const TextStyle(color: Colors.white38, fontSize: 11),
                      filled: true,
                      fillColor: Colors.black,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 0),
                      border: OutlineInputBorder(
                        borderSide: BorderSide(color: _bezelBorder),
                      ),
                    ),
                    onChanged: (val) {
                      setState(() {
                        _searchQuery = val;
                        _applyFilters();
                      });
                    },
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: 24,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: _folders.length,
              itemBuilder: (context, i) {
                final folder = _folders[i];
                final selected = folder == _selectedFolder;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: GestureDetector(
                    onTap: () {
                      setState(() {
                        _selectedFolder = folder;
                        _currentIndex = -1;
                        _applyFilters();
                      });
                    },
                    onLongPress: () => _confirmDeletePlaylist(folder),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: selected ? _ledDim : Colors.black,
                        border: Border.all(
                            color: selected ? _ledColor : _bezelBorder),
                        borderRadius: BorderRadius.circular(3),
                      ),
                      child: Text(
                        folder,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: selected ? _ledColor : Colors.white60,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
    Widget _buildPlaylist() {
    return Container(
      margin: const EdgeInsets.fromLTRB(6, 0, 6, 6),
      decoration: BoxDecoration(
        color: Colors.black,
        border: Border.all(color: _bezelBorder, width: 1.5),
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(6)),
      ),
      child: _filteredTracks.isEmpty
          ? Center(
              child: Text(
                'Müzik dosyası bulunamadı.\nÜst sağdaki yenile simgesine basın.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  color: _ledColor,
                ),
              ),
            )
          : ListView.builder(
              itemCount: _filteredTracks.length,
              itemBuilder: (context, idx) {
                final file = _filteredTracks[idx];
                final name = file.path.split('/').last;
                final active = idx == _currentIndex;
                final isFav = _favoritePaths.contains(file.path);
                return InkWell(
                  onTap: () => _playAt(idx),
                  onLongPress: () => _showTrackOptions(file),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 8),
                    color:
                        active ? _ledDim.withValues(alpha: 0.6) : Colors.black,
                    child: Row(
                      children: [
                        Text(
                          '${(idx + 1).toString().padLeft(2, '0')}. ',
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12,
                            color: active ? Colors.white : _ledColor,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12,
                              fontWeight:
                                  active ? FontWeight.bold : FontWeight.normal,
                              color: active ? Colors.white : _ledColor,
                            ),
                          ),
                        ),
                        if (isFav)
                          Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Icon(Icons.star, size: 14, color: _ledColor),
                          ),
                        if (active)
                          Icon(Icons.graphic_eq, size: 16, color: _ledColor),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }

  Widget _badge(String val, String unit) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black,
        border: Border.all(color: _bezelBorder),
      ),
      child: Row(
        children: [
          Text(
            val,
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 10,
              fontWeight: FontWeight.bold,
              color: _ledColor,
            ),
          ),
          const SizedBox(width: 2),
          Text(
            unit,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 9,
              color: Colors.white54,
            ),
          ),
        ],
      ),
    );
  }

  Widget _retroBtn(IconData icon, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 36,
        height: 30,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF3A3F4B), Color(0xFF1E2229)],
          ),
          border: Border.all(color: Colors.white24),
          borderRadius: BorderRadius.circular(3),
        ),
        child: Icon(icon, size: 18, color: _ledColor),
      ),
    );
  }

  Widget _toggleChip(String label, bool active, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        decoration: BoxDecoration(
          color: active ? _ledDim : Colors.black,
          border: Border.all(color: active ? _ledColor : _bezelBorder),
          borderRadius: BorderRadius.circular(3),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 9,
            fontWeight: FontWeight.bold,
            color: active ? _ledColor : Colors.white54,
          ),
        ),
      ),
    );
  }
}
