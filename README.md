# CleanAnalog

Личная бесплатная альтернатива CleanMyMac на Swift 6 + SwiftUI, macOS 14+.
План и разбивка на пакеты работ: [PLAN.md](PLAN.md). Бриф дизайна: [DESIGN_BRIEF.md](DESIGN_BRIEF.md).
Макеты Claude Design (система Nocturne): [design/mockups](design/mockups), главный файл `CleanAnalog Mockups.dc.html`.

## Статус (WP0, фундамент)

| Что | Состояние |
|---|---|
| Контракты (`ScanItem`, `Scanner`, `Remover`, `RemoveReport`...) | Готово, `Packages/CleanCoreKit/Sources/CleanCoreKit/Models` |
| `SafeRemover` (белый и чёрный списки, Корзина, dry-run, журнал, Undo, проверка «файл изменился после скана») | Готово, покрыто тестами |
| Правила очистки в JSON + `RuleScanner` | Готово, `Resources/junk-rules.json` (12 правил) |
| Журнал операций `~/Library/Logs/CleanAnalog/operations.jsonl` | Готово, экран History читает его |
| Проверка Full Disk Access + онбординг | Готово |
| `CleanUI`: токены Nocturne (тёмная и светлая темы), компоненты из макетов | Готово |
| Все экраны из брифа | Готово. System Junk и Uninstaller работают по-настоящему, остальные на sample data (метка "Sample data") |
| WP3 Uninstaller: инвентарь, остатки с уверенностью High/Low, Quit, Reset, Homebrew | Готово, `CleanCoreKit/Apps`, `CleanMacKit/Apps`, `Features/Apps` |
| WP8 Privacy: браузеры (Chromium, Firefox, Safari), недавние объекты, Wi-Fi, разрешения TCC (чтение и `tccutil reset`) | Готово, `CleanCoreKit/Privacy`, `CleanMacKit/Privacy`, `Features/Privacy`. Файлы в Корзину через `SafeRemover`, правки баз SQLite на месте, dry run соблюдается |
| Email Cleanup (Gmail): подписки, Never Opened, старые промо, Social/Updates/Forums, топ отправителей, большие письма, спам, черновики. Архив и корзина с Undo, отписка в один клик (RFC 8058), страница или письмо для остальных | Готово, `CleanCoreKit/Email`, `CleanMacKit/Email`, `Features/EmailCleanup`. Нужен свой OAuth-клиент Google (Desktop app, проект в Testing, вход живёт 7 дней), шаги на самом экране. Читаются только заголовки (`format=metadata`), кэш в `~/Library/Application Support/CleanAnalog/Email`, токены в Keychain |
| WP9 Updates (Sparkle, `brew outdated`, `mas` / App Store lookup) и Leftovers удалённых приложений | Готово, `CleanCoreKit/Updates`, `CleanCoreKit/Orphans`, `CleanMacKit/Updates`, `Features/Apps` |
| WP-I1 Overview и Smart Scan: одна кнопка запускает Junk, Large & Old Files, Applications, Startup Items и Maintenance вместе, карточки на реальных данных, "Run safe actions" чистит только Safe-мусор без админ-прав (dry run уважается) | Готово, `CleanCoreKit/SmartScan`, `Features/Overview/SmartScanModel.swift` |
| WP7 Duplicates и Similar Photos: хеширование по ступеням (размер, края 16 КБ, полный xxHash64x2), правила "что оставить", копии в git/hg/svn и PostgreSQL папках не выбираются, похожие фото через Vision с "Best" | Готово, `CleanCoreKit/Duplicates`, `CleanMacKit/Duplicates`, `Features/Duplicates` |
| History: фильтр по модулю, скрытие dry run, Reveal / Copy path, итоги через `OperationHistory` | Готово, `CleanCoreKit/History` |
| CLI `cleanctl` | Готово: `rules`, `scan`, `clean` (dry-run по умолчанию), `history`, `apps`, `updates`, `leftovers`, `dupes`, `similar` |
| XcodeGen `project.yml`, CI для GitHub Actions | Готово (CI заработает, когда появится репозиторий) |

**Dry run включён по умолчанию.** Пока он включён, очистка только показывает отчёт и пишет его в History. Выключается в Settings > Cleanup.

## Сборка

Нужно: Xcode 16+ (проверено на Xcode 27.2), `brew install xcodegen`.

```bash
# Тесты ядра (работают и на Linux)
swift test --package-path Packages/CleanCoreKit

# Приложение как .app без Xcode-проекта
scripts/build-app.sh            # release
scripts/build-app.sh debug
open dist/CleanAnalog.app

# Xcode-проект (не коммитится)
xcodegen generate && open CleanAnalog.xcodeproj

# CLI
swift run cleanctl scan
swift run cleanctl clean --demo
swift run cleanctl apps                       # приложения по размеру, только чтение
swift run cleanctl apps --leftovers docker    # что Uninstaller найдёт для приложения
swift run cleanctl privacy                    # браузеры, недавние объекты, Wi-Fi, TCC, только чтение
swift run cleanctl updates                    # новые версии: Sparkle, Homebrew, App Store (только чтение)
swift run cleanctl leftovers                  # остатки удалённых приложений в ~/Library (только чтение)
swift run cleanctl dupes [папка]              # одинаковые файлы, только чтение
swift run cleanctl similar ~/Pictures         # похожие фото (Vision), только чтение
```

