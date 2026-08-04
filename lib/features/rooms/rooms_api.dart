import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/utils/resonanse_api_client.dart';
import 'room_summary.dart';

typedef RoomsGetRequest = Future<http.Response> Function(String path);
typedef RoomsPostRequest =
    Future<http.Response> Function(String path, Map<String, dynamic> body);

enum RoomsApiErrorKind {
  unauthorized,
  validation,
  conflict,
  rateLimited,
  unavailable,
  malformedResponse,
  unexpectedResponse,
}

class RoomsApiException implements Exception {
  const RoomsApiException({
    required this.kind,
    required this.userMessage,
    this.statusCode,
    this.serverCode,
    this.cause,
  });

  final RoomsApiErrorKind kind;
  final String userMessage;
  final int? statusCode;
  final String? serverCode;
  final Object? cause;

  @override
  String toString() => userMessage;
}

class CreatedRoom {
  const CreatedRoom({required this.id, required this.name});

  final String id;
  final String name;
}

class RoomsApi {
  RoomsApi({RoomsGetRequest? getRequest, RoomsPostRequest? postRequest})
    : _getRequest = getRequest ?? ResonanseApiClient.get,
      _postRequest =
          postRequest ??
          ((String path, Map<String, dynamic> body) =>
              ResonanseApiClient.postJson(path, body));

  final RoomsGetRequest _getRequest;
  final RoomsPostRequest _postRequest;

  Future<List<RoomSummary>> listRooms() async {
    final http.Response response = await _perform(
      () => _getRequest('/rooms'),
      operation: 'загрузить комнаты',
    );
    if (response.statusCode != 200) {
      throw _responseError(response, operation: 'загрузить комнаты');
    }

    try {
      final dynamic decoded = jsonDecode(response.body);
      if (decoded is! Map) {
        throw const FormatException('Rooms response must be an object');
      }
      final dynamic rawRooms = decoded['rooms'];
      if (rawRooms is! List) {
        throw const FormatException('Rooms field must be a list');
      }
      return rawRooms.map<RoomSummary>(RoomSummary.fromJson).toList();
    } catch (error) {
      if (error is RoomsApiException) rethrow;
      throw RoomsApiException(
        kind: RoomsApiErrorKind.malformedResponse,
        userMessage:
            'Сервер вернул повреждённый список комнат. Попробуйте ещё раз.',
        statusCode: response.statusCode,
        cause: error,
      );
    }
  }

  Future<CreatedRoom> createRoom({
    required String name,
    required bool isPrivate,
    String? password,
  }) async {
    final http.Response response = await _perform(
      () => _postRequest('/rooms', <String, dynamic>{
        'name': name,
        'isPrivate': isPrivate,
        'password': isPrivate ? (password ?? '') : null,
      }),
      operation: 'создать комнату',
    );
    if (response.statusCode != 201) {
      throw _responseError(response, operation: 'создать комнату');
    }

    try {
      final dynamic decoded = jsonDecode(response.body);
      if (decoded is! Map) {
        throw const FormatException('Create response must be an object');
      }
      final String roomId = decoded['roomId']?.toString().trim() ?? '';
      if (roomId.isEmpty) throw const FormatException('Missing room id');
      return CreatedRoom(
        id: roomId,
        name: decoded['name']?.toString().trim() ?? '',
      );
    } catch (error) {
      throw RoomsApiException(
        kind: RoomsApiErrorKind.malformedResponse,
        userMessage:
            'Комната создана, но сервер вернул повреждённый ответ. Обновите список.',
        statusCode: response.statusCode,
        cause: error,
      );
    }
  }

  Future<http.Response> _perform(
    Future<http.Response> Function() request, {
    required String operation,
  }) async {
    try {
      return await request();
    } catch (error) {
      if (error is RoomsApiException) rethrow;
      throw RoomsApiException(
        kind: RoomsApiErrorKind.unavailable,
        userMessage:
            'Не удалось $operation: сервер недоступен. Проверьте интернет или VPN.',
        cause: error,
      );
    }
  }

  RoomsApiException _responseError(
    http.Response response, {
    required String operation,
  }) {
    final ({String? code, String? message}) details = _errorDetails(
      response.body,
    );
    final int status = response.statusCode;
    if (status == 401) {
      return RoomsApiException(
        kind: RoomsApiErrorKind.unauthorized,
        userMessage: 'Сессия истекла. Войдите снова.',
        statusCode: status,
        serverCode: details.code,
      );
    }
    if (status == 400) {
      return RoomsApiException(
        kind: RoomsApiErrorKind.validation,
        userMessage: details.message ?? 'Проверьте параметры комнаты.',
        statusCode: status,
        serverCode: details.code,
      );
    }
    if (status == 409) {
      final String? roomId = _stringField(response.body, 'roomId');
      return RoomsApiException(
        kind: RoomsApiErrorKind.conflict,
        userMessage: details.code == 'owner_has_active_room'
            ? roomId == null
                  ? 'У вас уже есть активная комната.'
                  : 'У вас уже есть активная комната: $roomId'
            : details.message ?? 'Комнату не удалось изменить из-за конфликта.',
        statusCode: status,
        serverCode: details.code,
      );
    }
    if (status == 429) {
      return RoomsApiException(
        kind: RoomsApiErrorKind.rateLimited,
        userMessage: 'Слишком много запросов. Подождите и попробуйте снова.',
        statusCode: status,
        serverCode: details.code,
      );
    }
    if (status >= 500) {
      return RoomsApiException(
        kind: RoomsApiErrorKind.unavailable,
        userMessage: 'Сервер временно не может $operation. Попробуйте позже.',
        statusCode: status,
        serverCode: details.code,
      );
    }
    return RoomsApiException(
      kind: RoomsApiErrorKind.unexpectedResponse,
      userMessage: 'Не удалось $operation (код $status).',
      statusCode: status,
      serverCode: details.code,
    );
  }

  ({String? code, String? message}) _errorDetails(String body) {
    try {
      final dynamic decoded = jsonDecode(body);
      if (decoded is! Map) return (code: null, message: null);
      final String? rawCode = _trimmed(decoded['code'] ?? decoded['error']);
      final String? rawMessage = _trimmed(decoded['message']);
      final bool errorLooksLikeCode =
          rawCode != null && RegExp(r'^[a-z0-9_]+$').hasMatch(rawCode);
      return (
        code: errorLooksLikeCode ? rawCode : null,
        message: rawMessage ?? (errorLooksLikeCode ? null : rawCode),
      );
    } catch (_) {
      return (code: null, message: null);
    }
  }

  String? _stringField(String body, String key) {
    try {
      final dynamic decoded = jsonDecode(body);
      return decoded is Map ? _trimmed(decoded[key]) : null;
    } catch (_) {
      return null;
    }
  }

  String? _trimmed(dynamic value) {
    final String text = value?.toString().trim() ?? '';
    return text.isEmpty ? null : text;
  }
}
