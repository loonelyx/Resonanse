import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/constants.dart';
import '../../core/utils/yandex_playlist_importer.dart';
import 'blurred_container.dart';
import 'resonanse_toast.dart';

/// Full-screen glass sheet that imports a public Yandex Music playlist into
/// the Resonanse library ("Избранные"), showing live progress.
///
/// Flow: paste link -> load playlist -> per-track resolve+match with a live
/// counter -> matches land in the library as liked catalog tracks -> summary
/// with the not-found list. Cancellation stops at the current track and keeps
/// everything already imported.
class YandexImportSheet extends StatefulWidget {
  const YandexImportSheet({required this.onImportTrack, super.key});

  /// Persists one matched track as liked. Provided by the caller so this
  /// widget stays free of library plumbing.
  final Future<void> Function(YandexImportedTrack track) onImportTrack;

  @override
  State<YandexImportSheet> createState() => _YandexImportSheetState();
}

enum _ImportPhase { link, loadingPlaylist, importing, done }

class _YandexImportSheetState extends State<YandexImportSheet> {
  final TextEditingController _linkController = TextEditingController();
  _ImportPhase _phase = _ImportPhase.link;
  YandexPlaylistImporter? _importer;
  YandexImportProgress? _progress;
  YandexImportResult? _result;
  String? _error;

  @override
  void dispose() {
    _importer?.cancel();
    _linkController.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final String link = _linkController.text.trim();
    if (link.isEmpty) return;
    setState(() {
      _phase = _ImportPhase.loadingPlaylist;
      _error = null;
      _result = null;
      _progress = null;
    });

    final YandexPlaylistImporter importer = YandexPlaylistImporter();
    _importer = importer;

    try {
      final YandexImportResult result = await importer.importPlaylist(
        link,
        onProgress: (YandexImportProgress progress) {
          if (mounted) {
            setState(() {
              _phase = _ImportPhase.importing;
              _progress = progress;
            });
          }
        },
        onTrackMatched: (YandexImportedTrack track) {
          unawaited(widget.onImportTrack(track));
        },
      );
      if (!mounted) return;
      setState(() {
        _phase = _ImportPhase.done;
        _result = result;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = _ImportPhase.link;
        _error = error.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _cancel() {
    _importer?.cancel();
  }

  @override
  Widget build(BuildContext context) {
    return BlurredContainer(
      sigma: 9,
      opacity: 0.62,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
      border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      child: Container(
        constraints: const BoxConstraints(maxHeight: 640),
        decoration: const BoxDecoration(
          color: Color(0x1A25252D),
          borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        ),
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      'Перенос из Яндекс Музыки',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Закрыть',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const Text(
                'Вставь ссылку на публичный плейлист — треки найдутся на '
                'SoundCloud и попадут в «Избранные».',
                style: TextStyle(color: Colors.white70, height: 1.4),
              ),
              const SizedBox(height: 16),
              if (_phase == _ImportPhase.link) ...<Widget>[
                TextField(
                  controller: _linkController,
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.go,
                  onSubmitted: (_) => _start(),
                  decoration: InputDecoration(
                    hintText: 'https://music.yandex.ru/playlists/…',
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(
                        UIConstants.borderRadiusMedium,
                      ),
                    ),
                  ),
                ),
                if (_error != null) ...<Widget>[
                  const SizedBox(height: 10),
                  Text(
                    _error!,
                    style: const TextStyle(color: Colors.redAccent),
                  ),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _start,
                  icon: const Icon(Icons.download_rounded),
                  label: const Text('Начать перенос'),
                ),
              ] else if (_phase == _ImportPhase.loadingPlaylist) ...<Widget>[
                const SizedBox(height: 24),
                const Center(child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(height: 12),
                const Center(
                  child: Text(
                    'Читаю плейлист…',
                    style: TextStyle(color: Colors.white70),
                  ),
                ),
              ] else if (_phase == _ImportPhase.importing) ...<Widget>[
                _buildProgress(),
              ] else ...<Widget>[
                _buildSummary(),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildProgress() {
    final YandexImportProgress? progress = _progress;
    final int total = progress?.total ?? 0;
    final int resolved = progress?.resolved ?? 0;
    final int matched = progress?.matched ?? 0;
    final double ratio = total == 0 ? 0 : resolved / total;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SizedBox(height: 12),
        Text(
          'Найдено $matched из $total'
          '${total > 0 ? ' (проверено $resolved)' : ''}',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        if (progress?.current != null) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            progress!.current!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white60, fontSize: 13),
          ),
        ],
        if (progress?.lastFailure != null) ...<Widget>[
          const SizedBox(height: 2),
          Text(
            'не найдено: ${progress!.lastFailure}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white38, fontSize: 12),
          ),
        ],
        const SizedBox(height: 14),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: ratio.isFinite && ratio > 0 ? ratio.clamp(0.0, 1.0) : 0,
            minHeight: 6,
          ),
        ),
        const SizedBox(height: 18),
        OutlinedButton.icon(
          onPressed: _cancel,
          icon: const Icon(Icons.stop_rounded, size: 18),
          label: const Text('Остановить и сохранить найденное'),
        ),
      ],
    );
  }

  Widget _buildSummary() {
    final YandexImportResult? result = _result;
    if (result == null) return const SizedBox.shrink();
    final int total = result.matched.length + result.notFound.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SizedBox(height: 12),
        Text(
          result.cancelled
              ? 'Перенос остановлен: ${result.matched.length} из $total'
              : 'Готово: ${result.matched.length} из $total треков в «Избранных»',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        Text(
          'Плейлист «${result.playlistTitle}»',
          style: const TextStyle(color: Colors.white60, fontSize: 13),
        ),
        if (result.notFound.isNotEmpty) ...<Widget>[
          const SizedBox(height: 16),
          const Text(
            'Не нашлись на SoundCloud:',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          ...<Widget>[
            for (int i = 0; i < result.notFound.length && i < 12; i += 1)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  '• ${result.notFound[i]}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white54, fontSize: 12.5),
                ),
              ),
            if (result.notFound.length > 12)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  'и ещё ${result.notFound.length - 12}…',
                  style: const TextStyle(color: Colors.white38, fontSize: 12.5),
                ),
              ),
          ],
        ],
        const SizedBox(height: 18),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Готово'),
        ),
        if (result.matched.isEmpty && result.notFound.isNotEmpty)
          TextButton(
            onPressed: () => showResonanseToast(
              context,
              'Проверь, что плейлист публичный и открыт по ссылке',
            ),
            child: const Text('Почему ничего не нашлось?'),
          ),
      ],
    );
  }
}
