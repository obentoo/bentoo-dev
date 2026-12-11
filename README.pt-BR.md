# bentoo-dev

[English](README.md) · **Português (Brasil)** · [Español](README.es.md) · [Русский](README.ru.md) · [简体中文](README.zh-CN.md)

> Tradução do [`README.md`](README.md) em inglês, que é a referência: se os dois divergirem, vale o inglês.

Um plugin do Claude Code para desenvolver e manter **ebuilds e overlays do Gentoo**. Fornece skills, subagentes, hooks, monitores e material de referência especializados para todo o ciclo de vida de um ebuild — criar, editar, fazer bump, limpar, validar o QA.

> **Status:** v0.5.0 — escritas rodam inline, hooks refeitos com base em 234 sessões reais (muito menos lembretes falsos, erros de lint e prompts de rm), cinco scripts auxiliares sem root, uma intenção `compat` para novos alvos Python (veja `CHANGELOG.md`).
> **Versão-alvo da especificação:** Claude Code v2.1.259+ (funciona em versões posteriores).

> **Independente de overlay.** Embora seja mantido pelo projeto Bentoo, este plugin
> atende **qualquer** overlay ativo do Gentoo. As convenções vêm do
> `metadata/layout.conf` do overlay detectado (`masters`, `thin-manifests`,
> `manifest-hashes`), não do nome dele. Exemplos que citam o overlay bentoo
> são apenas ilustrativos.

### Versões mínimas do Claude Code

| Recurso usado pelo plugin                                   | Versão mínima   |
|-------------------------------------------------------------|:---------------:|
| Flag `--bare` (incompatível com os comandos `/bentoo-dev:*`) | v2.1.81         |
| Hooks `SessionStart` / `CwdChanged`                         | v2.1.83         |
| Formato JSON `PreToolUse` `permissionDecision: "ask"`       | v2.1.83         |
| `permissionDecision: "defer"` (somente headless `-p`)       | v2.1.89         |
| `hookSpecificOutput.sessionTitle` (UserPromptSubmit)        | v2.1.94         |
| Monitores em segundo plano `monitors/monitors.json`         | v2.1.105        |
| `claude plugin tag` (publicação de releases)                | v2.1.118        |
| Hooks em formato exec (`"args": []`)                        | v2.1.139        |
| Campo `displayName` do manifesto                            | v2.1.143        |
| `additionalContext` a partir de `Stop`/`SubagentStop`       | v2.1.163        |
| Condições `if:` com escopo correto no comando correspondido | v2.1.259        |
| Versão-alvo geral da especificação                           | **v2.1.259+**   |