Полезные флаги запуска (для отладки и скриншотов): `open dist/CleanAnalog.app --args -startScreen junk -autoScan YES -theme light`.
`scripts/screenshot.sh <screen> <out.png>` делает скриншот окна. Settings > Advanced > Demo data подменяет домашнюю папку фейковой с данными из брифа.

### Full Disk Access и подпись

FDA привязан к подписи приложения. Ad-hoc подписанная сборка теряет FDA после каждой пересборки
(TCC запоминает хеш конкретного бинарника). Со стабильным сертификатом TCC запоминает сертификат, и доступ переживает пересборки.

Один раз сделай одно из двух:
- Xcode > Settings > Accounts > выбери Apple ID > Manage Certificates > `+` > Apple Development
  (просто войти в Apple ID мало, сертификат надо создать). Для Xcode-проекта ещё впиши `DEVELOPMENT_TEAM` в `project.yml`.
- или `scripts/create-signing-identity.sh`: самоподписанный "CleanAnalog Local Signing" в login keychain на 10 лет.

`scripts/build-app.sh` выбирает подпись так: `$CLEANANALOG_SIGN_IDENTITY`, потом Apple Development, потом CleanAnalog Local Signing,
иначе ad-hoc. После первой сборки с новой подписью удали старую строку CleanAnalog в Full Disk Access (`-`) и добавь
`dist/CleanAnalog.app` заново (`+`), дальше она сохраняется.

## Структура

```
App/Sources/
  App/            точка входа, AppModel, AppEnvironment (реестр сервисов), навигация
  Features/<Module>/   экраны; каждый пакет работ владеет своей папкой
  Mocks/SampleData.swift  данные из брифа для экранов, которые ещё не подключены
Packages/
  CleanCoreKit/   чистая логика без AppKit/SwiftUI: модели, правила, SafeRemover, журнал, FakeHome
  CleanMacKit/    реализации для macOS: файловая система, Корзина, FDA, том, System Settings
  CleanUI/        токены Nocturne (Palette, Typo, Space, Radius, Symbol) и общие компоненты
Tools/cleanctl/   CLI поверх тех же пакетов
design/mockups/   исходники макетов из Claude Design
```

## Правила для пакетов работ (WP1-WP13)

- Каждый пакет пишет в свои папки: `Packages/*/Sources/*/<Module>/`, `App/Sources/Features/<Module>/`, свои тесты.
- Удаление файлов только через `SafeRemover`. Никаких `FileManager.removeItem` в фичах.
- Команды от root только через `env.privileged` (`PrivilegedRunner`) и фабрики `PrivilegedCommand` (фиксированный список, `CleanCoreKit/Maintenance/PrivilegedCommand.swift`). Новая команда: своя фабрика в `extension PrivilegedCommand` и, если нужно, кейс в `Executable`, отдельным contract change.
- UI берёт цвета и шрифты только из `CleanUI` (`Palette.*`, `Typo.*`), иконки из `Symbol.*` (карта SF Symbols из макета 1a).
- Новый сервис: протокол в `CleanCoreKit/Services`, реализация в `CleanMacKit`, одна строка в `AppEnvironment`.
- Изменения общих типов в `Models.swift` отдельным маленьким PR.
- Новая область Smart Scan (например Updates от WP9): кейс в `SmartScanArea`, своя `...Finding` с `card` в `CleanCoreKit/SmartScan`, статус и находка в `SmartScanModel`. Safe actions по-прежнему только `SmartScanSafeActions`.
- Когда экран переходит с sample data на настоящие данные, убрать `SampleDataTag()` из его заголовка и его часть из `SampleData.swift`.

### Меню-бар, алерты, плановая очистка (WP11)

- Оценка здоровья и алерты: `CleanCoreKit/Health` (`HealthScore`, `HealthAlertRules`, `AlertGate` с cooldown, `CleanupSchedule`). В приложении их крутит `HealthMonitor` (свой сэмплер раз в 10 с), он же шлёт системные уведомления. Новый алерт: кейс в `HealthAlertKind` и правило в `HealthAlertRules`.
- Плановая очистка: launchd-агент `App/LaunchAgents/dev.alex.CleanAnalog.cleanup.plist` регистрируется через `SMAppService.agent` из Settings > Schedule. Раз в час он запускает `CleanAnalog --scheduled-cleanup`, процесс без окон проверяет расписание и выходит, если рано. Чистит только то, что Smart Scan считает Safe, с учётом Dry run, Trash и Exclusions.
- Проверить руками: `dist/CleanAnalog.app/Contents/MacOS/CleanAnalog --scheduled-cleanup --force` (нужно включённое расписание; при dry run ничего не удаляет, только пишет в историю и шлёт уведомление).
- Агент и "Launch at login" работают только из `.app` (`scripts/build-app.sh`), не из `swift run`.

### Что на sample data и какой пакет это заменит

| Экран | Пакет |
|---|---|
| Large & Old Files, Downloads, Space Map, разбивка диска на Overview | WP2 |
| Startup Items | WP4 |
| Monitor, Live health (CPU, память, сеть, батарея) | WP5, WP12 |
| Privacy | WP8 |
| Security | WP10 |
| Cloud | WP13 |
