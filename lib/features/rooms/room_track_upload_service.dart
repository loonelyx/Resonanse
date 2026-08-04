import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import '../../core/utils/api_config.dart';
import '../../core/utils/audio_upload_format.dart';
import '../../core/utils/resonanse_api_client.dart';
import 'room_controller.dart';

class RoomTrackUploadService {
  RoomTrackUploadService._();

  static const int maxUploadBytes = 50 * 1024 * 1024;

  static Future<String> upload({
    required RoomController roomController,
    required String filePath,
    required String originalFilename,
    AudioUploadFormat? format,
  }) async {
    _ensureUploadAllowed(roomController);

    final File file = File(filePath);
    if (!await file.exists()) {
      throw const FileSystemException('Выбранный файл недоступен');
    }
    final int size = await file.length();
    if (size <= 0) throw const FileSystemException('Выбранный файл пуст');
    if (size > maxUploadBytes) {
      throw const FileSystemException('Максимальный размер трека — 50 МиБ');
    }

    final AudioUploadFormat? detectedFormat =
        format ?? await AudioUploadFormat.detect(file);
    if (detectedFormat == null) {
      throw const FormatException('Поддерживаются MP3, WAV, OGG, M4A и FLAC');
    }
    final String filename = detectedFormat.normalizeFilename(originalFilename);
    _ensureUploadAllowed(roomController);

    String uploadToken = roomController.uploadToken?.trim() ?? '';
    if (uploadToken.isEmpty) {
      uploadToken = await roomController.refreshUploadToken();
    }
    _ensureUploadAllowed(roomController);
    _UploadResponse response = await _send(
      filePath: filePath,
      filename: filename,
      format: detectedFormat,
      uploadToken: uploadToken,
    );

    if (response.statusCode == 403 && response.isUploadTokenError) {
      _ensureUploadAllowed(roomController);
      uploadToken = await roomController.refreshUploadToken();
      _ensureUploadAllowed(roomController);
      response = await _send(
        filePath: filePath,
        filename: filename,
        format: detectedFormat,
        uploadToken: uploadToken,
      );
    }

    if (response.statusCode != 200 && response.statusCode != 201) {
      throw HttpException(response.errorMessage);
    }
    final String url = response.body['url']?.toString().trim() ?? '';
    if (url.isEmpty) {
      throw const FormatException('Сервер не вернул адрес трека');
    }
    return url;
  }

  static void _ensureUploadAllowed(RoomController roomController) {
    if (!roomController.hasActiveRoom) {
      throw StateError('Нет активной комнаты');
    }
    if (!roomController.isConnected) {
      throw StateError('Нет подключения к комнате');
    }
    if (!roomController.isRoomLeader) {
      throw StateError('Только лидер комнаты может загружать треки');
    }
  }

  static Future<_UploadResponse> _send({
    required String filePath,
    required String filename,
    required AudioUploadFormat format,
    required String uploadToken,
  }) async {
    final http.MultipartRequest request = ResonanseApiClient.multipartPost(
      uploadEndpoint,
      headers: <String, String>{'x-upload-token': uploadToken},
    );
    request.files.add(
      await http.MultipartFile.fromPath(
        'file',
        filePath,
        filename: filename,
        contentType: MediaType.parse(format.mimeType),
      ),
    );
    final http.StreamedResponse response = await request.send().timeout(
      const Duration(minutes: 2),
    );
    final String body = await response.stream.bytesToString().timeout(
      const Duration(seconds: 30),
    );
    return _UploadResponse(response.statusCode, body);
  }
}

class _UploadResponse {
  _UploadResponse(this.statusCode, String rawBody) : body = _decode(rawBody);

  final int statusCode;
  final Map<String, dynamic> body;

  String get errorMessage =>
      body['error']?.toString() ?? 'Ошибка сервера $statusCode';

  bool get isUploadTokenError =>
      errorMessage.toLowerCase().contains('токен загрузки');

  static Map<String, dynamic> _decode(String value) {
    try {
      final dynamic decoded = jsonDecode(value);
      return decoded is Map<String, dynamic>
          ? decoded
          : Map<String, dynamic>.from(decoded as Map);
    } catch (_) {
      return <String, dynamic>{};
    }
  }
}
