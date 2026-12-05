# CleanAnalog: план личного аналога CleanMyMac

Дата: 29 ноября 2026. Статус: анализ и план, кода пока нет. Стек: Swift + SwiftUI (выбран 29.11.2026).
Сопутствующий файл: [DESIGN_BRIEF.md](DESIGN_BRIEF.md) (на английском, его целиком отдаём в Claude Design).

## 0. Коротко

- Цель: бесплатное приложение для себя, которое покрывает почти весь набор функций CleanMyMac 5.x, включая визуализацию диска в стиле Space Lens.
- Реально повторить: примерно 85-90% функций. Всё, что связано с файлами, приложениями, автозагрузкой, мониторингом и обслуживанием, делается на публичных API и стандартных утилитах macOS.
- Нельзя повторить честно: настоящий антивирус (у MacPaw свой движок Moonlock и база сигнатур). Вместо него делаем аудит безопасности, это полезнее и честнее. Отложено на поздний этап, как ты и сказал.
- Стек (выбран 29.11.2026): **нативный Swift + SwiftUI**, macOS 14+. Дизайн из Claude Design используется как визуальный референс и источник дизайн-токенов, UI пишется на SwiftUI (подробно в разделе 4).
- Работа делится на фундамент (один поток, делается первым) и 6 параллельных пакетов для MVP, потом ещё 7 пакетов до полного покрытия.

### Другой угол, который стоит держать в голове

Бесплатные open-source аналоги уже существуют: **PureMac** (SwiftUI, MIT, заявляет почти весь набор CleanMyMac), **Mole** (CLI на Go, GPL-3.0), **Pearcleaner** (SwiftUI, лицензия с Commons Clause, разработка на паузе с конца 2025), плюс узкие утилиты вроде AppCleaner, Stats (мониторинг в меню-баре), GrandPerspective (карта диска), KnockKnock (аудит автозагрузки). Если цель только "не платить", можно просто поставить PureMac + Stats. Если цель сделать своё (портфолио, контроль, интерес), то эти проекты стоит использовать как справочник: списки путей, правила матчинга остатков приложений, механизмы защиты. Качество PureMac я проверял только по README, код не смотрел.

---

## 1. Что умеет CleanMyMac сейчас

Актуальная версия: 5.7.4 (6 ноября 2026). Подписка примерно €39.95 в год за 1 Mac, без оплаты доступно только сканирование. Модули:

| Модуль | Что делает |
|---|---|
| Smart Care | Одна кнопка: очистка, проверка на малварь, задачи производительности, обновления приложений, дубликаты |
| Cleanup | System Junk (кэши, логи, языковые файлы, битые настройки и login items, universal binaries, бэкапы iOS, мусор Xcode), AI Clutter (кэши и локальные модели AI-инструментов), вложения Mail, корзины |
| Protection | Удаление малвари (Moonlock), очистка приватности (история браузеров, недавние файлы, Wi-Fi сети), обзор разрешений приложений, нежелательные приложения |
| Performance | Задачи обслуживания (Flush DNS, Free Up RAM, Free Up Purgeable Space, переиндексация Spotlight, права диска, ускорение Mail, прореживание снапшотов Time Machine, periodic scripts), Login Items, Background Items |
| Applications | Деинсталлятор с остатками, апдейтер (Sparkle, App Store), остатки удалённых приложений и инсталляторы |
| My Clutter | Большие и старые файлы, дубликаты, похожие фото, загрузки |
| Space Lens | Пузырьковая карта занятого места с зумом и удалением прямо с карты |
| Cloud Cleanup | iCloud Drive, Google Drive, OneDrive, Dropbox: удалить или выгрузить локальную копию |
| Email Cleanup | Gmail: отписки, спам, чистка по отправителю |
| Browser Care | Расширение Chrome: нагрузка по вкладкам, закрытие дублей |
| Mac Health и Menu | Батарея, CPU, RAM, диск, сеть, устройства, оценка здоровья, алерты |
| My Tools, My Activity | Закреплённые инструменты, Screen Cleaning Mode, история и статистика |

