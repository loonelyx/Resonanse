const PUBLIC_CATALOG_ERRORS = Object.freeze({
  catalog_request_invalid: {
    status: 400,
    message: "Некорректный запрос каталога",
  },
  catalog_storage_full: {
    status: 507,
    message: "Хранилище музыкального каталога заполнено",
  },
  CATALOG_USER_TRACK_LIMIT: {
    status: 409,
    message: "Достигнут лимит треков каталога для аккаунта",
  },
  CATALOG_USER_STORAGE_LIMIT: {
    status: 507,
    message: "Достигнут лимит каталога для аккаунта",
  },
  CATALOG_USER_JOB_LIMIT: {
    status: 429,
    message: "Слишком много активных сохранений для аккаунта",
  },
  CATALOG_QUEUE_LIMIT: {
    status: 429,
    message: "Очередь сохранения каталога заполнена",
  },
  CATALOG_RECOVERY_LIMIT: {
    status: 429,
    message: "Слишком много попыток загрузки трека, попробуйте позже",
  },
  soundcloud_invalid_query: {
    status: 400,
    message: "Поисковый запрос должен содержать от 2 до 120 символов",
  },
  soundcloud_invalid_url: {
    status: 400,
    message: "Введите корректную HTTPS-ссылку на трек SoundCloud",
  },
  soundcloud_invalid_track_url: {
    status: 400,
    message: "Ссылка не ведёт на публичный трек SoundCloud",
  },
  soundcloud_invalid_track_id: {
    status: 400,
    message: "Некорректный SoundCloud track id",
  },
  soundcloud_invalid_redirect: {
    status: 400,
    message: "SoundCloud вернул недопустимое перенаправление",
  },
  soundcloud_not_configured: {
    status: 503,
    message: "Публичный каталог SoundCloud отключён",
  },
  soundcloud_web_client_unavailable: {
    status: 503,
    message: "SoundCloud сейчас недоступен, попробуйте позже",
  },
  soundcloud_unavailable: {
    status: 503,
    message: "SoundCloud сейчас недоступен, попробуйте позже",
  },
  soundcloud_upstream_error: {
    status: 502,
    message: "SoundCloud сейчас недоступен, попробуйте позже",
  },
  soundcloud_auth_failed: {
    status: 502,
    message: "Не удалось подключиться к SoundCloud",
  },
  soundcloud_track_unplayable: {
    status: 409,
    message: "Трек SoundCloud недоступен для воспроизведения",
  },
  soundcloud_preview_only: {
    status: 409,
    message: "SoundCloud предоставляет только короткое превью этого трека",
  },
  soundcloud_invalid_stream: {
    status: 502,
    message: "SoundCloud вернул недопустимый аудиопоток",
  },
  soundcloud_ytdlp_unavailable: {
    status: 503,
    message: "Резервный источник SoundCloud сейчас недоступен",
  },
  soundcloud_ytdlp_failed: {
    status: 502,
    message: "Не удалось получить поток SoundCloud",
  },
  soundcloud_ytdlp_invalid_result: {
    status: 502,
    message: "Резервный источник вернул недопустимый SoundCloud-трек",
  },
  catalog_source_rejected: {
    status: 502,
    message: "Источник аудио был отклонён",
  },
  catalog_tool_missing: {
    status: 503,
    message: "Сервис обработки аудио недоступен",
  },
  catalog_tool_failed: {
    status: 502,
    message: "Не удалось обработать аудио",
  },
  catalog_output_invalid: {
    status: 502,
    message: "Не удалось проверить сохранённое аудио",
  },
  catalog_output_truncated: {
    status: 502,
    message: "Сохранённое аудио оказалось неполным",
  },
  catalog_download_cancelled: {
    status: 409,
    message: "Сохранение трека было отменено",
  },
  catalog_ingestion_failed: {
    status: 502,
    message: "Не удалось сохранить трек",
  },
  catalog_artwork_rejected: {
    status: 400,
    message: "Недопустимый адрес обложки",
  },
  catalog_artwork_invalid: {
    status: 502,
    message: "Не удалось получить обложку",
  },
  catalog_artwork_unavailable: {
    status: 502,
    message: "Не удалось получить обложку",
  },
});

function safeStatus(value, fallback) {
  const status = Number(value);
  return Number.isInteger(status) && status >= 400 && status < 600
    ? status
    : fallback;
}

function publicCatalogFailure(error) {
  const rawCode = String(error?.code || "");
  const configured = PUBLIC_CATALOG_ERRORS[rawCode];
  if (configured) {
    const status = rawCode === "soundcloud_upstream_error"
      ? safeStatus(error?.status, configured.status)
      : configured.status;
    return { code: rawCode, message: configured.message, status };
  }
  const requestedStatus = safeStatus(error?.status || error?.statusCode, 502);
  if (requestedStatus < 500) {
    const fallback = PUBLIC_CATALOG_ERRORS.catalog_request_invalid;
    return { code: "catalog_request_invalid", message: fallback.message, status: requestedStatus };
  }
  const fallback = PUBLIC_CATALOG_ERRORS.catalog_ingestion_failed;
  return { code: "catalog_ingestion_failed", message: fallback.message, status: fallback.status };
}

function redactCatalogDiagnosticText(value) {
  const printable = [...String(value || "")]
    .map((character) => {
      const code = character.codePointAt(0);
      return code < 32 || code === 127 ? " " : character;
    })
    .join("");
  return printable
    .replace(/\bhttps?:\/\/[^\s"'<>]+/gi, "[url]")
    .replace(/(?:\b[A-Za-z]:\\|\\\\)[^\s"'<>]+/g, "[local-path]")
    .replace(
      /\/(?:Users|home|tmp|var|opt|srv|etc|mnt|private|data|app|workspace|root)(?:\/[^\s"'<>]+)+/gi,
      "[local-path]",
    )
    .replace(/\b(?:Bearer|Basic)\s+[A-Za-z0-9._~+/=-]+/gi, "[authorization]")
    .replace(
      /\b(authorization|proxy-authorization|cookie|set-cookie|token|access_token|client_id|client_secret|signature|policy|key-pair-id|password|secret|api_key)\s*[:=]\s*[^\s,;&]+/gi,
      "$1=[redacted]",
    )
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 1000);
}

function privateCatalogDiagnostic(error) {
  const parts = [];
  const seen = new Set();
  let current = error;
  for (let depth = 0; current && depth < 3 && !seen.has(current); depth += 1) {
    seen.add(current);
    const code = /^[A-Za-z0-9_:-]{1,64}$/.test(String(current.code || ""))
      ? String(current.code)
      : "catalog_error";
    const message = redactCatalogDiagnosticText(current.message || current);
    parts.push(message ? `${code}: ${message}` : code);
    current = current.cause;
  }
  return parts.join(" | ").slice(0, 1000) || "catalog_error";
}

function catalogFailureRecord(error) {
  const publicFailure = publicCatalogFailure(error);
  return {
    code: publicFailure.code,
    message: publicFailure.message,
    diagnostic: error?.diagnostic
      ? redactCatalogDiagnosticText(error.diagnostic)
      : privateCatalogDiagnostic(error),
  };
}

module.exports = {
  PUBLIC_CATALOG_ERRORS,
  publicCatalogFailure,
  privateCatalogDiagnostic,
  redactCatalogDiagnosticText,
  catalogFailureRecord,
};
