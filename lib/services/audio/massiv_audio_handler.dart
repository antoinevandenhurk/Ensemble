import 'dart:async';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';
import 'package:rxdart/rxdart.dart';
import '../debug_logger.dart';
import '../auth/auth_manager.dart';
import '../sync_service.dart';
import '../../providers/music_assistant_provider.dart';
import '../../models/media_item.dart' as app_media;

/// Custom AudioHandler voor Ensemble.
class MassivAudioHandler extends BaseAudioHandler with QueueHandler, SeekHandler {
  // HERSTELD: We gebruiken de standaard AudioPlayer om build-fouten te voorkomen.
  // De complexe buffer-instellingen zijn verwijderd omdat deze niet compatibel waren met je huidige plugin-versie.
  final AudioPlayer _player = AudioPlayer();
  
  final AuthManager authManager;
  final _logger = DebugLogger();

  MusicAssistantProvider? _musicAssistantProvider;

  StreamSubscription? _interruptionSubscription;
  StreamSubscription? _becomingNoisySubscription;
  StreamSubscription? _playbackEventSubscription;
  StreamSubscription? _currentIndexSubscription;

  MediaItem? _currentMediaItem;

  Function()? onSkipToNext;
  Function()? onSkipToPrevious;
  Function()? onPlay;
  Function()? onPause;
  Function()? onSwitchPlayer;

  bool _isRemoteMode = false;

  static const _switchPlayerControl = MediaControl(
    androidIcon: 'drawable/ic_switch_player',
    label: 'Switch Player',
    action: MediaAction.stop,
  );

  MassivAudioHandler({required this.authManager}) {
    _init();
  }

  void setMusicAssistantProvider(MusicAssistantProvider provider) {
    _musicAssistantProvider = provider;
  }

  Future<void> _init() async {
    final session = await AudioSession.instance;
    // Configureer de sessie voor muziek
    await session.configure(const AudioSessionConfiguration.music());

    _interruptionSubscription = session.interruptionEventStream.listen((event) {
      if (event.begin) {
        switch (event.type) {
          case AudioInterruptionType.duck:
            _player.setVolume(0.5);
            break;
          case AudioInterruptionType.pause:
          case AudioInterruptionType.unknown:
            pause();
            break;
        }
      } else {
        switch (event.type) {
          case AudioInterruptionType.duck:
            _player.setVolume(1.0);
            break;
          case AudioInterruptionType.pause:
            play();
            break;
          case AudioInterruptionType.unknown:
            break;
        }
      }
    });

    _becomingNoisySubscription = session.becomingNoisyEventStream.listen((_) {
      pause();
    });

    _playbackEventSubscription = _player.playbackEventStream.listen(_broadcastState);

    _currentIndexSubscription = _player.currentIndexStream.listen((_) {
      if (_currentMediaItem != null) {
        mediaItem.add(_currentMediaItem);
      }
    });
  }

  void _broadcastState(PlaybackEvent event) {
    final playing = _player.playing;

    playbackState.add(playbackState.value.copyWith(
      controls: [
        MediaControl.skipToPrevious,
        if (playing) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
        _switchPlayerControl,
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.seekForward,
        MediaAction.seekBackward,
        MediaAction.play,
        MediaAction.pause,
        MediaAction.stop,
        MediaAction.skipToNext,
        MediaAction.skipToPrevious,
      },
      androidCompactActionIndices: const [1, 2, 3],
      processingState: {
        ProcessingState.idle: AudioProcessingState.idle,
        ProcessingState.loading: AudioProcessingState.loading,
        ProcessingState.buffering: AudioProcessingState.buffering,
        ProcessingState.ready: AudioProcessingState.ready,
        ProcessingState.completed: AudioProcessingState.completed,
      }[_player.processingState]!,
      playing: playing,
      updatePosition: _player.position,
      bufferedPosition: _player.bufferedPosition,
      speed: _player.speed,
    ));
  }

  @override
  Future<void> play() async {
    if (_isRemoteMode) {
      onPlay?.call();
    } else {
      await _player.play();
    }
  }

  @override
  Future<void> pause() async {
    if (_isRemoteMode) {
      onPause?.call();
    } else {
      await _player.pause();
    }
  }

  @override
  Future<void> stop() async {
    onSwitchPlayer?.call();
  }

  Future<void> stopService() async {
    _logger.log('MassivAudioHandler: Stopping foreground service (idle timeout)');
    _isRemoteMode = false;
    _currentMediaItem = null;
    await _player.stop();
    await super.stop();
  }

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> skipToNext() async {
    onSkipToNext?.call();
  }

  @override
  Future<void> skipToPrevious() async {
    onSkipToPrevious?.call();
  }

