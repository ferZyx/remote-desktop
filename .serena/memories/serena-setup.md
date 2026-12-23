---
name: serena-setup
description: "Serena в remote-desktop: общий лаунчер, порты 9149/9151, имена MCP-серверов, clangd для Objective-C"
metadata:
  type: reference
---
# Serena

Лаунчер `.claude/mcp/start-shared-serena.sh` — копия общего лаунчера других проектов, свои только порты. Один процесс Serena на порт, без сессий останавливается через 30 минут. Логи — `/tmp/shared-serena/<hash>/`.

| Клиент | Имя MCP-сервера | Порт | Конфиг (не в git) |
|---|---|---|---|
| Claude Code | `remote-desktop-serena-mcp` | 9151 | `.mcp.json` |
| Codex | `remote_desktop_serena_mcp` | 9149 | `.codex/config.toml` |

Язык в `.serena/project.yml` — `cpp` (clangd). Работу Serena с Objective-C (`.m`) ещё не проверяли: пустой `find_symbol` перепроверять через `rg`. С форком RustDesk добавить `rust`; rust-analyzer на старте фактически собирает проект, поэтому первый запуск — с разрешения пользователя.
