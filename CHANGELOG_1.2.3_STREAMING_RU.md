# BLACK HYDRA 1.2.3 — Streaming File Transfer

## File Transfer

- Удалён прикладной лимит 50 МиБ и старые API, передававшие полный файл как `Uint8List`.
- Upload читает локальный файл через `File.openRead(offset, end)`, передаёт HTTP чанки по 12 МиБ и автоматически возобновляет с фактического серверного offset.
- Host пишет `HttpRequest` напрямую в `.part` через `RandomAccessFile` порциями не более 64 КиБ; `HttpServer.idleTimeout` и response persistent connection настроены для длительных transfer sessions.
- Добавлен `GET /api/upload/status`; `.part` сохраняется при сетевом обрыве.
- Добавлен `DELETE /api/upload` для явной отмены и удаления конкретной частичной загрузки с проверкой uploadId.
- Завершение — atomic same-directory rename только при `uploadedBytes == total`; скрытая completion receipt позволяет восстановиться при потере финального ответа.
- Download полностью потоковый (`File.openRead().pipe(response)`), поддерживает `Range: bytes=N-`, `206 Partial Content`, `Content-Range`, `Content-Length` и `Accept-Ranges`.
- Клиент сохраняет download в локальный `.part`, повторяет попытку каждые 3 секунды и продолжает от локальной длины; после завершения выполняется rename.
- UI отображает состояние, процент, байты, скорость и кнопку отмены.
- Android/iOS native picker копирует источник в app-private staging-папку потоком, без передачи полного файла через MethodChannel; staging очищается после завершения сценария.
- Исправлено разрешение динамического порта `0` для серверных тестов и добавлена Windows case-insensitive upload lock/file-name validation.

## Tests

- Host route tests: 403, port 0, 50 GiB declared total with tiny payload, status/commit, Range 206, DELETE cancel, offset mismatch, traversal, hidden partials.
- Client integration tests: upload/list/download against a live loopback `HydraHostServer`.

## Notes

- Нет прикладного лимита, но фактические пределы зависят от файловой системы, свободного места и reverse proxy.
- Flutter/Dart SDK отсутствовал в среде подготовки; `flutter analyze`, `flutter test` и platform release builds не запускались.

## Финальная корректировка для архива 1.2.3+14

- Временная копия документа Android/iOS удаляется только после подтверждённой успешной отправки или явной отмены. При сетевой/серверной ошибке исходная staged-копия не удаляется автоматически.
