# bentoo-dev

[English](README.md) · [Português (Brasil)](README.pt-BR.md) · [Español](README.es.md) · **Русский** · [简体中文](README.zh-CN.md)

> Перевод английского [`README.md`](README.md), который является эталоном: при расхождении верен английский текст.

Плагин Claude Code для разработки и сопровождения **ebuild-файлов и оверлеев Gentoo**. Содержит специализированные скиллы, субагенты, хуки, мониторы и справочные материалы для всего жизненного цикла ebuild — создание, редактирование, обновление версии (bump), очистка, QA-проверка.

> **Статус:** v0.5.0 — записи выполняются inline, хуки перестроены по 234 реальным сессиям (намного меньше ложных напоминаний, ошибок lint и запросов при rm), пять вспомогательных скриптов без root, намерение `compat` для новых целей Python (см. `CHANGELOG.md`).
> **Целевая спецификация:** Claude Code v2.1.259+ (работает и в более поздних версиях).

> **Не привязан к конкретному оверлею.** Хотя плагин сопровождается проектом Bentoo,
> он рассчитан на **любой** активный оверлей Gentoo. Соглашения берутся из
> `metadata/layout.conf` обнаруженного оверлея (`masters`, `thin-manifests`,
> `manifest-hashes`), а не из его имени. Примеры с оверлеем bentoo
> приведены лишь для иллюстрации.

### Минимальные версии Claude Code

| Возможность, используемая плагином                          | Мин. версия     |
|-------------------------------------------------------------|:---------------:|
| Флаг `--bare` (несовместим с командами `/bentoo-dev:*`)     | v2.1.81         |
| Хуки `SessionStart` / `CwdChanged`                          | v2.1.83         |
| JSON-структура `PreToolUse` `permissionDecision: "ask"`     | v2.1.83         |
| `permissionDecision: "defer"` (только headless-режим `-p`)  | v2.1.89         |
| `hookSpecificOutput.sessionTitle` (UserPromptSubmit)        | v2.1.94         |
| Фоновые мониторы `monitors/monitors.json`                   | v2.1.105        |
| `claude plugin tag` (публикация релизов)                    | v2.1.118        |
| Хуки в exec-форме (`"args": []`)                            | v2.1.139        |
| Поле манифеста `displayName`                                | v2.1.143        |
| `additionalContext` из `Stop`/`SubagentStop`                | v2.1.163        |
| Условия `if:`, корректно привязанные к совпавшей команде    | v2.1.259        |
| Целевая спецификация в целом                                 | **v2.1.259+**   |