Источники: [feature availability](https://macpaw.com/support/cleanmymac/knowledgebase/missing-features), [what's new](https://macpaw.com/cleanmymac/whats-new), [обзор MacPaw](https://cleanmymac.com/blog/cleanmymac-review).

Полезная деталь: версия CleanMyMac из App Store урезана (нет системного мусора, задач обслуживания, части приватности), потому что App Store требует песочницу. Это прямо подтверждает, что наше приложение должно жить **вне песочницы** (раздел 5).

---

## 2. Как это работает под капотом и что из этого берём

Шкала сложности 1-5. Риск означает "что будет, если ошибиться". Фаза: **MVP**, **v1** (полное покрытие основных функций), **v2** (всё остальное), **Нет** (сознательно не делаем).

### 2.1 Системный мусор (System Junk)

Это просто набор известных путей плюс правила, что из них безопасно удалять.

| Категория | Где лежит | Нюансы | Сложн. | Риск | Фаза |
|---|---|---|---|---|---|
| Кэши пользователя | `~/Library/Caches/*` (папки по bundle id) | Пропускать кэши запущенных приложений. Часть `com.apple.*` лучше не трогать (CloudKit, Photos) | 2 | Низкий | MVP |
| Логи пользователя | `~/Library/Logs`, `~/Library/Logs/DiagnosticReports` | Безопасно | 1 | Низкий | MVP |
| Временные файлы | `$TMPDIR` (`/private/var/folders/...`) | Только файлы старше N дней, иначе ломаем запущенные программы | 2 | Средний | MVP |
| Системные кэши и логи | `/Library/Caches`, `/Library/Logs`, `/private/var/log` | Нужны права админа. `/System/Library/Caches` защищён SIP, не трогаем | 2 | Средний | v1 |
| Бэкапы iOS | `~/Library/Application Support/MobileSync/Backup` | Нужен Full Disk Access. Имя устройства и дату берём из `Info.plist` бэкапа. Часто десятки гигабайт | 2 | Средний (только в Корзину) | MVP |
| Мусор Xcode | `DerivedData`, `Archives`, `iOS DeviceSupport`, симуляторы (`xcrun simctl delete unavailable`) | Для тебя как разработчика это частый крупный выигрыш | 2 | Низкий | MVP |
| Кэши разработчика | `~/.npm/_cacache`, кэши yarn/pnpm, `brew cleanup`, pip, Gradle, CocoaPods, Cargo, Docker | Лучше вызывать родные команды (`npm cache clean`, `brew cleanup`), чем удалять руками | 2 | Низкий | MVP |
| Старые `node_modules`, `target`, `dist` в проектах | Папки проектов (настраиваемый список) | Как `mo purge` у Mole: только в проектах, не трогавшихся N дней | 2 | Низкий | v1 |
| AI Clutter | `~/.cache/huggingface`, `~/.ollama/models`, `~/.lmstudio`, кэши AI-приложений | Модели огромные, показываем с размером, по умолчанию не отмечаем | 1 | Средний | v1 |
| Вложения Mail | `~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads`, вложения в `~/Library/Mail/V*/` | Для IMAP безопасно (лежат на сервере), для POP опасно | 2 | Средний | v1 |
| Корзины | `~/.Trash`, `/Volumes/*/.Trashes/<uid>` | `~/.Trash` требует Full Disk Access | 1 | Высокий (это окончательно) | MVP |
| Битые настройки | `~/Library/Preferences/*.plist`, не проходящие `plutil -lint` | Выигрыш копеечный, но для паритета ок | 1 | Низкий | v2 |
| Языковые файлы, universal binaries | `.lproj` и лишние архитектуры внутри `.app` | **Ломает подпись кода**: Gatekeeper может не дать запустить, автообновления падают. CleanMyMac делает это на свой страх | 3 | Высокий | Нет |

Под капотом важно:
- **Правила как данные.** Каждая категория описана в JSON (пути, глоб-маски, минимальный возраст, нужен ли админ, режим удаления, уровень риска, "не трогать, если запущено приложение X"). Новые категории добавляются без знания Swift.
- **Размер считаем как занятое на диске**, а не логический размер (`st_blocks`, в Swift это `totalFileAllocatedSize`).
- Честная оговорка: на APFS реально освобождённое место может быть меньше посчитанного из-за клонов файлов, хардлинков и снапшотов. Показываем "примерно", и после очистки сверяем со свободным местом тома.

### 2.2 Карта диска (Space Lens) и большие/старые файлы

| Функция | Как работает | Сложн. | Риск | Фаза |
|---|---|---|---|---|
| Карта диска | Рекурсивный обход с суммированием размеров в дерево. Быстро делается на `getattrlistbulk` (системный вызов, отдаёт атрибуты пачкой) или параллельным обходом через `FileManager.enumerator` с заранее запрошенными ключами и `TaskGroup`. Treemap/sunburst рисуем в SwiftUI `Canvas` | 3 | Низкий | MVP |
| Большие и старые файлы | Тот же обход с фильтром по размеру (например от 50 МБ) и дате. "Когда открывали" берём из Spotlight (`kMDItemLastUsedDate`), потому что `atime` ненадёжен | 2 | Низкий (в Корзину) | MVP |
| Загрузки | Файлы в `~/Downloads` плюс источник из extended attribute `com.apple.metadata:kMDItemWhereFroms` | 1 | Низкий | v1 |
| Инсталляторы | `.dmg`, `.pkg`, `.zip` в Загрузках и на Рабочем столе | 1 | Низкий | v1 |

Подводные камни обхода диска:
- **Firmlinks.** `/` и `/System/Volumes/Data` показывают одни и те же данные, без защиты всё посчитается дважды. Не переходим границы томов, симлинки не раскрываем.
- **Хардлинки** считаем один раз (запоминаем пары device+inode).
- Без Full Disk Access часть папок просто не прочитается: показываем их как "нет доступа", а не как пустые.
- Объём: на типичном Mac 1-3 млн файлов. Обход должен быть потоковым, с прогрессом и отменой, а дерево для UI отдаём урезанным (верхние N уровней, мелочь сворачиваем в "прочее").
- Spotlight (`mdfind "kMDItemFSSize > 100000000"`) отвечает мгновенно, но пропускает неиндексируемые папки. Используем как быстрый первый ответ, а полный обход как точный.

### 2.3 Дубликаты и похожие фото

| Функция | Как работает | Сложн. | Риск | Фаза |
|---|---|---|---|---|
| Дубликаты | Группируем по размеру, затем хеш первых 16 КБ, затем полный хеш (BLAKE3 или xxHash3, они в разы быстрее SHA-256). Нулевые файлы, бандлы `.app` и `~/Library` пропускаем | 3 | Средний | v1 |
| Похожие фото | Перцептивный хеш (dHash/pHash) и группировка по расстоянию Хэмминга. Нативно точнее через Vision (`VNFeaturePrintObservation`) | 4 | Средний | v2 |

Важно: внутрь `.photoslibrary` не лезем никогда, библиотекой управляет Photos (у него с macOS 13 есть свой альбом дубликатов, даём на него ссылку). Клоны APFS выглядят как дубликаты, но удаление клона почти не освобождает место, и надёжно отличить клон публичным API нельзя. Пишем об этом в UI.

### 2.4 Приложения: деинсталлятор, остатки, сброс, обновления

**Список приложений:** `/Applications`, `~/Applications`, читаем `Info.plist` (bundle id, версия, имя), размер, дату последнего запуска из Spotlight, источник (App Store по наличию `Contents/_MASReceipt`, Homebrew по `brew list --cask`, остальное "напрямую").

**Поиск остатков** по bundle id (высокая уверенность) и по имени приложения/разработчика (низкая уверенность, по умолчанию не отмечено):

- `~/Library/`: `Application Support`, `Caches`, `Preferences` (+ `ByHost`), `Containers`, `Group Containers` (префикс Team ID), `Saved Application State`, `HTTPStorages`, `WebKit`, `Logs`, `Cookies`, `LaunchAgents`, `Application Scripts`
- `/Library/`: `Application Support`, `LaunchAgents`, `LaunchDaemons`, `PrivilegedHelperTools`, `Preferences`, `Extensions`
- Чеки установщиков: `pkgutil --pkgs` и `pkgutil --files <id>` показывают, что именно поставил `.pkg`

| Функция | Нюансы | Сложн. | Риск | Фаза |
|---|---|---|---|---|
| Удаление приложения с остатками | Сначала закрыть приложение. Для демонов: `launchctl bootout`, потом удаление (нужен админ). Всё в Корзину. Если приложение из Homebrew, предлагаем `brew uninstall --zap --cask`, это самый чистый путь. Системные приложения в `/System/Applications` защищены SIP, их не показываем как удаляемые | 3 | Средний | MVP |
| Сброс приложения | То же, но удаляем только данные, а `.app` оставляем | 1 (после деинсталлятора) | Средний | v1 |
| Остатки уже удалённых приложений | Сравниваем записи в `~/Library` с bundle id установленных приложений. Много ложных срабатываний (`com.apple.*`, общие фреймворки, group containers), нужен белый список и "уверенность" | 4 | Высокий | v1 |
| Обновления приложений | Sparkle: читаем `SUFeedURL` из `Info.plist`, качаем appcast XML, сравниваем версии. Homebrew: `brew outdated --cask --greedy`. App Store: публичного API нет, используем CLI `mas outdated` если установлен. Обновлять сами не будем: открываем приложение или запускаем `brew upgrade` | 3 | Низкий | v1 |
| Обновления macOS | `softwareupdate --list`, только показать | 1 | Низкий | v2 |

### 2.5 Автозагрузка (Login Items и Background Items)

Где живёт автозапуск:
- launchd-агенты и демоны: `~/Library/LaunchAgents`, `/Library/LaunchAgents`, `/Library/LaunchDaemons` (plist-файлы, парсятся легко). `/System/Library/Launch*` это система, только чтение.
- Современные login items через `SMAppService` (macOS 13+): хранятся в базе Background Task Management. Публичного API, чтобы читать или выключать **чужие** элементы, нет. `sfltool dumpbtm` выдаёт дамп (нужен админ, формат недокументирован и меняется между версиями macOS).
- Старые login items через System Events (AppleScript).

| Функция | Как работает | Сложн. | Риск | Фаза |
|---|---|---|---|---|
| Список всего | plist-файлы + парсинг `sfltool dumpbtm` + System Events. Для каждого элемента: исполняемый файл, существует ли он, подпись (`codesign`/`SecStaticCode`), разработчик | 3 | Низкий | MVP |
| Вкл/выкл агентов пользователя | `launchctl bootout gui/$UID <plist>` + `launchctl disable gui/$UID/<label>`. Файл не удаляем, поэтому полностью обратимо | 2 | Низкий | MVP |
| Вкл/выкл демонов | То же в домене `system`, нужен админ | 2 | Средний | v1 |
| Элементы SMAppService чужих приложений | Публичного API нет. Честно показываем и даём кнопку, открывающую нужную панель System Settings (`x-apple.systempreferences:com.apple.LoginItems-Settings.extension`) | 1 | Низкий | MVP |
| Битые элементы | plist указывает на несуществующий файл: предлагаем удалить | 1 | Низкий | v1 |

### 2.6 Мониторинг и меню-бар (Mac Health)

| Метрика | Источник | Сложн. | Фаза |
|---|---|---|---|
| CPU общий и по ядрам | `host_processor_info` (Mach), вызывается из Swift напрямую через `Darwin` | 1 | MVP |
| Память | `host_statistics64` (wired, active, compressed, free) + давление памяти `kern.memorystatus_vm_pressure_level` | 2 | MVP |
| Топ процессов + завершить | `libproc` (`proc_listpids`, `proc_pidinfo`), завершение через `kill` или `NSRunningApplication.terminate` | 2 | MVP |
| Диск | `statfs` + "доступно с учётом purgeable" (`volumeAvailableCapacityForImportantUsage`) | 1 | MVP |
| Батарея | IOKit: `IOPSCopyPowerSourcesInfo` + реестр `AppleSmartBattery` (циклы, максимальная ёмкость, температура) | 2 | v1 |
| Сеть | Счётчики интерфейсов через `getifaddrs`, считаем скорость за интервал | 2 | v1 |
| Подключённые устройства, батареи Bluetooth | `system_profiler SPBluetoothDataType -json`, IOKit | 3 | v2 |
| Температуры и вентиляторы | Через SMC, недокументировано, на Apple Silicon отличается от Intel | 4 | v2 |
| Меню-бар | `MenuBarExtra` в SwiftUI (стиль `.window`) | 2 | v1 |
| Оценка здоровья и алерты | Своя формула поверх метрик + системные уведомления | 2 | v2 |

Честно про "Free Up RAM": это `sudo purge`, он сбрасывает файловый кэш. На современном macOS это скорее замедляет систему, потому что кэш потом заново набирается. Сделаем кнопку для паритета, но с честной подсказкой.

### 2.7 Обслуживание (Maintenance)

Почти всё это обёртки над стандартными командами. Нужен админ.

| Задача | Команда | Польза | Фаза |
|---|---|---|---|
| Flush DNS | `dscacheutil -flushcache; killall -HUP mDNSResponder` | Иногда помогает с сетью | MVP |
| Переиндексация Spotlight | `mdutil -E /` | Полезно, если поиск сломался | MVP |
| Снапшоты Time Machine | `tmutil listlocalsnapshots /`, `tmutil thinlocalsnapshots / <bytes> 4`, `tmutil deletelocalsnapshots` | Реально освобождает "purgeable" место | MVP |
| Free Up Purgeable Space | Прореживание снапшотов + выгрузка iCloud-файлов. Трюк "создать огромный файл, чтобы система сама почистила" рискованный, не делаем | Средняя | v1 |
| Free Up RAM | `purge` | Сомнительная (см. выше) | v1 |
| Ускорить Mail | Удалить `Envelope Index` при закрытом Mail, он перестроится | Средняя, есть риск | v2 |
| Права доступа | Классический repair permissions мёртв с El Capitan (SIP). Есть `diskutil resetUserPermissions / $(id -u)` для домашней папки | Редко нужна | v2 |
| Periodic scripts | `periodic daily weekly monthly` | Почти ничего не делает на современном macOS, только для паритета | v2 |

### 2.8 Приватность и разрешения

| Функция | Как работает | Сложн. | Риск | Фаза |
|---|---|---|---|---|
| Chrome / Edge / Brave / Arc | SQLite-файлы профиля (`History`, `Cookies`, кэш) в `~/Library/Application Support/<браузер>/`. Браузер должен быть закрыт | 3 | Средний (разлогинит со всех сайтов, если чистить cookies) | v1 |
| Firefox | `places.sqlite`, `cookies.sqlite` в профилях | 3 | Средний | v1 |
| Safari | `~/Library/Safari/History.db`, нужен Full Disk Access, Safari закрыт. Формат меняется, надёжнее открыть встроенную очистку Safari | 3 | Средний | v2 |
| Недавние файлы | `~/Library/Application Support/com.apple.sharedfilelist/*.sfl3`, формат недокументирован | 3 | Низкий | v2 |
| Wi-Fi сети | `networksetup -removepreferredwirelessnetwork en0 <SSID>`, админ | 2 | Низкий | v2 |
| Разрешения приложений (TCC) | Читаем `TCC.db` (только чтение, нужен Full Disk Access). Записывать в неё нельзя (SIP). Можем только сбросить: `tccutil reset <service> <bundle id>`, и открыть нужную панель настроек | 3 | Низкий | v1 |

### 2.9 Безопасность (вместо антивируса)

Почему не антивирус: нужна постоянно обновляемая база сигнатур и команда аналитиков. Своими силами это будет имитация, а значит ложное чувство защищённости. При этом в macOS уже работают XProtect и XProtect Remediator.

Что делаем вместо (по мотивам KnockKnock от Objective-See):

| Функция | Как работает | Сложн. | Фаза |
|---|---|---|---|
| Статус защиты | SIP (`csrutil status`), Gatekeeper (`spctl --status`), FileVault (`fdesetup status`), firewall (`socketfilterfw --getglobalstate`), версия XProtect, автообновления | 1 | v1 |
| Аудит закрепления в системе | Все агенты/демоны, login items, системные расширения (`systemextensionsctl list`), профили конфигурации (`profiles list`), расширения браузеров, cron. Для каждого подпись и нотаризация (`codesign -dv`, `spctl -a -vv`). Флаг на неподписанное и ad-hoc | 3 | v2 |
| Проверка хешей | Хеши подозрительных файлов в MalwareBazaar (abuse.ch, бесплатно) или VirusTotal (нужен свой API-ключ, лимит 500 запросов в день). Отправляем только хеши, не файлы | 2 | v2 |
| YARA-сканирование | `yara-x` через C API или CLI `yara` + правила XProtect из `XProtect.bundle`. Частично дублирует то, что macOS и так делает | 3 | v2 |

### 2.10 Остальное из CleanMyMac

| Функция | Как работает | Сложн. | Фаза |
|---|---|---|---|
| Smart Care (одна кнопка) | Оркестратор над безопасными категориями всех модулей | 2 | MVP (простая версия), v1 (полная) |
| История и статистика (My Activity) | Журнал операций, который мы и так пишем (раздел 6) | 1 | MVP |
| Закреплённые инструменты (My Tools) | Избранное в боковом меню | 1 | v2 |
| Плановая очистка | Свой launchd-агент через `SMAppService.agent` | 2 | v2 |
| Cloud Cleanup | iCloud: `brctl evict <path>` выгружает локальную копию. Google Drive/OneDrive/Dropbox работают через File Provider, их выгрузка возможна только частично (`fileproviderctl evict`, недокументировано) | 3-4 | v2 |
| Screen Cleaning Mode | Перехват клавиатуры и трекпада через `CGEventTap`, нужен доступ Accessibility | 2 | v2 |
| Email Cleanup | Gmail API с OAuth. По сути отдельный продукт, не про Mac | 4 | Сделано (только Gmail, свой OAuth-клиент) |
| Browser Care | Расширение Chrome + native messaging | 4 | v2, под вопросом |
| Объяснения системных файлов через AI | Можно позже подключить Claude API к кнопке "что это за файл?" | 2 | v2 |

---

## 3. Самое сложное, честно

1. **Безопасное удаление.** Главный риск всего проекта: один неверный путь, и удалены чужие данные. Защита в несколько слоёв (раздел 6): одна точка удаления, белый список корней, чёрный список, никаких симлинков, Корзина по умолчанию, dry-run, журнал.
2. **Права доступа macOS (TCC).** Full Disk Access нельзя запросить программно, только отправить пользователя в настройки. Разрешение привязано к подписи приложения: при разработке неподписанная сборка **теряет FDA после каждой пересборки**. Решение: подписывать dev-сборки постоянным сертификатом Apple Development (бесплатно с Apple ID).
3. **Подсчёт места на APFS.** Клоны, снапшоты, purgeable, firmlinks. Цифра "освободим X ГБ" всегда приблизительная, и это надо честно показывать.
4. **Автозагрузка.** База Background Task Management недокументирована и меняется с версиями macOS. Парсер `sfltool dumpbtm` будет ломаться, поэтому он должен падать мягко.
5. **SIP и Signed System Volume.** `/System`, `/usr` (кроме `/usr/local`), `/bin`, `/sbin`, системные приложения доступны только на чтение. Это нормально, мы туда и не лезем. Отключать SIP никогда не предлагаем.
6. **Тестирование.** Код, завязанный на macOS, можно собрать и проверить только на твоём Mac. Облачные потоки Claude работают на Linux, а SwiftUI и Xcode есть только на Mac. Поэтому ядро делим на чистую логику (правила, матчинг остатков, хеши, агрегация дерева), которая собирается и тестируется `swift test` на Linux на фейковой домашней папке, и тонкий macOS-слой за протоколами. UI и интеграционные проверки делаются на твоём Mac через Remote Control.
7. **Привилегированные операции.** Хелпер с правами root, который удаляет пути по запросу, это готовая дыра для повышения привилегий, если его плохо защитить. Для личного использования начинаем с простого и безопасного варианта (раздел 5).

---

## 4. Стек

### Выбор: нативный Swift + SwiftUI

Решение принято 29.11.2026. Сравнение, на котором оно основано:

| | SwiftUI (выбран) | Tauri 2 + React/TS + Rust | Electron |
|---|---|---|---|
| Доступ к API macOS | Лучший, всё родное (ServiceManagement, IOKit, Spotlight, Vision, QuickLook) | Через FFI или системные утилиты | Хуже всех |
| Ощущение приложения | Полностью нативное | Веб-контролы | Веб-контролы |
| Дизайн из Claude Design | Референс, переписывается в SwiftUI | Почти напрямую | Почти напрямую |
| Твой опыт | Swift новый | Rust новый, React знаешь | Всё знаешь |
| Где собирать и тестировать | UI только на Mac (Xcode), чистая логика и на Linux | Ядро на Linux, .app на Mac | Частично Linux |

Что это значит на практике:
- Плюсы: никакого FFI, всё системное доступно напрямую, меньше всего памяти, привилегированный хелпер через `SMAppService` делается штатно, меню-бар через `MenuBarExtra`, Swift Charts для мониторинга, Vision для похожих фото, QuickLook для превью.
- Минусы: Swift для тебя новый; дизайн из Claude Design не превращается в код автоматически (берём токены, компоненты и макеты как спецификацию); UI и интеграцию можно проверить только на твоём Mac, значит потокам понадобится Remote Control или твои ручные прогоны.
- Можно посмотреть PureMac (MIT, тоже SwiftUI) как справочник по путям и правилам. Форкать не предлагаю: проще держать свою архитектуру, а нужное подсматривать.

### Конкретный набор

- Swift 6 (strict concurrency), SwiftUI, минимум macOS 14. Последний стабильный Xcode.
- **Генерация проекта через XcodeGen** (`project.yml`), а не руками в Xcode. Причина: файл `.xcodeproj` при параллельной работе нескольких потоков гарантированно даёт конфликты слияния, а `project.yml` маленький и читаемый. `.xcodeproj` не коммитим.
- Структура: Xcode-приложение `CleanAnalog` + локальные Swift-пакеты:
  - `CleanCoreKit`: чистая логика без AppKit и SwiftUI (модели, правила, движок сканирования по абстрактной файловой системе, матчинг остатков, хеширование, агрегация дерева). Собирается и тестируется `swift test` на Linux.
  - `CleanMacKit`: macOS-реализации протоколов (реальный обход диска, `NSWorkspace`, Spotlight, launchd, IOKit, `libproc`, Корзина, админ-раннер).
  - `CleanUI`: дизайн-система (цвета, типографика, отступы, общие компоненты из брифа).
  - `cleanctl`: CLI на `swift-argument-parser` поверх тех же пакетов (dry-run из терминала, удобно для отладки).
- Библиотеки: по минимуму. `swift-argument-parser`, `GRDB` (SQLite для браузеров и TCC) или системный `SQLite3`, `CryptoKit` (SHA-256) или пакет BLAKE3 для дубликатов. Остальное из SDK: `FileManager`, `getattrlistbulk`, `NSMetadataQuery`, `ServiceManagement`, `IOKit`, `Charts`, `Vision`, `QuickLookUI`.
- Правила очистки: JSON в ресурсах пакета (формат в разделе 6), чтобы добавлять категории без Swift.
- Тесты: `swift-testing` для пакетов, генератор фейковой домашней папки с мусором.

Что нужно поставить на Mac: Xcode (полный, не только CLT), `brew install xcodegen swiftlint`, желательно `mas`. Для подписи dev-сборок: войти в Xcode со своим Apple ID (бесплатная команда Personal Team).

---

## 5. Права, песочница, подпись

| Тема | Решение |
|---|---|
| App Sandbox | **Не используем.** В песочнице чистильщик не может трогать чужие файлы. Следствие: никакого App Store, для личного использования это не важно |
| Full Disk Access | Нужен для Mail, Safari, бэкапов iOS, `~/.Trash`, чужих контейнеров, TCC.db. Определяем, есть ли он, пробным чтением защищённого файла. Если нет, экран онбординга с кнопкой, открывающей `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`, и автопроверкой |
| Доступ к данным других приложений | С macOS 14/15 обращение к чужим `~/Library/Containers` вызывает отдельный запрос. С FDA обычно не спрашивает |
| Automation (Apple Events) | Если управляем Finder или System Events через AppleScript (закрыть приложение, старые login items), macOS спросит разрешение один раз |
| Привилегированные операции, этап 1 | `osascript -e 'do shell script "..." with administrator privileges'`: стандартный системный запрос пароля. Только фиксированный список команд, никаких произвольных путей от UI. Просто и безопасно для личного использования |
| Привилегированные операции, этап 2 (если надоест вводить пароль) | Хелпер через `SMAppService.daemon` (macOS 13+) с XPC. Обязательно проверка подписи клиента при каждом подключении. Требует стабильной подписи с Team ID |
| SIP | Не трогаем защищённые пути, не просим его отключать |
| Подпись | Dev-сборки подписываем сертификатом Apple Development (бесплатно), иначе FDA слетает после каждой пересборки |
| Нотаризация | Для себя не нужна: собранное локально приложение не получает атрибут карантина. Если качаешь свою сборку из GitHub Releases, нужно `xattr -dr com.apple.quarantine` или "Open Anyway" в настройках безопасности. Чтобы раздавать друзьям, понадобится Developer ID и нотаризация ($99 в год) |
| Целевая версия | macOS 14+ (проверить твою версию и чип, от этого зависят пути и мониторинг) |

---

## 6. Архитектура ядра и контракты

### Слои

```
CleanAnalog.app (SwiftUI views, feature modules)
   │ uses
CleanUI (design system)      CleanMacKit (macOS implementations)
   │                               │ implements protocols from
   └───────────── CleanCoreKit (models, rules, engines, protocols) ─┘
```

UI никогда не трогает файловую систему напрямую: только через сервисы из `CleanCoreKit`, реализованные в `CleanMacKit`.

### Слой безопасности (один на всё приложение)

Каждое удаление проходит через один тип `SafeRemover`:
1. Путь стандартизируется (`resolvingSymlinksInPath` только для проверки), симлинки не раскрываются и не удаляются по цели.
2. Путь должен лежать внутри разрешённого корня из правила.
3. Путь не должен попадать в чёрный список (`/System`, `/usr`, `/bin`, `/sbin`, `~/Documents`, `~/Desktop`, `*.photoslibrary`, пользовательские исключения и т.д.). Чёрный список побеждает белый.
4. Режим по умолчанию: в Корзину (`FileManager.trashItem`). Прямое удаление только для заведомо восстанавливаемых кэшей.
5. Dry-run возвращает тот же отчёт, но ничего не трогает.
6. Каждая операция пишется в `~/Library/Logs/CleanAnalog/operations.jsonl`.

### Общие типы (контракт между пакетами)

```swift
// CleanCoreKit/Models. Single source of truth for all feature modules.
public enum Risk: String, Codable, Sendable { case safe, review, caution }
public enum RemoveMode: String, Codable, Sendable { case trash, delete }

public struct ScanItem: Identifiable, Codable, Sendable, Hashable {
    public let id: String            // stable hash of path + module
    public let url: URL
    public let sizeBytes: Int64      // allocated size on disk
    public let isDirectory: Bool
    public let moduleID: ModuleID    // .junk, .apps, .largeFiles, ...
    public let categoryID: String    // e.g. "xcode-derived-data"
    public let risk: Risk
    public let selectedByDefault: Bool
    public let reason: String        // "why this is safe to remove"
    public let lastUsed: Date?
    public let requiresAdmin: Bool
}

public struct ScanResult: Sendable {
    public let moduleID: ModuleID
    public let startedAt: Date
    public let finishedAt: Date
    public let items: [ScanItem]
    public let inaccessible: [URL]   // skipped due to missing permissions
    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }
}

public struct ScanProgress: Sendable {
    public let moduleID: ModuleID
    public let currentPath: String
    public let itemsFound: Int
    public let bytesFound: Int64
    public let fraction: Double?
}

public struct RemoveRequest: Sendable { public let items: [ScanItem]; public let mode: RemoveMode; public let dryRun: Bool }

public struct RemoveReport: Sendable {
    public let freedBytesEstimated: Int64
    public let freedBytesMeasured: Int64   // volume free space delta
    public let succeeded: [ScanItem.ID]
    public let failed: [(ScanItem.ID, String)]
    public let skippedNeedsAdmin: [ScanItem.ID]
}

// Every scanning module conforms to this.
public protocol Scanner: Sendable {
    var moduleID: ModuleID { get }
    func scan(options: ScanOptions) -> AsyncThrowingStream<ScanEvent, Error> // .progress / .finished(ScanResult)
}

public protocol Remover: Sendable {
    func remove(_ request: RemoveRequest) async -> RemoveReport
}
```

Остальные контракты сервисов (каждый принадлежит своему пакету работ): `DiskTreeService`, `AppInventoryService`, `LaunchItemService`, `SystemStatsService` (`AsyncStream<SystemSnapshot>`), `MaintenanceService`, `PrivilegedRunner`, `PermissionService`, `OperationLog`.

### Формат правила очистки

```json
{
  "id": "xcode-derived-data",
  "module": "junk",
  "title": "Xcode DerivedData",
  "paths": ["~/Library/Developer/Xcode/DerivedData/*"],
  "minAgeDays": 0,
  "risk": "safe",
  "mode": "delete",
  "requiresAdmin": false,
  "skipIfRunning": ["com.apple.dt.Xcode"],
  "reason": "Build cache. Xcode regenerates it on the next build."
}
```

---

## 7. Экраны (кратко)

Полный бриф для Claude Design лежит в [DESIGN_BRIEF.md](DESIGN_BRIEF.md). Список:

1. Онбординг и права (Full Disk Access, объяснение админ-запросов)
2. Главная / Smart Scan (диск, здоровье, одна кнопка)
3. Системный мусор
4. Карта диска (Space Lens)
5. Большие и старые файлы
6. Дубликаты и похожие фото
7. Загрузки и инсталляторы
8. Приложения: список, деинсталлятор, сброс, остатки удалённых
9. Обновления приложений
10. Автозагрузка
11. Мониторинг (CPU, память, процессы, батарея, сеть)
12. Обслуживание
13. Приватность и разрешения
14. Безопасность (аудит)
15. Облака
16. История операций
17. Настройки
18. Попап в меню-баре
19. Общие паттерны: экран сканирования, просмотр результатов, подтверждение удаления, отчёт после очистки, пустые состояния, ошибки прав

---

## 8. Разбивка на пакеты работ

Принципы:
- Сначала один поток делает фундамент (WP0). Пока его нет, параллелить нельзя: потоки начнут придумывать свои типы и стили.
- Каждый пакет владеет своими папками: `Packages/CleanCoreKit/Sources/CleanCoreKit/<Module>/`, `Packages/CleanMacKit/Sources/CleanMacKit/<Module>/`, `App/Features/<Module>/` и своими тестами. В чужие папки не лезет.
- Общие точки (список модулей в сайдбаре, регистрация сервисов в `AppEnvironment`, `project.yml`) меняются одной строкой на модуль, конфликты тривиальные. Новые файлы XcodeGen подхватывает сам по папкам, так что `project.yml` трогать почти не нужно.
- Изменение общих типов только отдельным маленьким PR "contract change", иначе потоки разъедутся.
- Каждый пакет: своя ветка, PR в `main`. Логика тестируется `swift test` (на Linux в облаке тоже), UI и macOS-слой проверяются на твоём Mac по чек-листу (Remote Control или ты сам).
- Нужен git-репозиторий на GitHub, чтобы потоки работали через PR. Сейчас папка пустая.

### Волна 0: фундамент (последовательно, один поток)

**WP0. Каркас и контракты.** `project.yml` (XcodeGen), три локальных пакета, CLI `cleanctl`, типы и протоколы из раздела 6, `SafeRemover` + журнал + dry-run, загрузчик JSON-правил, `PermissionService` (проверка Full Disk Access) и экран онбординга, `CleanUI` с токенами и базовыми компонентами из Claude Design (сайдбар, макет просмотра результатов, диалог подтверждения, прогресс, тост, бейдж риска), генератор фикстур, GitHub Actions: `swift test` для `CleanCoreKit` на Linux и сборка всего на macOS-раннере, SwiftLint.
Готово, когда: модуль-пример проходит весь путь scan, review, remove (dry-run) в UI и в CLI.

### Волна 1: MVP (параллельно, 6 потоков)

| Пакет | Что внутри | Зависит от | Отдаёт наружу |
|---|---|---|---|
| **WP1. Мусор** | Правила для кэшей, логов, temp, Корзин, Xcode, dev-кэшей, бэкапов iOS. Экран "Системный мусор" | WP0 | `JunkScanner`, набор правил |
| **WP2. Карта диска и большие файлы** | Быстрый обход (`getattrlistbulk`), дерево с учётом firmlinks и хардлинков, кэш результата, treemap/sunburst на `Canvas`, экран больших и старых файлов с QuickLook | WP0 | `DiskTreeService`, `LargeFilesScanner`, общий walker для WP7 |
| **WP3. Приложения** | Инвентарь, матчинг остатков с уровнем уверенности, закрытие приложения, удаление в Корзину, путь через Homebrew. Экран приложений | WP0 | `AppInventoryService`, данные для WP9 |
| **WP4. Автозагрузка** | Парсинг launchd, `sfltool dumpbtm` (мягкое падение), проверка подписи (`SecStaticCode`), вкл/выкл агентов, ссылки в System Settings | WP0 | `LaunchItemService`, данные для WP10 |
| **WP5. Мониторинг** | `SystemStatsService` (`host_statistics64`, `host_processor_info`, `libproc`), давление памяти, процессы с завершением, диск. Экран мониторинга на Swift Charts | WP0 | Поток метрик для меню-бара и главной |
| **WP6. Обслуживание и админ-раннер** | `PrivilegedRunner` через `osascript ... with administrator privileges` с фиксированным списком команд, задачи DNS, Spotlight, снапшоты TM. Экран обслуживания | WP0 | `PrivilegedRunner` для WP1/WP3/WP4 |

После волны 1: **WP-I1. Главная и Smart Scan** (один поток): собирает безопасные категории из WP1-WP6 в одну кнопку и экран главной, плюс История операций.

### Волна 2: полное покрытие (параллельно)

| Пакет | Что внутри | Зависит от |
|---|---|---|
| **WP7. Дубликаты и похожие фото** | Хеширование по ступеням, правила авто-выбора, похожие фото через Vision (`VNFeaturePrintObservation`) | WP2 (walker) |
| **WP8. Приватность и разрешения** | Chrome-подобные браузеры, Firefox, Safari (по возможности), чтение TCC и `tccutil reset`, недавние файлы, Wi-Fi | WP0, WP6 |
| **WP9. Обновления и остатки удалённых приложений** | Sparkle appcast, `brew outdated`, `mas outdated`, поиск сирот в `~/Library` | WP3 |
| **WP10. Безопасность** | Статус защиты, аудит закрепления, проверка подписей, хеши в MalwareBazaar/VirusTotal | WP4 |
| **WP11. Меню-бар, алерты, плановая очистка** | `MenuBarExtra`, `UserNotifications`, свой агент через `SMAppService.agent`, оценка здоровья. Опционально хелпер `SMAppService.daemon` вместо запроса пароля | WP5, WP-I1 |
| **WP12. Батарея, сеть, устройства** | IOKit (`AppleSmartBattery`), счётчики интерфейсов, Bluetooth | WP5 |
| **WP13. Облака и мелочи** | `brctl evict` для iCloud, File Provider по возможности, вложения Mail, AI Clutter, Screen Cleaning Mode, My Tools | WP1 |

Сознательно не делаем: удаление языковых файлов и лишних архитектур из `.app` (ломает подпись). Под вопросом (отдельные продукты): Email Cleanup, Browser Care.

### Как запускать потоки

Для каждого пакета я напишу короткий бриф: цель, владение папками, контракт (какие протоколы реализует), что нельзя трогать, критерии готовности, чек-лист ручной проверки на Mac. Логику потоки пишут и тестируют в облаке, а сборку в Xcode и проверку UI делают на твоём Mac через Remote Control. Это главное отличие от варианта с Tauri: твой Mac нужен чаще, и параллельных сборок на нём лучше держать не больше двух-трёх одновременно.

---

## 9. Порядок действий

1. Отдаёшь [DESIGN_BRIEF.md](DESIGN_BRIEF.md) в Claude Design, получаешь макеты и дизайн-систему (токены и компоненты, которые потом переносим в `CleanUI`).
2. Создаёшь репозиторий на GitHub и подключаешь его к проекту. Ставишь на Mac Xcode и XcodeGen.
3. Поток WP0 собирает каркас.
4. Параллельно запускаем WP1-WP6.
5. WP-I1, потом волна 2.

## 10. Открытые вопросы

- Какая у тебя версия macOS и чип (Apple Silicon или Intel)?
- Стоят ли уже полный Xcode и Homebrew? Вошёл ли ты в Xcode со своим Apple ID (нужно для подписи dev-сборок)?
- Название приложения: пока рабочее "CleanAnalog".
- Нужен ли в будущем вариант раздавать друзьям (тогда нотаризация и $99 в год)?