Cada linha acima foi conferida no
[CHANGELOG upstream](https://github.com/anthropics/claude-code/blob/main/CHANGELOG.md),
exceto duas que não têm entrada no changelog e foram mantidas sem verificação:
`displayName` (v2.1.143) e a introdução de
`permissionDecision: "ask"` (v2.1.83 — uma entrada posterior, na v2.1.101, se refere a ele
como já existente, então o recurso é real; só a versão que o introduziu não está
confirmada). `statusMessage` também não tem entrada no changelog e, por isso,
aparece sem versão alguma, em vez de uma versão chutada.

O alvo geral é a entrada mais alta, não uma menor: o plugin usa todos os
recursos listados. A v2.1.259, em particular, corrigiu *"condições `if` de hooks como
`Bash(cat *)` disparando em comandos Bash não relacionados"* — este plugin encaminha dezesseis
hooks por `if: Bash(cp *)` / `(mv *)` / `(sed *)` / `(cat *)` / `(tee *)` /
`(perl *)` / `(git mv *)` / `(pycargoebuild *)`, então, em versões anteriores, eles
disparam em comandos não relacionados. Os scripts saem com 0 quando o comando não gravou nenhum
`.ebuild`, então o comportamento é correto de qualquer forma; só os processos disparados à toa mudam.

---

## Recursos

- **Ponto de entrada único em linguagem natural** — `/bentoo-dev:bentoo "<instruction>"`.
  A skill recebe um pedido em formato livre, classifica a intenção
  (`create` / `bump` / `edit` / `qa` / `clean` / `bootstrap` / `compat`), pergunta ao usuário quando há ambiguidade,
  carrega o procedimento correspondente (`skills/bentoo/references/<intent>.md`) e
  o executa **na thread principal**. Exemplos:
  - `/bentoo-dev:bentoo "create dev-libs/foo 1.2.3 from <upstream>"`
  - `/bentoo-dev:bentoo "bump app-misc/bar to 2.1"`
  - `/bentoo-dev:bentoo "add USE flag wayland to games-util/baz"`
  - `/bentoo-dev:bentoo "run QA on the whole overlay"` → subagente `qa-checker`
  - `/bentoo-dev:bentoo "clean the whole overlay"`
  - `/bentoo-dev:bentoo "bootstrap a new overlay at ~/myoverlay"`
  - `/bentoo-dev:bentoo "add python3_15 to every dev-python package"` → `compat`

  O acionamento automático por correspondência com a descrição continua funcionando — *"bump mesa to 26.0.5"*
  ou *"package XYZ from .deb"* invoca a skill automaticamente, sem digitar `/bentoo-dev:bentoo`.
- **Escritas inline, subagentes só para leitura.** Um subagente escritor precisa primeiro
  reaprender tudo o que a thread principal já sabe; medido, isso custou mais
  tokens e mais tempo do que fazer a escrita inline, e um `effort` acima do
  padrão da sessão não trouxe ganho nenhum. O único subagente do plugin é o `qa-checker`
  (somente leitura, pré-carrega os gotchas via `skills:`); a skill também distribui
  consultas independentes de somente leitura para subagentes em paralelo. Nenhum componente define `effort`.
- **Hooks determinísticos** cobrindo 11 eventos do ciclo de vida — veja a tabela completa em [Hooks](#hooks). Os essenciais:
  - `SessionStart` / `CwdChanged` (detecção automática do overlay, em cache como um resumo de tamanho limitado).
  - `PreToolUse` Bash (proteção do rm: `ask` só quando um pacote ficaria sem nenhum ebuild).
  - `PostToolUse` Write|Edit (lint, lembrete do Manifest — um Edit só conta quando mexe no `SRC_URI` ou em uma variável que ele expande).
  - `PostToolUse` Bash `if: cp|mv|sed|cat|tee|perl|git mv|pycargoebuild` (captura gravações de `.ebuild` feitas via Bash que contornam Write|Edit; só conta o que o comando de fato **gravou** — `sed -n`, `grep` e a origem de um `cp` são leituras; `FileChanged` não é usado de propósito — ele casa nomes de arquivo literais, não globs).
  - `Stop` / `SubagentStop` (barreira de Manifest + `metadata.xml` sobre os ebuilds que **esta thread** gravou — nunca worktrees ou rascunhos de outras sessões).
  - `PreCompact` (reinjeta a identidade do overlay para que ela sobreviva à compactação) e
    `StopFailure` (registra encerramentos por erro de API em `${CLAUDE_PLUGIN_DATA}/stop-failures.log`).
- **Scripts auxiliares que não precisam de root** — `prove-build.sh` (roda as fases até `install` em uma raiz de configuração privada; `VERDICT: PASS — STOPPED AT <phase> — not merged`), `pretend-resolve.sh` (`emerge -pv` contra o checkout), `egencache-checkout.sh` (md5-cache só dos pacotes indicados, com reescritas colaterais revertidas), `refresh-crates.sh` (CRATES / tarball de vendor Go contra o novo lockfile, `pycargoebuild` com `--apply`), `verify-distfile.sh` (GET + tamanho + hashes de cada `SRC_URI`, nunca HEAD). Veja [Scripts auxiliares](#scripts-auxiliares).
- **Monitores em segundo plano** (v2.1.105) para o ELOG do portage e, opcionalmente, os achados do `pkgcheck`, restritos às invocações de skill relevantes.
- **Estilo de saída** `qa-report` para relatórios de QA determinísticos e fáceis de processar.
- **Prompts de permissão localizados** — o prompt `ask` do hook de proteção do rm segue o seu locale (`LANGUAGE`, `LC_ALL`, `LC_MESSAGES`, `LANG`, como no gettext) em espanhol, português do Brasil, russo e chinês simplificado, com inglês como fallback. Tudo o que o Claude lê — skills, agentes, referências, contexto de hooks, motivos de `deny` e `block` — continua em inglês de propósito: um prompt traduzido piora o modelo e não ajuda nenhum usuário. Veja `scripts/lib/i18n.sh`.
- **Gatilhos em inglês** consolidados na `description` e no `when_to_use` da skill `bentoo`, para alta fidelidade de acionamento automático nas sete operações. Desde a 0.3.0, a skill não é mais acionada automaticamente por uma instrução escrita em outro idioma; chame-a explicitamente com `/bentoo-dev:bentoo "…"`.
- **15 templates de ebuild** em `assets/templates/` (incl. `source-pypi`, `virtual`, `acct-user`, `acct-group`) + `metadata.xml` + um `news-item.txt` GLEP 42; substituição canônica de placeholders via `render-template.sh --env`, com `@@EAPI@@` parametrizado (gera 8 por padrão; `EAPI=9` opcional) e `@@KEYWORDS@@`.
- **Perfis por overlay** em `assets/profiles/` — atualmente `bentoo` e `default`.
- **Referências modulares** em `references/` — `gotchas.md` pré-carregado como skill; as demais carregadas sob demanda.

---

## Instalação

### Local (desenvolvimento / uso pessoal)

Clone o repositório em um local de trabalho e carregue o plugin via `--plugin-dir`:

```bash
git clone <this-repo> ~/.claude/plugins/bentoo-dev
claude --plugin-dir ~/.claude/plugins/bentoo-dev
```

### Marketplace

Instale pelo marketplace que este repositório contém (um passo no Claude Code 2.1.275+):

```bash
/plugin install bentoo-dev --marketplace obentoo/bentoo-dev
```

Em versões anteriores, adicione o marketplace antes:

```bash
/plugin marketplace add obentoo/bentoo-dev
/plugin install bentoo-dev@bentoo-dev
```

### Configurar os valores do usuário

Defina sua identidade Gentoo uma vez via `userConfig` (o Claude Code pergunta durante a instalação) ou editando a configuração do plugin:

| Chave                     | Finalidade                                           | Padrão                   |
|---------------------------|------------------------------------------------------|--------------------------|
| `maintainer_email`        | `<email>` em `metadata.xml`                          | _(vazio)_                |
| `maintainer_name`         | `<name>` em `metadata.xml` (opcional, GLEP 68)       | _(vazio)_                |
| `maintainer_type`         | Atributo `type=` (`person` / `project` / `nobody`)   | `person`                 |
| `default_keywords`        | KEYWORDS para novos ebuilds                          | `~amd64`                 |
| `preferred_overlay_path`  | Caminho padrão opcional do overlay (detectado automaticamente se vazio) | _(não definido)_ |
| `pkgcheck_watch`          | Roda o monitor `pkgcheck-watch` em segundo plano     | `false`                  |

Os valores de mantenedor vêm **vazios**. Sem e-mail, o procedimento `create`
pergunta a você (ou usa o perfil do overlay), e o `render-template.sh` grava
`<!-- maintainer-needed -->` em vez de inventar um bloco `<maintainer>`.

Esses valores ficam disponíveis para scripts e subagentes como variáveis de ambiente `CLAUDE_PLUGIN_OPTION_*` (o prefixo atual da especificação, conforme a referência `env-vars` do Claude Code v2.1.x).

---

## Estrutura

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

## Hooks

| Evento             | Matcher / Filtro                              | Script                                | Finalidade                                                                                    |
|--------------------|-----------------------------------------------|---------------------------------------|-----------------------------------------------------------------------------------------------|
| SessionStart       | _(nenhum)_                                    | `cache-overlay.sh`                    | Detecta o overlay ativo uma vez e guarda em cache o resumo + campos como `${CLAUDE_PLUGIN_DATA}/overlay.json`. |
| SessionEnd         | _(nenhum)_                                    | `cleanup-cache.sh`                    | Descarta o cache do overlay da sessão para que a próxima sessão detecte tudo do zero.         |
| CwdChanged         | _(nenhum)_                                    | `cache-overlay.sh`                    | Atualiza o cache quando o usuário navega entre overlays.                                      |
| UserPromptSubmit   | _(nenhum)_                                    | `session-title.sh`                    | Renomeia a sessão automaticamente via `hookSpecificOutput.sessionTitle` em invocações `/bentoo-dev:*`. |
| PreToolUse         | `Bash` + `if: Bash(rm *)`                     | `safety-rm-check.sh`                  | `ask` antes que `rm`/`git rm` deixe um pacote do overlay sem nenhum ebuild (só operandos; globs expandidos; diretórios temporários e checkouts git limpos passam). |
| PreToolUse         | `Bash` + `if: Bash(git rm *)`                 | `safety-rm-check.sh`                  | Mesma barreira para `git rm` (entrada separada — OR com pipe não é documentado para `if:`).   |
| PostToolUse        | `Write` / `Edit` + `if: *(*.ebuild)`          | `quick-lint.sh` + `manifest-reminder.sh` | Lint de EAPI, cabeçalho de copyright + ano, `eapply_user` (`*_src_prepare` de eclass aceito), KEYWORDS, SLOT/LICENSE (ciente de eclasses), parceiros fixados; lembrete só quando falta uma entrada DIST, com `cd <root> && pkgdev manifest <cat/pkg>`. |
| PostToolUseFailure | `Bash`                                        | `manifest-failure-diagnose.sh`        | Classifica falhas de `ebuild … manifest` / `pkgdev manifest` (rede/checksum/404/permissão) e sugere os próximos passos. |
| PostToolUse        | `Bash` + `if: cp\|mv\|sed\|cat\|tee\|perl\|git mv\|pycargoebuild` | `quick-lint.sh` + `manifest-reminder.sh` | Captura gravações de `.ebuild` feitas via Bash (`sed -i`, redirecionamentos, destinos de cópia/movimentação) que contornam `Write\|Edit`. |
| SubagentStop       | _(qualquer)_                                  | `manifest-stale-check.sh`             | Mesma barreira do Stop, sobre os ebuilds que aquele subagente gravou (não faz nada para agentes somente leitura). |
| Stop               | _(qualquer)_                                  | `manifest-stale-check.sh`             | Bloqueia o fim do turno enquanto um ebuild gravado por esta thread não tiver entrada DIST para a sua versão, ou o pacote dele não tiver `metadata.xml`. |
| StopFailure        | _(qualquer)_                                  | `stopfailure-log.sh`                  | Registra encerramentos por erro de API (rate limit, cobrança, máximo de tokens) em `stop-failures.log`. |
| PreCompact         | _(qualquer)_                                  | `precompact-reinject-overlay.sh`      | Reinjeta a identidade do overlay em cache para que ela sobreviva à compactação da conversa.   |

Todos os scripts leem o payload JSON canônico do hook pela stdin, emitem
formatos JSON `hookSpecificOutput` (`permissionDecision` / `additionalContext` /
`sessionTitle` / `{decision: "block", reason}`) na stdout e saem com 0. Um hook
cuja stdout é interpretada e validada decide o resultado, seja qual for o código de saída.

Todo hook usa o **formato exec** (`"args": []`): o Claude Code inicia o script
diretamente, sem shell, então não há aspas para errar em um caminho de plugin
que contenha espaço. `${CLAUDE_PLUGIN_ROOT}` é substituído nos dois formatos, e
ambos o exportam para o processo iniciado. Cada hook também declara um
`statusMessage`, para que o indicador de progresso mostre o que está rodando.

Os hooks `Stop` e `SubagentStop` respeitam a proteção contra loop `stop_hook_active`.
O Claude Code passa por cima de um hook `Stop` após **oito** bloqueios consecutivos; aumente
esse limite com `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP` se uma convergência realmente precisar
de mais.

### Orçamento de contexto: o resumo do overlay é limitado de propósito

`scripts/overlay-context.sh` é o que a skill `bentoo` injeta ao ser carregada. Ele
entrega o **resumo limitado** (~1,3 KB) a partir do cache da sessão gravado por
`cache-overlay.sh`, e só refaz a detecção quando o cache não cobre o
diretório atual.

O dump literal de `metadata/layout.conf` + `profiles/package.mask` **não** está
nesse resumo. Em um overlay real, só o `package.mask` tem ~15 KB — cerca de 4 mil tokens
injetados em toda invocação, para algo que só as intenções `clean` / `mask`
chegam a ler. Carregue-o explicitamente quando precisar:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/overlay-context.sh" --full   # layout.conf + package.mask
bash "${CLAUDE_PLUGIN_ROOT}/scripts/detect-overlay.sh" --summary  # same summary, no cache
```

### Lint em lote sem o modelo

`scripts/quick-lint.sh` também funciona como CLI. O agente `qa-checker` o chama uma vez
por execução, então as oito verificações mecânicas não custam nada:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/quick-lint.sh" --json <ebuild> [<ebuild> ...]
# -> {"results":[{"file","errors","warnings"}],"summary":{"files","errors","warnings","status"}}
```

A severidade segue a PMS: `SLOT` ou `LICENSE` ausente é **erro** (SLOT não tem
valor padrão implícito no EAPI 8); ano de copyright desatualizado é **aviso**. `LICENSE`
não é exigido de propósito para `virtual/*`, `acct-user/*` e `acct-group/*`,
que não instalam arquivos. SLOT / LICENSE definidos por uma eclass herdada (seguindo
os próprios `inherit`s dela, p. ex. `kernel-build` → `kernel-install`), dentro de um
`if` ou depois de `&&` contam como definidos; uma chamada a `*_src_prepare` de eclass satisfaz a
regra do `eapply_user`. Uma dependência fixada em `${PV}` (`~cat/pkg-${PV}`,
`=cat/pkg-${PV}*`) cujo parceiro não existe nessa versão é **aviso** — um
de um par acoplado recebeu bump sozinho. Sempre sai com 0 — os
achados são a saída.

### `permissionDecision`: `ask` vs `defer`

O `safety-rm-check.sh` do PreToolUse emite `permissionDecision: "ask"` quando um
comando deixaria um pacote do overlay sem nenhum ebuild (um `rm` explícito, um
glob expandido ou um `rm` recursivo que alcança um pacote), e nada nos demais casos.
Ele nunca nega: remover um pacote de propósito é legítimo. Remover uma versão
antiga ao lado de uma mais nova, diretórios temporários e de build, e um checkout git
limpo do overlay passam em silêncio. `defer` é reservado ao modo headless (flag `-p`,
v2.1.89+) e **não** é o valor certo para prompts interativos de "confirme, por
favor".

### Endurecendo o `rm` (hook fail-open + regra de permissão)

`safety-rm-check.sh` é uma **proteção de melhor esforço, não uma barreira de segurança**:
o filtro `if: "Bash(rm *)"` é fail-open e o script separa tokens por
espaço em branco, então aspas, `$()` e encadeamentos com `&&` podem escapar dele. Para um bloqueio
rígido, combine-o com uma regra de permissão `deny`/`ask` nas suas configurações, por exemplo:

```json
{ "permissions": { "ask": ["Bash(rm *.ebuild)", "Bash(rm -r *)"] } }
```

O hook ainda transforma um glob que ele não consegue expandir (variáveis, aspas) em um
prompt `ask`, como última linha de defesa.

### Ressalva sobre checkpoints

Duas limitações se somam aqui e, juntas, significam que **nada que este plugin
produz pode ser recuperado com `/rewind`**:

1. Checkpoints **não** rastreiam arquivos alterados por comandos Bash (`rm`, `mv`,
   `cp`, `sed`) — só `Write`/`Edit`/`NotebookEdit`. Um `Manifest` regenerado
   via `ebuild … manifest`, ou um `.ebuild` copiado com `cp`, não é desfeito.
2. Checkpoints **também não restauram edições de subagentes**. Segundo a
   [documentação de checkpoints](https://code.claude.com/docs/en/checkpointing), só uma
   skill em fork rodando em primeiro plano tem as edições restauradas; para qualquer outro
   subagente, *"voltar atrás não restaura as edições. Use o git para revertê-las."*

Desde a 0.5.0 as escritas rodam inline, então um `Write`/`Edit` de um ebuild entra
no checkpoint — mas a maior parte de uma mudança no overlay ainda passa pelo Bash (`cp` para
um bump, `pkgdev manifest`, `pycargoebuild`, `egencache`), que não entra. Então
`/rewind` não é rede de segurança para trabalho em overlay. **Use git.** É por isso que o
plugin traz hooks determinísticos de Manifest desatualizado e de proteção do rm, em vez de
depender de checkpoints.

### `pkgcheck` recorrente (opcional)

Há um único caminho para o pkgcheck: o **monitor `pkgcheck-watch`**, iniciado na
invocação da skill `bentoo`. Ele vem **desligado por padrão** — cada varredura custa ~8–10 s de
CPU. Ligue-o com a opção `pkgcheck_watch` do userConfig (ou
`BENTOO_DEV_PKGCHECK_WATCH=1`). Comandos de monitor não recebem
`${user_config.*}`, então o script lê o valor do ambiente ou de
`pluginConfigs` no `settings.json` do seu Claude Code.

Quando ligado, ele só varre de novo quando o estado git do overlay mudou, notifica sobre
achados **novos** de nível ERROR e acrescenta cada resultado a
`${CLAUDE_PLUGIN_DATA}/pkgcheck.log`. Ele **nunca varre um checkout gravável no
lugar**: `pkgcheck scan` reescreve `metadata/md5-cache` na árvore que varre (uma
vez sujou 40 arquivos em um checkout a partir do qual outra sessão estava fazendo commit), então um
overlay gravável é espelhado em `${CLAUDE_PLUGIN_DATA}/pkgcheck-mirror`
(rsync, sem `.git`) e o espelho é que é varrido.

Um monitor é o mecanismo nativo para isso. A
[documentação de tarefas agendadas](https://code.claude.com/docs/en/scheduled-tasks) diz
claramente: um monitor *"evita totalmente o polling e costuma ser mais eficiente em tokens
e mais responsivo do que rodar um prompt de novo em intervalos."*

Ajuste o intervalo com `BENTOO_DEV_PKGCHECK_INTERVAL` (segundos, padrão 300).

Se você quiser um agendamento que sobreviva à sessão, note que as
[Routines](https://code.claude.com/docs/en/routines) na nuvem **não servem** para isso: elas
rodam em um clone novo, sem acesso ao seu overlay local. Use uma
**tarefa agendada do Desktop** ou `/loop`, que rodam na sua máquina.

---

## Scripts auxiliares

Cinco scripts em `scripts/` fazem as verificações que as sessões viviam improvisando
à mão. Todos são bash, não precisam de **root**, imprimem `--help` e são cobertos por testes
bats. Os procedimentos os chamam; você também pode.

| Script | O que prova | Termina com |
|---|---|---|
| `prove-build.sh <ebuild> [--until=unpack\|prepare\|configure\|compile\|install] [--path DIR] [--use FLAGS]` | As fases rodam, sem privilégios, contra o checkout. `PORTAGE_CONFIGROOT` privado (`/etc/portage` via symlink, `make.conf`/`repos.conf`/`bashrc` reais), `FEATURES=-userpriv -usersandbox … unprivileged`, `PORTAGE_TMPDIR` privado; PATH extra pelo `bashrc` privado | `VERDICT: PASS — STOPPED AT <phase> — not merged` / `VERDICT: FAIL in <phase>` |
| `pretend-resolve.sh [--overlay DIR] [--target python3_NN] <atom>…` | `emerge -pv` resolve com o overlay apontado para o checkout; `--target` pede um alvo Python em cada átomo e aponta os átomos cujo `PYTHON_COMPAT` não o tem | `RESOLVES` (0) / `NEEDS CHANGES` (2) / `UNSATISFIABLE` (1) |
| `egencache-checkout.sh [--revert] <overlay> <cat/pkg>…` | md5-cache regenerado exatamente para esses pacotes no checkout; reescritas colaterais listadas e, com `--revert`, restauradas | saída 0, ou 3 quando sobram mudanças fora do escopo |
| `refresh-crates.sh [--apply] <ebuild>` | `CRATES`/`GIT_CRATES` batem com o novo `Cargo.lock` (`--apply`: `pycargoebuild -i` no fonte extraído); um tarball de vendor/deps Go bate com `go.mod`/`go.sum` | `UP TO DATE` (0) / `STALE` (3) |
| `verify-distfile.sh <ebuild\|Manifest> [file]` | Cada `SRC_URI` entrega os bytes do Manifest: GET (nunca HEAD), tamanho, BLAKE2B, SHA512; 404s e geo-redirecionamentos identificados, URIs de fallback sugeridas | `VERDICT: PASS` (0) / `FAIL` (1) |

Eles só gravam em diretórios temporários privados (e, nos dois que fazem download,
no distdir), nunca fazem merge de nada e nunca tocam em `/etc/portage`.

---

## Gotchas críticos (referência)

As 21 regras indispensáveis estão centralizadas em `references/gotchas.md` e expostas
ao subagente `qa-checker` pela skill `bentoo-dev:gotchas` (pré-carregada pelo frontmatter
`skills:`, com `user-invocable: false`):

1. `eapply_user` obrigatório em `src_prepare` sobrescrito
2. `|| die` após comandos de shell que podem falhar
3. KEYWORDS vazio em ebuilds live `9999`
4. `S=` deve corresponder ao diretório extraído
5. Renomear no SRC_URI com `->` para tarballs de nome pouco informativo
6. `QA_PREBUILT` + `RESTRICT` para pacotes binários
7. Copyright na linha 1, `EAPI=` na primeira linha que não é comentário
8. `thin-manifests` contém apenas entradas DIST
9. `default` em `src_prepare` aplica `PATCHES` + `eapply_user`
10. `MY_P` / `MY_PN` quando o nome upstream não bate
11. `<stabilize-allarches/>` é buscado com grep, não interpretado — nunca escreva o token literal em `metadata.xml`, nem em comentário
12. Um bump regenera `CRATES` / tarballs de vendor Go contra o novo lockfile
13. `<eclass>_src_prepare` já chama `eapply_user` — trocá-lo por `default` é o bug
14. `pkgcheck scan` grava md5-cache em um checkout gravável
15. `egencache` precisa de `--repositories-configuration` apontando para o checkout
16. `pkgdev manifest` sempre recebe um alvo explícito
17. Builds sem privilégios ignoram o PATH de quem chama (use `$PORTAGE_CONFIGROOT/etc/portage/bashrc`); um gpkg feito sem root registra uid 1000
18. Uma prova até a fase de compilação nunca chega a `src_install`
19. Pacotes fixados uns aos outros por `${PV}` recebem bump juntos
20. Um novo alvo Python exige que todas as dependências o suportem
21. Prove um distfile com GET + hash, nunca HEAD

### Manutenção do overlay que os procedimentos impõem

Duas regras que não são sintaxe de ebuild, mas apodrecem um overlay em silêncio, embutidas
nos procedimentos `bump` e `clean`:

- **`pkgdev manifest` sempre recebe um alvo explícito.** Sem alvo, ele
  reescreve o Manifest do overlay inteiro.
- **`metadata/md5-cache` é regenerado por pacote após um bump**, quando o
  overlay mantém um — senão a entrada da versão anterior fica órfã e o
  lixo cresce a cada bump. `egencache-checkout.sh --revert <overlay>
  <cat/pkg>` dá ao egencache uma configuração de repositórios cujo `location` é o checkout
  (`portageq repos_config /` sozinho aponta o caminho registrado) e um
  `--config-root` privado, e depois reverte o que ele reescreveu fora do pacote.

---

## Uso em CI / headless

O plugin é totalmente compatível com o modo não interativo `claude -p`. Todos os hooks
leem payloads JSON da stdin e degradam de forma controlada quando invocados manualmente.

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

> **Nota sobre `--bare`**: esta flag (Claude Code v2.1.81+) pula por completo o carregamento
> de plugins (junto com hooks, skills, MCP, CLAUDE.md). Por isso ela é
> incompatível com `--plugin-dir` para invocar comandos `/bentoo-dev:*`. Para
> CI restrito, use `--permission-mode dontAsk` mais uma allowlist explícita de
> `--allowedTools`, como acima. A autenticação precisa vir de
> `ANTHROPIC_API_KEY`.

### Releases

Faça push de uma tag `vX.Y.Z` para disparar `.github/workflows/release.yml`, que valida
o plugin e roda `claude plugin tag .` (v2.1.118+) para publicar nos
marketplaces.

---

## Contribuindo

1. Adicione novos perfis de overlay em `assets/profiles/<name>.md`.
2. Adicione novos templates em `assets/templates/`.
3. Atualize `evals/evals.json` e `evals/trigger-queries.json` sempre que adicionar uma skill nova ou mudar gatilhos.
4. Faça bump de `version` em `.claude-plugin/plugin.json` (e em `.claude-plugin/marketplace.json`) e atualize o `CHANGELOG.md`.
5. Rode as barreiras locais: `bats tests/`, `shellcheck scripts/*.sh scripts/lib/*.sh scripts/gentoo-*`, `claude plugin validate .`.
6. Uma mensagem nova que um **humano** lê (um prompt de permissão, não contexto de hook) ganha um ID em **todos** os catálogos de `scripts/lib/i18n.sh`; do contrário, `bats tests/i18n.bats` falha. Ao alterar o `README.md`, atualize as traduções (`README.<lang>.md`) ou diga no PR que elas estão defasadas.

---

## Licença

MIT — veja `LICENSE`.