Каждая строка выше сверена с
[CHANGELOG upstream](https://github.com/anthropics/claude-code/blob/main/CHANGELOG.md),
кроме двух, у которых нет записи в changelog и которые перенесены без проверки:
`displayName` (v2.1.143) и появление
`permissionDecision: "ask"` (v2.1.83 — более поздняя запись в v2.1.101 упоминает его
как уже существующий, так что возможность реальна; не подтверждена лишь версия,
в которой он появился). У `statusMessage` тоже нет записи в changelog, поэтому он
указан вовсе без версии, а не с угаданной.

Общая целевая версия — максимальная из таблицы, а не меньшая: плагин использует все
перечисленные возможности. В частности, v2.1.259 исправила проблему *«условия хуков `if`
вроде `Bash(cat *)` срабатывали на посторонних командах Bash»* — этот плагин пропускает
шестнадцать хуков через `if: Bash(cp *)` / `(mv *)` / `(sed *)` / `(cat *)` / `(tee *)` /
`(perl *)` / `(git mv *)` / `(pycargoebuild *)`, поэтому в более ранних версиях
они срабатывают на посторонних командах. Скрипты завершаются с кодом 0, если команда не записала
`.ebuild`, так что поведение корректно в любом случае; различаются лишь лишние запуски.

---

## Возможности

- **Единая точка входа на естественном языке** — `/bentoo-dev:bentoo "<instruction>"`.
  Скилл получает запрос в свободной форме, определяет намерение
  (`create` / `bump` / `edit` / `qa` / `clean` / `bootstrap` / `compat`), при неоднозначности переспрашивает пользователя,
  загружает соответствующую процедуру (`skills/bentoo/references/<intent>.md`)
  и выполняет её **в основном потоке**. Примеры:
  - `/bentoo-dev:bentoo "create dev-libs/foo 1.2.3 from <upstream>"`
  - `/bentoo-dev:bentoo "bump app-misc/bar to 2.1"`
  - `/bentoo-dev:bentoo "add USE flag wayland to games-util/baz"`
  - `/bentoo-dev:bentoo "run QA on the whole overlay"` → субагент `qa-checker`
  - `/bentoo-dev:bentoo "clean the whole overlay"`
  - `/bentoo-dev:bentoo "bootstrap a new overlay at ~/myoverlay"`
  - `/bentoo-dev:bentoo "add python3_15 to every dev-python package"` → `compat`

  Автозапуск по совпадению с описанием по-прежнему работает — фраза *«bump mesa to 26.0.5»*
  или *«package XYZ from .deb»* вызывает скилл автоматически, без ввода `/bentoo-dev:bentoo`.
- **Записи — inline, субагенты — только для чтения.** Субагент-писатель сначала должен
  заново узнать всё, что основной поток уже знает; по замерам это стоило больше
  токенов и времени, чем запись inline, а `effort` выше значения сессии по умолчанию
  ничего не давал. Единственный субагент плагина — `qa-checker`
  (только чтение, заранее подгружает gotchas через `skills:`); кроме того, скилл раздаёт
  независимые запросы только на чтение параллельным субагентам. Ни один компонент не задаёт `effort`.
- **Детерминированные хуки** на 11 событий жизненного цикла — полная таблица в разделе [Хуки](#хуки). Ключевые из них:
  - `SessionStart` / `CwdChanged` (автоопределение оверлея, кэшируется в виде сводки ограниченного размера).
  - `PreToolUse` Bash (защита rm: `ask` только когда у пакета не осталось бы ни одного ebuild).
  - `PostToolUse` Write|Edit (lint, напоминание о Manifest — Edit учитывается, только если он затрагивает `SRC_URI` или переменную, которую тот раскрывает).
  - `PostToolUse` Bash `if: cp|mv|sed|cat|tee|perl|git mv|pycargoebuild` (ловит записи `.ebuild` через Bash в обход Write|Edit; учитывается только то, что команда действительно **записала** — `sed -n`, `grep`, источник `cp` являются чтением; `FileChanged` намеренно не используется — он сопоставляет буквальные имена файлов, а не glob-шаблоны).
  - `Stop` / `SubagentStop` (проверка Manifest + `metadata.xml` для ebuild, записанных **этим потоком**, — никогда не для worktree или черновиков других сессий).
  - `PreCompact` (повторно внедряет сведения об оверлее, чтобы они пережили сжатие контекста) и
    `StopFailure` (записывает завершения из-за ошибок API в `${CLAUDE_PLUGIN_DATA}/stop-failures.log`).
- **Вспомогательные скрипты, которым не нужен root** — `prove-build.sh` (выполняет фазы до `install` в приватном корне конфигурации; `VERDICT: PASS — STOPPED AT <phase> — not merged`), `pretend-resolve.sh` (`emerge -pv` против checkout), `egencache-checkout.sh` (md5-cache только для указанных пакетов, побочные перезаписи откатываются), `refresh-crates.sh` (CRATES / tarball Go vendor против нового lockfile, `pycargoebuild` при `--apply`), `verify-distfile.sh` (GET + размер + хеши для каждого `SRC_URI`, никогда HEAD). См. [Вспомогательные скрипты](#вспомогательные-скрипты).
- **Фоновые мониторы** (v2.1.105) для ELOG Portage и, по явному включению, находок `pkgcheck`, привязанные к соответствующим вызовам скиллов.
- **Стиль вывода** `qa-report` для детерминированных, машиночитаемых QA-отчётов.
- **Локализованные запросы разрешений** — запрос `ask` хука защиты rm следует вашей локали (`LANGUAGE`, `LC_ALL`, `LC_MESSAGES`, `LANG`, как в gettext) на испанском, бразильском португальском, русском и упрощённом китайском, а в остальных случаях выводится на английском. Всё, что читает Claude, — скиллы, агенты, справочники, контекст хуков, причины `deny` и `block` — намеренно остаётся на английском: переведённый промпт ухудшает работу модели и не помогает ни одному пользователю. См. `scripts/lib/i18n.sh`.
- **Англоязычные триггеры** собраны в `description` и `when_to_use` скилла `bentoo` для точного автозапуска во всех семи операциях. Начиная с 0.3.0 скилл больше не запускается автоматически по инструкции на другом языке; вызывайте его явно: `/bentoo-dev:bentoo "…"`.
- **15 шаблонов ebuild** в `assets/templates/` (включая `source-pypi`, `virtual`, `acct-user`, `acct-group`) + `metadata.xml` + `news-item.txt` по GLEP 42; каноническая подстановка плейсхолдеров через `render-template.sh --env` с параметрами `@@EAPI@@` (по умолчанию 8; `EAPI=9` — по явному выбору) и `@@KEYWORDS@@`.
- **Профили для оверлеев** в `assets/profiles/` — сейчас `bentoo` и `default`.
- **Модульные справочники** в `references/` — `gotchas.md` подгружается заранее как скилл; остальные загружаются по требованию.

---

## Установка

### Локально (разработка / личное использование)

Склонируйте репозиторий в рабочий каталог и подключите плагин через `--plugin-dir`:

```bash
git clone <this-repo> ~/.claude/plugins/bentoo-dev
claude --plugin-dir ~/.claude/plugins/bentoo-dev
```

### Marketplace

Установите из marketplace, который хранится в этом репозитории (в один шаг в Claude Code 2.1.275+):

```bash
/plugin install bentoo-dev --marketplace obentoo/bentoo-dev
```

В более ранних версиях сначала добавьте marketplace:

```bash
/plugin marketplace add obentoo/bentoo-dev
/plugin install bentoo-dev@bentoo-dev
```

### Пользовательские параметры

Задайте свои данные Gentoo-мейнтейнера один раз через `userConfig` (Claude Code спросит их при установке) или отредактировав конфигурацию плагина:

| Ключ                      | Назначение                                           | По умолчанию             |
|---------------------------|------------------------------------------------------|--------------------------|
| `maintainer_email`        | `<email>` в `metadata.xml`                           | _(пусто)_                |
| `maintainer_name`         | `<name>` в `metadata.xml` (необязательно, GLEP 68)   | _(пусто)_                |
| `maintainer_type`         | атрибут `type=` (`person` / `project` / `nobody`)    | `person`                 |
| `default_keywords`        | KEYWORDS для новых ebuild                            | `~amd64`                 |
| `preferred_overlay_path`  | Необязательный путь к оверлею по умолчанию (если пусто — определяется автоматически) | _(не задан)_ |
| `pkgcheck_watch`          | Запускать фоновый монитор `pkgcheck-watch`           | `false`                  |

Значения мейнтейнера поставляются **пустыми**. Если email не задан, процедура `create`
спрашивает вас (или берёт его из профиля оверлея), а `render-template.sh` пишет
`<!-- maintainer-needed -->` вместо того, чтобы выдумывать блок `<maintainer>`.

Эти значения передаются скриптам и субагентам как переменные окружения `CLAUDE_PLUGIN_OPTION_*` (актуальный по спецификации префикс согласно справочнику `env-vars` Claude Code v2.1.x).

---

## Структура

```
bentoo-dev/
├── .claude-plugin/plugin.json      # manifest (semver, userConfig)
├── README.md
├── CHANGELOG.md
├── LICENSE
├── skills/                         # 1 user-invocable + 1 internal preload
│   ├── bentoo/
│   │   ├── SKILL.md                # natural-language router
│   │   └── references/             # progressive-disclosure detail per intent
│   │       ├── create.md
│   │       ├── bump.md
│   │       ├── edit.md
│   │       ├── qa.md
│   │       ├── clean.md
│   │       ├── bootstrap.md
│   │       └── compat.md           # new Python target across many packages
│   └── gotchas/SKILL.md            # internal: preloaded by qa-checker
├── agents/                         # read-only sub-agents only
│   └── qa-checker.md
├── hooks/hooks.json                # SessionStart / CwdChanged / PreToolUse / PostToolUse / SubagentStop / Stop / PreCompact
├── monitors/monitors.json          # portage-elog + pkgcheck-watch (v2.1.105+)
├── output-styles/qa-report.md      # deterministic QA report format
├── scripts/                        # shell helpers used by hooks / agents / monitors
│   ├── detect-overlay.sh           # --summary (default) | --full
│   ├── overlay-context.sh          # cache-first context for the skill
│   ├── lib/hook-common.sh          # shared payload/target helpers
│   ├── lib/i18n.sh                 # message catalogs for user-facing hook text
│   ├── lib/portage-root.sh         # private PORTAGE_CONFIGROOT (no root)
│   ├── lib/fetchmap.py             # SRC_URI fetch map via Portage
│   ├── lib/cargo_pick.py           # Cargo.toml names / workspace member (tomllib)
│   ├── prove-build.sh              # phases up to install, nothing merged
│   ├── pretend-resolve.sh          # emerge -pv against the checkout
│   ├── egencache-checkout.sh       # md5-cache for given packages only
│   ├── refresh-crates.sh           # CRATES / Go vendor vs new lockfile
│   ├── verify-distfile.sh          # GET + hash every SRC_URI
│   ├── python-compat.sh            # PYTHON_COMPAT with brace ranges expanded
│   ├── cache-overlay.sh            # SessionStart / CwdChanged hook target
│   ├── quick-lint.sh
│   ├── manifest-reminder.sh
│   ├── manifest-stale-check.sh
│   ├── safety-rm-check.sh
│   ├── monitor-elog.sh
│   ├── monitor-pkgcheck.sh
│   ├── render-template.sh          # substitutes @@VAR@@ in templates
│   ├── gentoo-ebuild-lint          # wrappers (bin/ until 0.5.0):
│   ├── gentoo-overlay-detect       #   run as ${CLAUDE_PLUGIN_ROOT}/scripts/<name>
│   ├── gentoo-overlay-cache
│   └── plugin-data-dir.sh
├── tests/                          # bats: hooks, i18n, every helper script, evals
├── references/                     # progressive-disclosure docs
│   ├── gotchas.md                  # preloaded via skills/gotchas
│   ├── eclass-guide.md
│   ├── dependency-syntax.md
│   └── language-ecosystems.md
├── assets/
│   ├── profiles/  (bentoo.md, default.md)
│   └── templates/  (15 *.ebuild + metadata.xml + news-item.txt)
└── evals/  (evals.json, trigger-queries.json)
```

---

## Хуки

| Событие            | Matcher / фильтр                              | Скрипт                                | Назначение                                                                                    |
|--------------------|-----------------------------------------------|---------------------------------------|-----------------------------------------------------------------------------------------------|
| SessionStart       | _(нет)_                                       | `cache-overlay.sh`                    | Один раз определяет активный оверлей и кэширует сводку и поля в `${CLAUDE_PLUGIN_DATA}/overlay.json`. |
| SessionEnd         | _(нет)_                                       | `cleanup-cache.sh`                    | Удаляет кэш оверлея текущей сессии, чтобы следующая сессия определяла его заново.             |
| CwdChanged         | _(нет)_                                       | `cache-overlay.sh`                    | Обновляет кэш, когда пользователь переходит между оверлеями.                                  |
| UserPromptSubmit   | _(нет)_                                       | `session-title.sh`                    | Автоматически переименовывает сессию через `hookSpecificOutput.sessionTitle` при вызовах `/bentoo-dev:*`. |
| PreToolUse         | `Bash` + `if: Bash(rm *)`                     | `safety-rm-check.sh`                  | `ask`, прежде чем `rm`/`git rm` оставит пакет оверлея без единого ebuild (только операнды; glob раскрываются; временные каталоги и чистые git-checkout пропускаются). |
| PreToolUse         | `Bash` + `if: Bash(git rm *)`                 | `safety-rm-check.sh`                  | Та же проверка для `git rm` (отдельная запись — pipe-OR для `if:` не документирован).         |
| PostToolUse        | `Write` / `Edit` + `if: *(*.ebuild)`          | `quick-lint.sh` + `manifest-reminder.sh` | Lint EAPI, заголовка copyright и года, `eapply_user` (вызов eclass `*_src_prepare` принимается), KEYWORDS, SLOT/LICENSE (с учётом eclass), связанных пакетов; напоминание только при отсутствии записи DIST, с `cd <root> && pkgdev manifest <cat/pkg>`. |
| PostToolUseFailure | `Bash`                                        | `manifest-failure-diagnose.sh`        | Классифицирует сбои `ebuild … manifest` / `pkgdev manifest` (сеть/контрольная сумма/404/права) и предлагает следующие шаги. |
| PostToolUse        | `Bash` + `if: cp\|mv\|sed\|cat\|tee\|perl\|git mv\|pycargoebuild` | `quick-lint.sh` + `manifest-reminder.sh` | Ловит записи `.ebuild` через Bash (`sed -i`, перенаправления, места назначения копирования/перемещения) в обход `Write\|Edit`. |
| SubagentStop       | _(любое)_                                     | `manifest-stale-check.sh`             | Та же проверка, что и в Stop, для ebuild, записанных этим субагентом (ничего не делает для агентов только на чтение). |
| Stop               | _(любое)_                                     | `manifest-stale-check.sh`             | Блокирует завершение хода, пока у ebuild, записанного этим потоком, нет записи DIST для его версии или у его пакета нет `metadata.xml`. |
| StopFailure        | _(любое)_                                     | `stopfailure-log.sh`                  | Записывает завершения из-за ошибок API (rate limit, оплата, max tokens) в `stop-failures.log`. |
| PreCompact         | _(любое)_                                     | `precompact-reinject-overlay.sh`      | Повторно внедряет закэшированные сведения об оверлее, чтобы они пережили сжатие беседы.       |

Все скрипты читают канонический JSON-payload хука из stdin, выводят в stdout
JSON-структуры `hookSpecificOutput` (`permissionDecision` / `additionalContext` /
`sessionTitle` / `{decision: "block", reason}`) и завершаются с кодом 0. Если stdout
хука разбирается и проходит валидацию, исход определяет он, независимо от кода завершения.

Все хуки используют **exec-форму** (`"args": []`): Claude Code запускает скрипт
напрямую, без оболочки, поэтому нет экранирования, которое можно сломать на пути
к плагину с пробелом. `${CLAUDE_PLUGIN_ROOT}` подставляется в обеих формах, и обе
экспортируют его в запущенный процесс. Каждый хук также объявляет
`statusMessage`, чтобы индикатор ожидания показывал, что именно выполняется.

Хуки `Stop` и `SubagentStop` соблюдают защиту от зацикливания `stop_hook_active`.
Claude Code отменяет хук `Stop` после **восьми** блокировок подряд; увеличьте этот
предел через `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP`, если для сходимости действительно
нужно больше.

### Бюджет контекста: сводка об оверлее намеренно ограничена

`scripts/overlay-context.sh` — это то, что скилл `bentoo` внедряет при загрузке. Он
отдаёт **ограниченную сводку** (~1,3 КБ) из кэша сессии, записанного
`cache-overlay.sh`, и повторяет определение, только если кэш не покрывает
текущий каталог.

Дословный дамп `metadata/layout.conf` + `profiles/package.mask` в эту сводку
**не входит**. В реальном оверлее один только `package.mask` занимает ~15 КБ — около
4 тыс. токенов на каждый вызов ради того, что читают лишь намерения `clean` / `mask`.
Загружайте его явно, когда он нужен:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/overlay-context.sh" --full   # layout.conf + package.mask
bash "${CLAUDE_PLUGIN_ROOT}/scripts/detect-overlay.sh" --summary  # same summary, no cache
```

### Пакетный lint без модели

`scripts/quick-lint.sh` работает и как CLI. Агент `qa-checker` вызывает его один раз
за прогон, так что восемь механических проверок ничего не стоят:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/quick-lint.sh" --json <ebuild> [<ebuild> ...]
# -> {"results":[{"file","errors","warnings"}],"summary":{"files","errors","warnings","status"}}
```

Серьёзность определяется по PMS: отсутствие `SLOT` или `LICENSE` — **ошибка** (в EAPI 8
у SLOT нет неявного значения по умолчанию); устаревший год copyright — **предупреждение**.
`LICENSE` намеренно не требуется для `virtual/*`, `acct-user/*` и `acct-group/*`,
которые не устанавливают файлов. SLOT / LICENSE, заданные унаследованным eclass (с проходом
по его собственным `inherit`, например `kernel-build` → `kernel-install`), внутри
`if` или после `&&`, считаются заданными; вызов eclass `*_src_prepare` удовлетворяет
правилу `eapply_user`. Зависимость, привязанная к `${PV}` (`~cat/pkg-${PV}`,
`=cat/pkg-${PV}*`), у которой нет пакета-партнёра в этой версии, — это
**предупреждение**: один пакет из связанной пары обновили в одиночку. Скрипт всегда
завершается с кодом 0 — результат передаётся в выводе.

### `permissionDecision`: `ask` или `defer`

Хук PreToolUse `safety-rm-check.sh` выдаёт `permissionDecision: "ask"`, когда
команда оставила бы пакет оверлея без единого ebuild (явный `rm`, раскрытый
glob или рекурсивный `rm`, затрагивающий пакет), и ничего не выдаёт в остальных случаях.
Он никогда не запрещает: намеренное удаление пакета допустимо. Удаление одной старой
версии рядом с более новой, временные каталоги и каталоги сборки, а также чистый
git-checkout оверлея проходят молча. `defer` предназначен для headless-режима (флаг `-p`,
v2.1.89+) и **не подходит** для интерактивных запросов «подтвердите, пожалуйста».

### Усиление защиты `rm` (fail-open хук + правило разрешений)

`safety-rm-check.sh` — это **страховочное ограждение по мере сил, а не граница безопасности**:
фильтр `if: "Bash(rm *)"` работает по принципу fail-open, а скрипт разбивает команду на токены
по пробелам, так что кавычки, `$()` и цепочки `&&` могут его обойти. Для жёсткой
блокировки дополните его правилом разрешений `deny`/`ask` в настройках, например:

```json
{ "permissions": { "ask": ["Bash(rm *.ebuild)", "Bash(rm -r *)"] } }
```

Хук по-прежнему переводит glob, который он не может раскрыть (переменные, кавычки), в
запрос `ask` в качестве последнего рубежа.

### Оговорка о контрольных точках

Здесь складываются два ограничения, и вместе они означают, что **ничего из созданного
этим плагином нельзя восстановить через `/rewind`**:

1. Контрольные точки **не отслеживают** файлы, изменённые командами Bash (`rm`, `mv`,
   `cp`, `sed`), — только `Write`/`Edit`/`NotebookEdit`. `Manifest`, пересозданный
   через `ebuild … manifest`, или `.ebuild`, скопированный через `cp`, не откатываются.
2. Контрольные точки **не восстанавливают и правки субагентов**. Согласно
   [документации по контрольным точкам](https://code.claude.com/docs/en/checkpointing), правки
   восстанавливаются только у форкнутого скилла, работающего на переднем плане; для любого другого
   субагента *«перемотка не восстанавливает правки. Откатывайте их с помощью git»*.

Начиная с 0.5.0 записи выполняются inline, поэтому `Write`/`Edit` ebuild попадает
в контрольную точку — но бо́льшая часть изменений оверлея по-прежнему идёт через Bash (`cp` при
bump, `pkgdev manifest`, `pycargoebuild`, `egencache`), а это не отслеживается. Поэтому
`/rewind` — не страховка для работы с оверлеем. **Используйте git.** Именно поэтому
плагин поставляет детерминированные хуки проверки устаревшего Manifest и защиты rm вместо того,
чтобы полагаться на контрольные точки.

### Регулярный `pkgcheck` (по явному включению)

Путь для pkgcheck один: **монитор `pkgcheck-watch`**, запускаемый при
вызове скилла `bentoo`. По умолчанию он **выключен** — каждое сканирование стоит ~8–10 с
CPU. Включите его параметром userConfig `pkgcheck_watch` (или
`BENTOO_DEV_PKGCHECK_WATCH=1`). Команды мониторов не могут получать
`${user_config.*}`, поэтому скрипт читает значение из окружения или из
`pluginConfigs` в вашем `settings.json` Claude Code.

Когда монитор включён, он пересканирует оверлей только при изменении его состояния в git, уведомляет о
**новых** находках уровня ERROR и дописывает каждый результат в
`${CLAUDE_PLUGIN_DATA}/pkgcheck.log`. Он **никогда не сканирует доступный для записи checkout
на месте**: `pkgcheck scan` перезаписывает `metadata/md5-cache` в сканируемом дереве (однажды
он испортил 40 файлов в checkout, из которого другая сессия делала коммит), поэтому
доступный для записи оверлей зеркалируется в `${CLAUDE_PLUGIN_DATA}/pkgcheck-mirror`
(rsync, без `.git`), и сканируется зеркало.

Монитор — штатный механизм для этого.
[Документация по запланированным задачам](https://code.claude.com/docs/en/scheduled-tasks) говорит
прямо: монитор *«полностью избавляет от опроса и часто экономнее по токенам
и отзывчивее, чем повторный запуск промпта по интервалу»*.

Интервал настраивается через `BENTOO_DEV_PKGCHECK_INTERVAL` (в секундах, по умолчанию 300).

Если нужно расписание, переживающее сессию, учтите, что облачные
[Routines](https://code.claude.com/docs/en/routines) для этого **не подходят**: они
работают в свежем клоне без доступа к вашему локальному оверлею. Используйте
**запланированную задачу Desktop** или `/loop` — оба работают на вашей машине.

---

## Вспомогательные скрипты

Пять скриптов в `scripts/` выполняют проверки, которые сессии раньше раз за разом
импровизировали вручную. Все они на bash, **не требуют root**, выводят `--help` и покрыты
тестами bats. Их вызывают процедуры; можете вызывать и вы.

| Скрипт | Что доказывает | Чем завершается |
|---|---|---|
| `prove-build.sh <ebuild> [--until=unpack\|prepare\|configure\|compile\|install] [--path DIR] [--use FLAGS]` | Фазы выполняются без привилегий против checkout. Приватный `PORTAGE_CONFIGROOT` (символьная ссылка на `/etc/portage`, настоящие `make.conf`/`repos.conf`/`bashrc`), `FEATURES=-userpriv -usersandbox … unprivileged`, приватный `PORTAGE_TMPDIR`; дополнительный PATH через приватный `bashrc` | `VERDICT: PASS — STOPPED AT <phase> — not merged` / `VERDICT: FAIL in <phase>` |
| `pretend-resolve.sh [--overlay DIR] [--target python3_NN] <atom>…` | `emerge -pv` разрешает зависимости, когда оверлей указывает на checkout; `--target` запрашивает цель Python для каждого атома и помечает атомы, в `PYTHON_COMPAT` которых её нет | `RESOLVES` (0) / `NEEDS CHANGES` (2) / `UNSATISFIABLE` (1) |
| `egencache-checkout.sh [--revert] <overlay> <cat/pkg>…` | md5-cache пересоздан ровно для этих пакетов в checkout; побочные перезаписи перечисляются и, с `--revert`, восстанавливаются | код 0 или 3, если остались изменения вне области |
| `refresh-crates.sh [--apply] <ebuild>` | `CRATES`/`GIT_CRATES` соответствуют новому `Cargo.lock` (`--apply`: `pycargoebuild -i` на распакованных исходниках); tarball Go vendor/deps соответствует `go.mod`/`go.sum` | `UP TO DATE` (0) / `STALE` (3) |
| `verify-distfile.sh <ebuild\|Manifest> [file]` | Каждый `SRC_URI` отдаёт байты из Manifest: GET (никогда HEAD), размер, BLAKE2B, SHA512; 404 и геоперенаправления называются явно, предлагаются запасные URI | `VERDICT: PASS` (0) / `FAIL` (1) |

Они пишут только в приватные временные каталоги (а два скачивающих — ещё и в
distdir), никогда ничего не устанавливают (merge) и никогда не трогают `/etc/portage`.

---

## Критические подводные камни (справочник)

21 обязательное к знанию правило собрано в `references/gotchas.md` и доступно
субагенту `qa-checker` через скилл `bentoo-dev:gotchas` (подгружается заранее через frontmatter
`skills:`, с `user-invocable: false`):

1. `eapply_user` обязателен в переопределённом `src_prepare`
2. `|| die` после shell-команд, которые могут завершиться ошибкой
3. Пустые KEYWORDS для live-ebuild `9999`
4. `S=` должен совпадать с распакованным каталогом
5. Переименование в SRC_URI через `->` для неинформативных tarball
6. `QA_PREBUILT` + `RESTRICT` для бинарных пакетов
7. Copyright в строке 1, `EAPI=` — первая строка, не являющаяся комментарием
8. `thin-manifests` содержит только записи DIST
9. `default` в `src_prepare` применяет `PATCHES` + `eapply_user`
10. `MY_P` / `MY_PN` при расхождении с именованием upstream
11. `<stabilize-allarches/>` ищется через grep, а не разбирается парсером — никогда не пишите этот токен буквально в `metadata.xml`, даже в комментарии
12. Bump пересоздаёт `CRATES` / tarball Go vendor по новому lockfile
13. `<eclass>_src_prepare` уже вызывает `eapply_user` — замена его на `default` и есть ошибка
14. `pkgcheck scan` пишет md5-cache в доступный для записи checkout
15. `egencache` нужен `--repositories-configuration`, указывающий на checkout
16. `pkgdev manifest` всегда получает явную цель
17. Непривилегированные сборки игнорируют PATH вызывающего (используйте `$PORTAGE_CONFIGROOT/etc/portage/bashrc`); gpkg, собранный не от root, записывает uid 1000
18. Проверка до глубины compile никогда не доходит до `src_install`
19. Пакеты, привязанные друг к другу через `${PV}`, обновляются вместе
20. Новая цель Python требует её поддержки всеми зависимостями
21. Distfile доказывается через GET + хеш, никогда через HEAD

### Учёт в оверлее, который соблюдают процедуры

Два правила, которые не относятся к синтаксису ebuild, но незаметно портят оверлей; они встроены в
процедуры `bump` и `clean`:

- **`pkgdev manifest` всегда получает явную цель.** Без цели он
  перезаписывает Manifest всего оверлея.
- **`metadata/md5-cache` пересоздаётся для пакета после bump**, если
  оверлей его хранит, — иначе запись предыдущей версии остаётся осиротевшей, и
  мусор растёт с каждым bump. `egencache-checkout.sh --revert <overlay>
  <cat/pkg>` передаёт egencache конфигурацию репозиториев, в которой `location` — это checkout
  (`portageq repos_config /` сам по себе называет зарегистрированный путь), и приватный
  `--config-root`, а затем откатывает то, что он перезаписал вне пакета.

---

## CI / headless-использование

Плагин полностью совместим с неинтерактивным режимом `claude -p`. Все хуки
читают JSON-payload из stdin и корректно деградируют при ручном вызове.

```bash
# Run QA on every modified ebuild in a PR:
claude -p "/bentoo-dev:bentoo run QA on $(git diff --name-only origin/main | grep '\.ebuild$' | xargs)" \
  --plugin-dir ./bentoo-dev \
  --permission-mode dontAsk \
  --allowedTools "Read Bash Glob Grep Agent" \
  --output-format json | jq -r '.result'

# Validate plugin manifest + components on every PR:
claude plugin validate ./bentoo-dev
```

> **Примечание о `--bare`**: этот флаг (Claude Code v2.1.81+) полностью пропускает
> загрузку плагинов (вместе с хуками, скиллами, MCP, CLAUDE.md). Поэтому он
> несовместим с `--plugin-dir` для вызова команд `/bentoo-dev:*`. Для
> закрытого CI используйте `--permission-mode dontAsk` вместе с явным
> белым списком `--allowedTools`, как показано выше. Аутентификация должна идти через
> `ANTHROPIC_API_KEY`.

### Релизы

Отправьте тег `vX.Y.Z`, чтобы запустить `.github/workflows/release.yml`: он проверяет
плагин и выполняет `claude plugin tag .` (v2.1.118+) для публикации в
marketplace.

---

## Участие в разработке

1. Добавляйте новые профили оверлеев в `assets/profiles/<name>.md`.
2. Добавляйте новые шаблоны в `assets/templates/`.
3. Обновляйте `evals/evals.json` и `evals/trigger-queries.json` при добавлении нового скилла или изменении триггеров.
4. Повышайте `version` в `.claude-plugin/plugin.json` (и в `.claude-plugin/marketplace.json`) и обновляйте `CHANGELOG.md`.
5. Запускайте локальные проверки: `bats tests/`, `shellcheck scripts/*.sh scripts/lib/*.sh scripts/gentoo-*`, `claude plugin validate .`.
6. Новое сообщение, которое читает **человек** (запрос разрешения, а не контекст хука), получает ID в **каждом** каталоге в `scripts/lib/i18n.sh`; иначе `bats tests/i18n.bats` завершится с ошибкой. Изменяя `README.md`, обновите переводы (`README.<lang>.md`) или укажите в PR, что они отстают.

---

## Лицензия

MIT — см. `LICENSE`.
