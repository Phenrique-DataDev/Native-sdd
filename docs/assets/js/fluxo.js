/**
 * §fluxo — o passo a passo do desenho do fluxo de fases.
 *
 * Dez passos. Cada um acende um conjunto de nós (`data-k` no SVG) e troca o texto do HUD. As
 * abas pulam para o primeiro passo de cada parte; o Play avança sozinho a cada INTERVALO_MS.
 *
 * Medição: este arquivo não fala com o coletor. Ele anuncia o passo num `CustomEvent`
 * ("fluxo:passo") e o track.js decide o que vira evento — mesmo arranjo do resto da página, em
 * que só o track.js sabe que existe um coletor. Os botões levam `data-fluxo-acao`/`data-fluxo-aba`,
 * que o track.js lê por delegação.
 *
 * Sem JS o desenho fica inteiro e o controle some (CSS, `html:not(.has-js)`).
 */
(function () {
  "use strict";
  // Texto visível passa por T(): no modo EN (assets/js/i18n.js) vem do dicionário; em pt, é ele mesmo.
  var T = function (s, v) { return window.__I18N__ ? window.__I18N__.t(s, v) : s; };

  var raiz = document.querySelector("[data-fluxo]");
  if (!raiz) return;

  var INTERVALO_MS = 2200;

  var PASSOS = [
    { k: "entrada", aba: 0, cmd: "/setup · /adapt", titulo: T("Entrada"), acende: ["entry"],
      desc: T("Projeto novo começa no /setup. Projeto que já existe é adotado pelo /adapt, que detecta a stack e propõe o contexto.") },
    { k: "status", aba: 0, cmd: "/status", titulo: T("Bifurcação"), acende: ["status", "dev", "brain"],
      desc: T("Toda sessão abre no /status: estado atual e próxima ação. Daqui o trabalho segue por uma de duas rotas.") },
    { k: "dev", aba: 0, cmd: "/dev · Dev Loop", titulo: T("Atalho"), acende: ["dev", "product"],
      desc: T("Sem nada a decidir, o pedido vai direto ao código, sem o ciclo de fases. Redesign de tela só sai com antes e depois aprovados e checagem visual.") },
    { k: "brainstorm", aba: 1, cmd: "/brainstorm", titulo: T("Explorar"), acende: ["brain"],
      desc: T("A feature começa explorando a ideia: o agente descobre sozinho o que pode e só pergunta o que é decisão.") },
    { k: "define", aba: 1, cmd: "/define", titulo: T("Requisitos"), acende: ["define"],
      desc: T("Requisitos e critérios de aceite. O que o pedido não responde vira pergunta ou suposição declarada antes de seguir.") },
    { k: "spec", aba: 1, cmd: "/spec", titulo: T("Arquitetura"), acende: ["spec"],
      desc: T("Arquitetura e spec técnica. Um artefato por fase, e nenhuma fase escreve sem o documento da anterior.") },
    { k: "build", aba: 2, cmd: "/build · /orchestrate", titulo: T("Multiagente"), acende: ["build", "reg"],
      desc: T("Antes de dividir, o /orchestrate mede o regime: solo por padrão, executor com revisor de contexto limpo, ou tarefas em worktrees com merge no fim.") },
    { k: "review", aba: 2, cmd: "/iterate · /review-diff", titulo: T("Até o verde"), acende: ["review"],
      desc: T("O /iterate repete até o verde, com circuit-breakers; o /review-diff procura bugs no diff antes de fechar.") },
    { k: "ship", aba: 2, cmd: "/sdd-ship", titulo: T("Entrega"), acende: ["ship", "product"],
      desc: T("O /sdd-ship só roda com o BUILD_REPORT verificado: arquiva a feature e registra as lições.") },
    { k: "learn", aba: 2, cmd: "/learn", titulo: T("Aprende"), acende: ["learn", "brain"],
      desc: T("Lição recorrente do SHIPPED vira entrada na KB pelo /learn, e a próxima feature já começa sabendo.") }
  ];

  var nos = raiz.querySelectorAll("[data-k]");
  var abas = raiz.querySelectorAll("[data-fluxo-aba]");
  var play = raiz.querySelector('[data-fluxo-acao="play"]');
  var barra = raiz.querySelector("[data-fluxo-barra]");
  var el = {
    num: raiz.querySelector("[data-fluxo-num]"),
    titulo: raiz.querySelector("[data-fluxo-titulo]"),
    cmd: raiz.querySelector("[data-fluxo-cmd]"),
    desc: raiz.querySelector("[data-fluxo-desc]")
  };

  var passo = 0;
  var timer = null;
  var reduzido = window.matchMedia && matchMedia("(prefers-reduced-motion: reduce)").matches;

  function dois(n) { return (n < 10 ? "0" : "") + n; }

  function barraDoPasso() {
    if (!barra) return;
    if (timer && !reduzido) {
      // Alterna entre dois keyframes idênticos: trocar o nome da animação é o que a reinicia.
      barra.style.transition = "none";
      barra.style.animation = "fluxo-barra-" + (passo % 2 ? "b" : "a") + " " + INTERVALO_MS + "ms linear forwards";
    } else {
      barra.style.animation = "";
      barra.style.transition = "";
      barra.style.transform = "scaleX(" + ((passo + 1) / PASSOS.length) + ")";
    }
  }

  function mostrar(i, anunciar) {
    passo = (i + PASSOS.length) % PASSOS.length;
    var p = PASSOS[passo];
    Array.prototype.forEach.call(nos, function (n) {
      n.classList.toggle("is-on", p.acende.indexOf(n.getAttribute("data-k")) >= 0);
    });
    Array.prototype.forEach.call(abas, function (a, j) {
      a.setAttribute("aria-pressed", j === p.aba ? "true" : "false");
    });
    if (el.num) el.num.textContent = dois(passo + 1) + " / " + dois(PASSOS.length);
    if (el.titulo) el.titulo.textContent = p.titulo;
    if (el.cmd) el.cmd.textContent = p.cmd;
    if (el.desc) el.desc.textContent = p.desc;
    barraDoPasso();
    if (anunciar) {
      try {
        document.dispatchEvent(new CustomEvent("fluxo:passo", { detail: { k: p.k, i: passo } }));
      } catch (e) {}
    }
  }

  function parar() {
    if (timer) clearInterval(timer);
    timer = null;
    if (play) { play.textContent = T("▶ Play"); play.setAttribute("aria-pressed", "false"); }
    barraDoPasso();
  }

  function tocar() {
    if (play) { play.textContent = T("❚❚ Pausar"); play.setAttribute("aria-pressed", "true"); }
    timer = setInterval(function () { mostrar(passo + 1, true); }, INTERVALO_MS);
    mostrar(passo + 1, true);   // responde ao clique na hora, sem esperar o primeiro intervalo
  }

  raiz.addEventListener("click", function (e) {
    var alvo = e.target.closest && e.target.closest("[data-fluxo-acao], [data-fluxo-aba]");
    if (!alvo) return;
    var acao = alvo.getAttribute("data-fluxo-acao");
    if (acao === "play") { if (timer) parar(); else tocar(); return; }
    if (acao === "anterior" || acao === "proximo") {
      var tocando = !!timer;
      if (tocando) clearInterval(timer);
      mostrar(passo + (acao === "proximo" ? 1 : -1), true);
      if (tocando) timer = setInterval(function () { mostrar(passo + 1, true); }, INTERVALO_MS);
      return;
    }
    if (alvo.hasAttribute("data-fluxo-aba")) {
      parar();
      mostrar(parseInt(alvo.getAttribute("data-passo"), 10) || 0, true);
    }
  });

  // A luz e o pulso só correm com o quadro na tela, e o Play pausa quando ele sai: avançar passo
  // que ninguém vê só gastaria quadro e mandaria `flow_step` de algo que não foi visto.
  if (typeof IntersectionObserver !== "undefined") {
    new IntersectionObserver(function (entradas) {
      entradas.forEach(function (en) {
        raiz.classList.toggle("is-visivel", en.isIntersecting);
        if (!en.isIntersecting && timer) parar();
      });
    }, { threshold: 0.15 }).observe(raiz);
  } else {
    raiz.classList.add("is-visivel");
  }

  mostrar(0, false);
})();
