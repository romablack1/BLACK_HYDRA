# BLACK HYDRA 1.2.3+14 — отчёт проверки потоковой передачи

## Проверено статически
- `pubspec.yaml` и версия 1.2.3+14.
- `host_server.dart`: `/api/upload`, `/api/upload/status`, `DELETE /api/upload`, `/api/files`, `/api/download`.
- Загрузка: `HttpRequest` читается через поток; каждый входящий блок режется на записи не более 64 КиБ; файл `.part` открывается как `RandomAccessFile`, позиция сверяется с фактической длиной и устанавливается в `offset`.
- Удаление `.part` на сервере присутствует только в обработчике явной отмены `DELETE /api/upload`; при `SocketException`/`HttpException` выполняется flush/close, а `.part` сохраняется.
- Нет прикладного предела 50 МиБ или другого лимита на `total`; размер одного HTTP-запроса ограничивается клиентским чанком 12 МиБ.
- Завершённый файл публикуется same-directory rename только при фактическом размере `total`; sidecar receipt позволяет распознать потерянный ответ commit.
- Скачивание: `File.openRead(start, size).pipe(response)`, `Content-Length`, `Accept-Ranges`, `Content-Range`, 206 и проверка Range.
- Клиент: `File.openRead(offset, offset + chunkLength)` для upload; `RandomAccessFile` для `.part` download; retry delay 3 секунды; UI throttling прогресса до 4 обновлений/сек.
- UI отображает статус, переданные байты, размер, процент, скорость и кнопку отмены.
- Порт `0` разрешён и используется в host-тестах.
- Временная staging-копия native picker на Android/iOS очищается после подтверждённого успешного upload или явной отмены; при сетевой/серверной ошибке staging не удаляется автоматически.
- Проверены Dart-файлы сканером сбалансированности строк/скобок; YAML, Android XML, shell-скрипты и целостность ZIP проверены отдельно.

## Подготовленные тесты (не запускались)
`test/host_server_file_transfer_test.dart` покрывает:
- динамический порт `0`;
- отказ без токена;
- чанковую загрузку, точный status offset и atomic commit;
- объявленный общий размер 50 GiB с тестовой записью двух байтов (без выделения 50 GiB);
- HTTP Range и `206 Partial Content`;
- незавершённый входящий HTTP-body при закрытии TCP-сокета: сохранение точного `.part` и status offset;
- явную отмену и удаление `.part`;
- traversal, неверный offset и upload identity mismatch.

`test/remote_control_client_file_transfer_test.dart` покрывает:
- upload с диска и download через настоящий loopback `HydraHostServer`;
- докачку локального `.part` через Range;
- завершение уже полностью скачанного `.part`;
- недопустимые имена файлов.

## Не подтверждено исполнением
В среде сборки нет Dart/Flutter SDK. Поэтому `dart format`, `flutter analyze`, `flutter test` и сборки Android/Windows/Linux/macOS/iOS не запускались. Интеграционные тесты подготовлены, но не следует считать их пройденными до выполнения `flutter test` на машине с Flutter SDK.

Реальные передачи 5–50+ ГБ требуют проверки на целевой файловой системе, при наличии свободного места и с учётом лимитов reverse proxy. Для прокси нужно настроить body limit не ниже размера чанка (12 МиБ плюс запас) и разумные request/read timeouts. Файловая система FAT32 не поддерживает отдельный файл 5 ГБ; используйте NTFS, exFAT, ext4, btrfs или APFS.