  Future<void> playUrl(String url, MediaItem item, {Map<String, String>? headers}) async {
    _currentMediaItem = item;
    mediaItem.add(item);

    try {
      final source = AudioSource.uri(
        Uri.parse(url),
        headers: headers,
        tag: item,
      );

      await _player.setAudioSource(source);
      await _player.play();
    } catch (e) {
      _logger.log('MassivAudioHandler: Error playing URL: $e');
      rethrow;
    }
  }

  @override
  Future<void> updateMediaItem(MediaItem item) async {
    _currentMediaItem = item;
    mediaItem.add(item);
  }

  Future<void> setVolume(double volume) async {
    await _player.setVolume(volume.clamp(0.0, 1.0));
  }

  void setRemotePlaybackState({
    required MediaItem item,
    required bool playing,
    Duration position = Duration.zero,
    Duration? duration,
  }) {
    _isRemoteMode = true;
    _currentMediaItem = item;
    mediaItem.add(item);

    playbackState.add(playbackState.value.copyWith(
      controls: [
        MediaControl.skipToPrevious,
        if (playing) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
        _switchPlayerControl,
      ],
      systemActions: const {
        MediaAction.play,
        MediaAction.pause,
        MediaAction.skipToNext,
        MediaAction.skipToPrevious,
        MediaAction.stop,
      },
      androidCompactActionIndices: const [1, 2, 3],
      processingState: AudioProcessingState.ready,
      playing: playing,
      updatePosition: position,
      bufferedPosition: duration ?? Duration.zero,
      speed: 1.0,
    ));
  }

  void clearRemotePlaybackState() {
    _isRemoteMode = false;
    _currentMediaItem = null;

    playbackState.add(playbackState.value.copyWith(
      controls: [],
      processingState: AudioProcessingState.idle,
      playing: false,
    ));
  }

  void setLocalMode() {
    _isRemoteMode = false;
  }

  void updateLocalModeNotification({
    required MediaItem item,
    required bool playing,
    Duration? duration,
  }) {
    if (_currentMediaItem?.id != item.id ||
        _currentMediaItem?.title != item.title ||
        _currentMediaItem?.artist != item.artist) {
      _currentMediaItem = item;
      mediaItem.add(item);
    }
  }

  bool get isRemoteMode => _isRemoteMode;
  bool get isPlaying => _player.playing;
  Duration get position => _player.position;
  Duration get duration => _player.duration ?? Duration.zero;
  double get volume => _player.volume;
  PlayerState get playerState => _player.playerState;
  Stream<PlayerState> get playerStateStream => _player.playerStateStream;
  Stream<Duration> get positionStream => _player.positionStream;
  Stream<Duration?> get durationStream => _player.durationStream;
  MediaItem? get currentMediaItem => _currentMediaItem;

  @override
  Future<MediaItem> getRoot([Map<String, dynamic>? options]) async {
    return const MediaItem(
      id: AudioService.browsableRootId,
      title: 'Ensemble',
      playable: false,
    );
  }

  @override
  Future<List<MediaItem>> getChildren(String parentMediaId, [Map<String, dynamic>? options]) async {
    switch (parentMediaId) {
      case AudioService.browsableRootId:
        return _getRootItems();
      case 'artists':
        return _getArtists();
      case 'albums':
        return _getAlbums();
      case 'playlists':
        return _getPlaylists();
      case 'radio':
        return _getRadioStations();
      case 'tracks':
        return _getTracks();
      default:
        // Check if it's an artist ID
        if (parentMediaId.startsWith('artist_')) {
          final artistId = parentMediaId.substring(7);
          return _getArtistAlbums(artistId);
        }
        // Check if it's an album ID
        if (parentMediaId.startsWith('album_')) {
          final albumId = parentMediaId.substring(6);
          return await _getAlbumTracks(albumId);
        }
        // Check if it's a playlist ID
        if (parentMediaId.startsWith('playlist_')) {
          final playlistId = parentMediaId.substring(9);
          return await _getPlaylistTracks(playlistId);
        }
        return [];
    }
  }

  @override
  ValueStream<Map<String, dynamic>> subscribeToChildren(String parentMediaId) {
    // For simplicity, return an empty stream. In a real app, you'd want to notify
    // when the children change.
    return BehaviorSubject<Map<String, dynamic>>.seeded({});
  }

  List<MediaItem> _getRootItems() {
    return [
      const MediaItem(
        id: 'artists',
        title: 'Artiesten',
        playable: false,
      ),
      const MediaItem(
        id: 'albums',
        title: 'Albums',
        playable: false,
      ),
      const MediaItem(
        id: 'playlists',
        title: 'Afspeellijsten',
        playable: false,
      ),
      const MediaItem(
        id: 'radio',
        title: 'Radio stations',
        playable: false,
      ),
      const MediaItem(
        id: 'tracks',
        title: 'Nummers',
        playable: false,
      ),
    ];
  }

