/**
 * DADOS DO GRAFO DE AGENTES — gerado, não editar à mão.
 *
 * Fonte de verdade (todos no repo, nada inventado):
 *   templates/project-scaffold/.claude/agents/*.md         (nós + arestas, montados pelo tools/graph-export.ps1; tools, model)
 *   templates/project-scaffold/.claude/skills/<nome>/SKILL.md (description das skills vendorizadas)
 *   tools/supplements.psd1                                  (source/theme/reason das skills referenciadas)
 *
 * Regenerar: pwsh -NoProfile -File docs/tools/gen-graph-data.ps1
 * Carregado por <script defer> ANTES de graph.js (que consome window.__AGENT_GRAPH__).
 */
window.__AGENT_GRAPH__ ={
  "generatedAt": "2026-12-31",
  "source": "templates/project-scaffold/.claude: agents/*.md (frontmatter) + skills/<nome>/SKILL.md + tools/supplements.psd1",
  "nodes": [
    {
      "id": "code-reviewer",
      "type": "Agent",
      "role": "review",
      "description": "Revisa diff ou PR por risco: correção, concorrência, contrato, performance e quem chama. Use antes do PR ou do merge. Segurança a fundo é do security-reviewer. Read-only.",
      "tools": [
        "Read",
        "Grep",
        "Glob",
        "Bash",
        "PowerShell"
      ],
      "model": "inherit"
    },
    {
      "id": "debugger",
      "type": "Agent",
      "role": "debug",
      "description": "Acha a causa-raiz de falha, teste flaky ou regressão (reproduz, reduz, git bisect). Use quando algo quebra sem motivo óbvio. Não edita arquivos.",
      "tools": [
        "Read",
        "Grep",
        "Glob",
        "Bash",
        "PowerShell"
      ],
      "model": "inherit"
    },
    {
      "id": "designer",
      "type": "Agent",
      "role": "design",
      "description": "Cria ou revisa UI: refina tela existente, reproduz Figma ou print, ou propõe direções novas. Cobre acessibilidade, responsivo e motion, com screenshot como evidência.",
      "tools": [
        "Read",
        "Grep",
        "Glob",
        "Edit",
        "Write",
        "Bash",
        "PowerShell",
        "Skill",
        "Artifact",
        "mcp__figma",
        "mcp__plugin_figma_figma",
        "mcp__claude_ai_Figma"
      ],
      "model": "inherit"
    },
    {
      "id": "documenter",
      "type": "Agent",
      "role": "documentation",
      "description": "Escreve em docs/ a partir do código e do git: ADR, runbook, changelog, guia. Use para registrar uma decisão ou explicar como algo funciona. KB curada é do /train-kb.",
      "tools": [
        "Read",
        "Grep",
        "Glob",
        "Edit",
        "Write",
        "Bash",
        "PowerShell"
      ],
      "model": "inherit"
    },
    {
      "id": "explorer",
      "type": "Agent",
      "role": "search",
      "description": "Mapeia código desconhecido: onde fica X, quem chama, onde a mudança entra. Use antes de implementar em área que você não conhece. Read-only, sem Bash.",
      "tools": [
        "Read",
        "Grep",
        "Glob"
      ],
      "model": "inherit"
    },
    {
      "id": "external-observer",
      "type": "Agent",
      "role": "observation",
      "description": "Observa de fora um alvo externo rodando (site, API, app), read-only: comportamento, desvio do contrato, camada de cache/CDN. Arquivo local é do reverse-engineer. Só relatório.",
      "tools": [
        "Read",
        "Grep",
        "Glob",
        "Bash",
        "PowerShell",
        "WebFetch",
        "mcp__context7__resolve-library-id",
        "mcp__context7__query-docs",
        "mcp__claude-in-chrome__navigate",
        "mcp__claude-in-chrome__read_page",
        "mcp__claude-in-chrome__read_network_requests",
        "mcp__claude-in-chrome__read_console_messages"
      ],
      "model": "inherit"
    },
    {
      "id": "git-workflow",
      "type": "Agent",
      "role": "vcs",
      "description": "Commits, branches, PRs, worktrees, histórico e GitHub Projects; com CI vermelho, acha o job e o step (a causa-raiz é do debugger).",
      "tools": [
        "Read",
        "Grep",
        "Glob",
        "Bash",
        "PowerShell"
      ],
      "model": "inherit"
    },
    {
      "id": "reverse-engineer",
      "type": "Agent",
      "role": "reverse-engineering",
      "description": "Explica artefato local sem o fonte: binário, ASAR, APK, .NET, firmware, HAR/pcap salvo. Estático primeiro, exige autorização. Relatório clean-room.",
      "tools": [
        "Read",
        "Grep",
        "Glob",
        "Bash",
        "PowerShell",
        "WebFetch",
        "mcp__context7__resolve-library-id",
        "mcp__context7__query-docs"
      ],
      "model": "inherit"
    },
    {
      "id": "security-reviewer",
      "type": "Agent",
      "role": "security",
      "description": "Revisão de segurança a fundo: autorização/IDOR, injeção, SSRF, cripto, prompt injection, segredo vazado nos arquivos e no histórico git, CVE em dependências. Read-only.",
      "tools": [
        "Read",
        "Grep",
        "Glob",
        "Bash",
        "PowerShell"
      ],
      "model": "inherit"
    },
    {
      "id": "test-writer",
      "type": "Agent",
      "role": "testing",
      "description": "Escreve ou completa testes na stack do projeto, inclusive os Acceptance Tests do DEFINE, e roda.",
      "tools": [
        "Read",
        "Grep",
        "Glob",
        "Edit",
        "Write",
        "Bash",
        "PowerShell"
      ],
      "model": "inherit"
    },
    {
      "id": "tracker",
      "type": "Agent",
      "role": "tracking",
      "description": "Analytics e tracking de mídia: GTM/sGTM, GA4, Meta CAPI, click-ids do Google Ads, dedup de eventos, PII com hash, Consent Mode v2, UTM.",
      "tools": [
        "Read",
        "Grep",
        "Glob",
        "Edit",
        "Write",
        "Bash",
        "PowerShell"
      ],
      "model": "inherit"
    },
    {
      "id": "validator",
      "type": "Agent",
      "role": "validation",
      "description": "Executa a entrega contra os Acceptance Tests do DEFINE e dá veredito por critério, com evidência. Não conserta. Read-only.",
      "tools": [
        "Read",
        "Grep",
        "Glob",
        "Bash",
        "PowerShell"
      ],
      "model": "inherit"
    },
    {
      "id": "max",
      "type": "Hub",
      "role": "orchestrator-hub",
      "description": "Modo MAX — hub orquestrador-mestre do grafo de agentes (H7)"
    },
    {
      "id": "decision-preview",
      "type": "Skill",
      "role": "",
      "description": "Builds one self-contained Artifact comparing 2-4 variants of a design choice that is still open (UI, copy, CLI output, schema, architecture) side by side, with real project data. Use when picking wrong would be costly to redo. Not for something already decided, nor for a single mockup.",
      "scope": "project",
      "status": "valid",
      "argumentHint": "<a decisão + as variantes a comparar>"
    },
    {
      "id": "gerador-de-manuais",
      "type": "Skill",
      "role": "",
      "description": "",
      "scope": "",
      "status": "referenced",
      "source": "gerador-de-manuais",
      "theme": "docs",
      "reason": "gera tutorial/manual de marca/guia de convenções a partir de template — referência do agente documenter",
      "supplementType": "skill"
    },
    {
      "id": "grill-me",
      "type": "Skill",
      "role": "",
      "description": "Grill the user relentlessly about a plan, decision, or idea. Use when the user wants to stress-test their thinking, or uses any 'grill' trigger phrases.",
      "scope": "project",
      "status": "valid",
      "argumentHint": "<o plano, decisão ou ideia a ser interrogado>"
    },
    {
      "id": "handoff",
      "type": "Skill",
      "role": "",
      "description": "Compact the current conversation into a handoff document for another agent to pick up.",
      "scope": "project",
      "status": "valid",
      "argumentHint": "What will the next session be used for?"
    },
    {
      "id": "page-to-markdown",
      "type": "Skill",
      "role": "",
      "description": "Converts a web page into clean Markdown with native tools: WebFetch first, browser automation when the page needs JS or blocks fetches. Use to turn a URL into Markdown or save a page for later. Not for library docs (use context7) or black-box analysis (use the external-observer agent).",
      "scope": "project",
      "status": "valid",
      "argumentHint": "<url> [caminho de saída]"
    },
    {
      "id": "ui-ux-pro-max",
      "type": "Skill",
      "role": "",
      "description": "",
      "scope": "",
      "status": "referenced",
      "source": "nextlevelbuilder/ui-ux-pro-max-skill",
      "theme": "design",
      "reason": "design system / UI (auto-ativa só em pedidos de design)",
      "supplementType": "plugin"
    },
    {
      "id": "visual-check",
      "type": "Skill",
      "role": "",
      "description": "Renderiza uma UI (página ou jogo Godot) em larguras comprovadas, lê o screenshot e confere contra a intenção ou uma fonte (Figma/print). Use antes de afirmar que um layout está certo — responsivo, fidelidade, anti-slop. Sem rota de captura calibrada, declara que não rodou.",
      "scope": "project",
      "status": "valid",
      "argumentHint": "<URL, arquivo HTML ou projeto Godot> [larguras] [fonte: link do Figma ou print]"
    },
    {
      "id": "visual-explainer",
      "type": "Skill",
      "role": "",
      "description": "",
      "scope": "",
      "status": "referenced",
      "source": "nicobailon/visual-explainer",
      "theme": "reporting",
      "reason": "visualização de saída em HTML (diffs, planos, slides, relatórios)",
      "supplementType": "plugin"
    }
  ],
  "edges": [
    {
      "from": "code-reviewer",
      "to": "security-reviewer",
      "type": "CONNECTS_TO"
    },
    {
      "from": "code-reviewer",
      "to": "test-writer",
      "type": "CONNECTS_TO"
    },
    {
      "from": "debugger",
      "to": "test-writer",
      "type": "CONNECTS_TO"
    },
    {
      "from": "designer",
      "to": "code-reviewer",
      "type": "CONNECTS_TO"
    },
    {
      "from": "designer",
      "to": "ui-ux-pro-max",
      "type": "USES_SKILL"
    },
    {
      "from": "designer",
      "to": "validator",
      "type": "CONNECTS_TO"
    },
    {
      "from": "designer",
      "to": "visual-check",
      "type": "USES_SKILL"
    },
    {
      "from": "documenter",
      "to": "gerador-de-manuais",
      "type": "USES_SKILL"
    },
    {
      "from": "documenter",
      "to": "visual-explainer",
      "type": "USES_SKILL"
    },
    {
      "from": "external-observer",
      "to": "debugger",
      "type": "CONNECTS_TO"
    },
    {
      "from": "external-observer",
      "to": "page-to-markdown",
      "type": "USES_SKILL"
    },
    {
      "from": "external-observer",
      "to": "reverse-engineer",
      "type": "CONNECTS_TO"
    },
    {
      "from": "external-observer",
      "to": "security-reviewer",
      "type": "CONNECTS_TO"
    },
    {
      "from": "external-observer",
      "to": "validator",
      "type": "CONNECTS_TO"
    },
    {
      "from": "git-workflow",
      "to": "debugger",
      "type": "CONNECTS_TO"
    },
    {
      "from": "max",
      "to": "code-reviewer",
      "type": "ORCHESTRATES"
    },
    {
      "from": "max",
      "to": "debugger",
      "type": "ORCHESTRATES"
    },
    {
      "from": "max",
      "to": "designer",
      "type": "ORCHESTRATES"
    },
    {
      "from": "max",
      "to": "documenter",
      "type": "ORCHESTRATES"
    },
    {
      "from": "max",
      "to": "explorer",
      "type": "ORCHESTRATES"
    },
    {
      "from": "max",
      "to": "external-observer",
      "type": "ORCHESTRATES"
    },
    {
      "from": "max",
      "to": "git-workflow",
      "type": "ORCHESTRATES"
    },
    {
      "from": "max",
      "to": "reverse-engineer",
      "type": "ORCHESTRATES"
    },
    {
      "from": "max",
      "to": "security-reviewer",
      "type": "ORCHESTRATES"
    },
    {
      "from": "max",
      "to": "test-writer",
      "type": "ORCHESTRATES"
    },
    {
      "from": "max",
      "to": "tracker",
      "type": "ORCHESTRATES"
    },
    {
      "from": "max",
      "to": "validator",
      "type": "ORCHESTRATES"
    },
    {
      "from": "reverse-engineer",
      "to": "documenter",
      "type": "CONNECTS_TO"
    },
    {
      "from": "reverse-engineer",
      "to": "external-observer",
      "type": "CONNECTS_TO"
    },
    {
      "from": "reverse-engineer",
      "to": "security-reviewer",
      "type": "CONNECTS_TO"
    },
    {
      "from": "security-reviewer",
      "to": "code-reviewer",
      "type": "CONNECTS_TO"
    },
    {
      "from": "security-reviewer",
      "to": "git-workflow",
      "type": "CONNECTS_TO"
    },
    {
      "from": "test-writer",
      "to": "validator",
      "type": "CONNECTS_TO"
    },
    {
      "from": "tracker",
      "to": "external-observer",
      "type": "CONNECTS_TO"
    },
    {
      "from": "tracker",
      "to": "security-reviewer",
      "type": "CONNECTS_TO"
    },
    {
      "from": "tracker",
      "to": "validator",
      "type": "CONNECTS_TO"
    },
    {
      "from": "validator",
      "to": "code-reviewer",
      "type": "CONNECTS_TO"
    },
    {
      "from": "validator",
      "to": "debugger",
      "type": "CONNECTS_TO"
    },
    {
      "from": "validator",
      "to": "test-writer",
      "type": "CONNECTS_TO"
    }
  ]
};
