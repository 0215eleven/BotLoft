<div align="center">

<img src="../assets/logo.png" alt="BotLoft" width="108" />

# BotLoft

### **Соберите всех своих персональных агентов и пользуйтесь ими в одном клиенте — как в Grok Bot**

**Приложение для macOS и Windows, которое собирает ваших ботов Meta Muse, Grok Bot, Hark и Dot в одном окне; каждый бот работает под своим изолированным аккаунтом.**

[![Release](https://img.shields.io/github/v/release/0215eleven/BotLoft?style=flat-square&label=%D0%92%D0%B5%D1%80%D1%81%D0%B8%D1%8F&color=2563eb)](https://github.com/0215eleven/BotLoft/releases/latest)
[![CI](https://img.shields.io/github/actions/workflow/status/0215eleven/BotLoft/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/0215eleven/BotLoft/actions/workflows/ci.yml)
[![Platform](https://img.shields.io/badge/%D0%9F%D0%BB%D0%B0%D1%82%D1%84%D0%BE%D1%80%D0%BC%D0%B0-macOS_%7C_Windows-6e56cf?style=flat-square)](#-быстрый-старт)
[![Electron](https://img.shields.io/badge/Electron-45-47848f?style=flat-square&logo=electron&logoColor=white)](https://www.electronjs.org/)
[![MIT License](https://img.shields.io/badge/%D0%9B%D0%B8%D1%86%D0%B5%D0%BD%D0%B7%D0%B8%D1%8F-MIT-38bdf8?style=flat-square)](../../LICENSE)

**[⬇️ Скачать для macOS](https://github.com/0215eleven/BotLoft/releases/latest) · [⬇️ Скачать для Windows](https://github.com/0215eleven/BotLoft/releases/latest) · [📦 Все версии](https://github.com/0215eleven/BotLoft/releases) · [🐛 Сообщить о проблеме](https://github.com/0215eleven/BotLoft/issues)**

[Быстрый старт](#-быстрый-старт) · [Платформы](#-поддерживаемые-платформы) · [Возможности](#-возможности) · [Разработка](#-разработка) · [Выпуск версий](#-выпуск-версий) · [Протоколы](#-документация-по-протоколам) · [Вопросы и ответы](#-вопросы-и-ответы)

<sub>[English](../../README.md) · [简体中文](README_zh.md) · [繁體中文](README_zh-TW.md) · [日本語](README_ja.md) · [한국어](README_ko.md) · [Español](README_es.md) · [Français](README_fr.md) · [Deutsch](README_de.md) · [Português (Brasil)](README_pt-BR.md) · **Русский** · [Italiano](README_it.md) · [Tiếng Việt](README_vi.md) · [Türkçe](README_tr.md) · [العربية](README_ar.md) · [Bahasa Indonesia](README_id.md) · [हिन्दी](README_hi.md)</sub>

</div>

---

> [!NOTE]
> BotLoft — независимый клиент, не связанный с Meta, xAI, Hark или OpenAI. Вы входите под своими аккаунтами, а учётные данные хранятся только на вашем компьютере.

<div align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/botloft-dark.webp">
  <img src="../assets/botloft-light.webp" alt="BotLoft: боты Muse, Dot, Hark и Grok Bot, сгруппированные на боковой панели, переписка и панель сведений о боте (демонстрационные данные)" width="100%">
</picture>
<sub>Снимок экрана с вымышленными демонстрационными данными.</sub>
</div>

<br />

<table>
<tr>
<td width="33%" valign="top">

### 🧩 Все агенты в одном окне
Боты Muse, Grok Bot, Hark и Dot рядом друг с другом, сгруппированы на боковой панели; у каждого свой чат, панель сведений и настройки.

</td>
<td width="33%" valign="top">

### 🔐 Изолированные аккаунты
Каждый аккаунт работает в своём разделе сессии или в зашифрованной ячейке учётных данных, поэтому несколько аккаунтов одной платформы никогда не смешиваются.

</td>
<td width="33%" valign="top">

### ✅ Надёжная доставка
У сообщений есть статусы *отправка*, *доставлено · отвечает*, *нет ответа* и *ошибка*. Сообщение, которое платформа уже приняла, никогда не считается неотправленным, поэтому повторная попытка не отправит его дважды.

</td>
</tr>
</table>

---

## ⚡ Быстрый старт

Скачайте файл для своей системы из [последней версии](https://github.com/0215eleven/BotLoft/releases/latest):

| Система | Файл |
| :--- | :--- |
| macOS, Apple Silicon | `BotLoft-<версия>-arm64.dmg` |
| macOS, Intel | `BotLoft-<версия>-x64.dmg` |
| Windows 10/11 (x64) | `BotLoft-Setup-<версия>-x64.exe` |

> [!TIP]
> **Сборки для macOS подписаны и нотаризованы сертификатом Apple Developer ID.** Просто перетащите `BotLoft.app` в `Applications` и откройте приложение.

Затем нажмите **+** на боковой панели, выберите платформу и войдите. У каждого бота свой аккаунт.

**Обновления**: в Windows BotLoft скачивает новые версии в фоне и устанавливает их одним щелчком. В macOS он сообщает о выходе новой версии и открывает страницу загрузки.

## 🤖 Поддерживаемые платформы

| Платформа | Протокол и транспорт | Возможности |
| :--- | :--- | :--- |
| **Meta Muse** (`muse.ai`) | Изолированный раздел Electron + нативный шлюз WebSocket | Несколько аккаунтов, пакетный импорт с кодами из почты, HTTP/SOCKS5-прокси для каждого аккаунта, облачный компьютер, цели, пиры, файлы рабочего пространства, одобрение коннекторов и диагностика |
| **Grok Bot** (`grok.com`) | Connect-RPC / Protobuf через шлюз Sand (`*.sand.x.ai`) | Несколько аккаунтов, облачное рабочее пространство Sand, потоковый вывод, история вызовов инструментов, сессии, запланированные задачи, память и навыки |
| **Hark** (`hark.com`) | WebSocket RPC + мультимодальный REST | Вход через браузер (Google или почта), потоковый вывод с фоновой синхронизацией ответов, вложения файлов и изображений, карточки документов, запланированные задачи, память и коннекторы |
| **Dot** (`chatgpt.com/dots`) | REST OpenAI Orbit/TBO + события от сервера (SSE) | Вход через OAuth в браузере или импорт Access/Refresh Token, зашифрованное хранение токенов, потоковый вывод, загрузка файлов, навыки, автоматизации, коннекторы и прокси для каждого аккаунта |
| **Hermes** (`NousResearch/hermes-agent`) | Open-Source Gateway REST + Native Session SSE | Автопоиск локального `~/.hermes`, удалённое подключение (Keychain), SSE-стриминг и инструменты, подтверждение команд, сессии, Cron, Skills и Toolsets |

## ✨ Возможности

- **Много аккаунтов без путаницы**: каждый аккаунт работает в своём разделе Electron `persist:` или в зашифрованной ячейке учётных данных, так что можно одновременно пользоваться несколькими аккаунтами одной платформы.
- **Консоль управления**: полноэкранный режим с общей сводкой, фильтром и поиском ботов, пакетной проверкой подключения, а также аккаунтами, токенами и прокси для каждой платформы.
- **Полноценный чат с агентами**: потоковый вывод с ходом рассуждений и карточками инструментов, восстановление долгих фоновых задач, таблицы Markdown, подсветка кода, предпросмотр документов и скачивание вложений.
- **Панель сведений о боте**: правая панель показывает сессии, запланированные задачи, память, навыки, файлы и участников бота — в зависимости от платформы.
- **Живые аватары**: у каждого бота есть анимированный персонаж `GrokBotMark`, который следит за курсором и реагирует во время работы; можно выбрать форму и цвет или загрузить фото.
- **Безопасность по умолчанию**: токены и пароли прокси шифруются через `safeStorage` в Electron (Связка ключей в macOS) и сохраняются с правами `0600`. Никаких секретов в коде и никакой телеметрии.
- **Интерфейс на английском и китайском**, светлая и тёмная темы.

## 🧰 Разработка

```bash
npm ci
npm run dev          # Electron + Vite с горячей перезагрузкой
```

| Команда | Описание |
| :--- | :--- |
| `npm run dev` | Запускает главный процесс Electron, preload и интерфейс на React с горячей перезагрузкой |
| `npm run dev:web` | Запускает только интерфейс в браузере (без Electron и без аккаунтов) |
| `npm run typecheck` | Проверяет типы для Node и веба |
| `npm test` | Модульные тесты (Vitest) |
| `npm run build` | Проверяет типы и собирает продакшен-сборку в `out/` |
| `npm run dist:mac` / `npm run dist:win` | Упаковывает macOS `dmg` + `zip` (arm64 + x64) / установщик Windows NSIS в `release/` |
| `npm run dist:dir` | Неупакованное приложение macOS arm64 для быстрой проверки |

Снимок экрана для README создаётся на вымышленных данных: `npx -y -p playwright@1.64 node scripts/screenshot/capture.mjs [--dark]`.

## 🚀 Выпуск версий

При каждом push CI ([`ci.yml`](../../.github/workflows/ci.yml)) проверяет типы, запускает тесты, собирает и упаковывает приложение в macOS и Windows.

1. Повысьте `version` в `package.json` и слейте изменения в `main`.
2. Отправьте тег `vX.Y.Z`, совпадающий с версией.
3. [`release.yml`](../../.github/workflows/release.yml) создаёт черновик релиза, собирает macOS (arm64 + x64 `dmg`/`zip`, `latest-mac.yml`) и Windows (NSIS `exe`, `latest.yml`), загружает всё и публикует релиз, когда все файлы на месте.

По умолчанию сборки не подписываются. Подпись и нотаризация включаются, если заданы секреты репозитория: `CSC_LINK`, `CSC_KEY_PASSWORD`, `APPLE_ID`, `APPLE_APP_SPECIFIC_PASSWORD`, `APPLE_TEAM_ID` (macOS) или `WIN_CSC_LINK`, `WIN_CSC_KEY_PASSWORD` (Windows).

## 📁 Структура проекта

```text
src/
  adapters/        Адаптеры платформ (Meta Muse, Grok Bot, Hark, Dot) и общий интерфейс PlatformAdapter
  main/            Главный процесс Electron
    muse/          Сессии Muse в разделах, пакетный вход и прокси для каждого аккаунта
    muse-native/   Клиент нативного шлюза WebSocket для облачного компьютера и рабочего пространства Muse
    grok/          Аутентификация Sand, клиент Connect-RPC и обработчики IPC для Grok Bot
    hark/          Клиент WebSocket/REST, загрузка вложений и обработчики IPC для Hark
    dot/           Клиент OpenAI Dot (Orbit/TBO), зашифрованное хранилище токенов, потоковый SSE и IPC
  preload/         Типизированный API contextBridge, доступный как window.electron
  shared/          Контракты каналов IPC и типы, общие для главного процесса и интерфейса
  renderer/        Настольный интерфейс на React + Tailwind + Zustand
    components/    Боковая панель, чат, панель сведений, панели платформ, консоль управления, GrokBotMark
    store/         Состояние ботов, сведение потоковых сообщений и сохранение данных
scripts/screenshot/  Снимок экрана для README на вымышленных данных
```

## 📚 Документация по протоколам

Протоколы и заметки по API каждой платформы лежат в [`docs/`](../README.md):

- **OpenAI Dot** (`chatgpt.com/dots`): [`docs/dot/protocol.md`](../dot/protocol.md): OAuth PKCE и аутентификация веб-сессии, профили Orbit, SSE и REST для комнат, WebSocket JSON-RPC 2.0, Pages, библиотека и перенос памяти
- **Meta Muse** (`muse.ai`): [`docs/museai/protocol.md`](../museai/protocol.md): рукопожатие WebSocket `Noise_XX_25519_ChaChaPoly_SHA256` и более 65 методов JSON-RPC
- **xAI Grok Bot** (`grok.com`): [`docs/grokbot-protocol/protocol.md`](../grokbot-protocol/protocol.md): одиночные и потоковые вызовы Connect-RPC поверх HTTP/2, аутентификация Sand, навыки, память, автоматизации и облачная песочница
- **Hark** (`hark.com`): [`docs/hark/protocol.md`](../hark/protocol.md): эндпоинты REST и потоковый NDJSON, коннекторы, запланированные задачи, дерево файлов ВМ и сессии компьютера

## ❓ Вопросы и ответы

<details>
<summary><b>Сообщение долго висит в статусе «доставлено · отвечает». Повторная попытка отправит его дважды?</b></summary>

Нет. Если платформа приняла сообщение, BotLoft никогда не покажет его как неотправленное. Если ответа нет, появится статус *нет ответа* и кнопка **Отправить ещё раз**, по которой явно понятно, что будет отправлена вторая копия.

</details>

<details>
<summary><b>Можно ли для каждого аккаунта задать свой прокси?</b></summary>

Да, для аккаунтов Muse и Dot (HTTP или SOCKS5). Если прокси применить не удаётся, BotLoft блокирует трафик этого аккаунта, а не переходит на прямое подключение.

</details>

## 📄 Лицензия

Распространяется по [лицензии MIT](../../LICENSE).

---

## 📈 Star History

<div align="center">
  <a href="https://star-history.com/#0215eleven/BotLoft&Date">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=0215eleven/BotLoft&type=Date&theme=dark" />
      <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=0215eleven/BotLoft&type=Date" width="100%" />
    </picture>
  </a>
</div>