  List<MediaItem> _getArtists() {
    final syncService = SyncService.instance;
    return syncService.getArtists().map((artist) => MediaItem(
      id: 'artist_${artist.itemId}',
      title: artist.name,
      artist: artist.name,
      playable: false,
      artUri: _musicAssistantProvider!.getImageUrl(artist) != null 
          ? Uri.parse(_musicAssistantProvider!.getImageUrl(artist)!) 
          : null,
    )).toList();
  }

  List<MediaItem> _getAlbums() {
    final syncService = SyncService.instance;
    return syncService.getAlbums().map((album) => MediaItem(
      id: 'album_${album.itemId}',
      title: album.name,
      artist: album.artistsString,
      playable: false,
      artUri: _musicAssistantProvider!.getImageUrl(album) != null 
          ? Uri.parse(_musicAssistantProvider!.getImageUrl(album)!) 
          : null,
    )).toList();
  }

  List<MediaItem> _getPlaylists() {
    final syncService = SyncService.instance;
    return syncService.getPlaylists().map((playlist) => MediaItem(
      id: 'playlist_${playlist.itemId}',
      title: playlist.name,
      playable: false,
      artUri: _musicAssistantProvider!.getImageUrl(playlist) != null 
          ? Uri.parse(_musicAssistantProvider!.getImageUrl(playlist)!) 
          : null,
    )).toList();
  }

  List<MediaItem> _getRadioStations() {
    if (_musicAssistantProvider == null) return [];
    return _musicAssistantProvider!.radioStations.map((app_media.MediaItem station) => MediaItem(
      id: 'radio_${station.itemId}',
      title: station.name,
      playable: true,
      artUri: _musicAssistantProvider!.getImageUrl(station) != null 
          ? Uri.parse(_musicAssistantProvider!.getImageUrl(station)!) 
          : null,
    )).toList();
  }

  List<MediaItem> _getTracks() {
    final syncService = SyncService.instance;
    // For tracks, we need to get them from somewhere. Maybe limit to recent or something.
    // For now, return empty or implement later.
    return [];
  }

  List<MediaItem> _getArtistAlbums(String artistId) {
    final syncService = SyncService.instance;
    final albums = syncService.getAlbums().where((album) => 
      album.artists?.any((artist) => artist.itemId == artistId) ?? false
    ).toList();
    return albums.map((album) => MediaItem(
      id: 'album_${album.itemId}',
      title: album.name,
      artist: album.artistsString,
      playable: false,
      artUri: _musicAssistantProvider!.getImageUrl(album) != null 
          ? Uri.parse(_musicAssistantProvider!.getImageUrl(album)!) 
          : null,
    )).toList();
  }

  Future<List<MediaItem>> _getAlbumTracks(String albumId) async {
    if (_musicAssistantProvider == null) return [];
    
    // Find the album in sync service
    final syncService = SyncService.instance;
    final album = syncService.getAlbums().firstWhere(
      (a) => a.itemId == albumId,
      orElse: () => null as app_media.Album,
    );
    
    if (album == null) return [];
    
    try {
      final tracks = await _musicAssistantProvider!.getAlbumTracksWithCache(album.provider, album.itemId);
      return tracks.map((app_media.Track track) => MediaItem(
        id: 'track_${track.itemId}',
        title: track.name,
        artist: track.artists?.map((a) => a.name).join(', '),
        album: track.album?.name,
        duration: track.duration,
        playable: true,
        artUri: _musicAssistantProvider!.getImageUrl(track) != null 
            ? Uri.parse(_musicAssistantProvider!.getImageUrl(track)!) 
            : null,
      )).toList();
    } catch (e) {
      _logger.log('Error getting album tracks: $e');
      return [];
    }
  }

  Future<List<MediaItem>> _getPlaylistTracks(String playlistId) async {
    if (_musicAssistantProvider == null) return [];
    
    // Find the playlist in sync service
    final syncService = SyncService.instance;
    final playlist = syncService.getPlaylists().firstWhere(
      (p) => p.itemId == playlistId,
      orElse: () => null as app_media.Playlist,
    );
    
    if (playlist == null) return [];
    
    try {
      final tracks = await _musicAssistantProvider!.getPlaylistTracksWithCache(playlist.provider, playlist.itemId);
      return tracks.map((app_media.Track track) => MediaItem(
        id: 'track_${track.itemId}',
        title: track.name,
        artist: track.artists?.map((a) => a.name).join(', '),
        album: track.album?.name,
        duration: track.duration,
        playable: true,
        artUri: _musicAssistantProvider!.getImageUrl(track) != null 
            ? Uri.parse(_musicAssistantProvider!.getImageUrl(track)!) 
            : null,
      )).toList();
    } catch (e) {
      _logger.log('Error getting playlist tracks: $e');
      return [];
    }
  }

  Future<void> dispose() async {
    await _interruptionSubscription?.cancel();
    await _becomingNoisySubscription?.cancel();
    await _playbackEventSubscription?.cancel();
    await _currentIndexSubscription?.cancel();
    await _player.dispose();
  }
}