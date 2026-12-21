/**
 * i18n — PT | EN na mesma página (SITE_SELETOR_DE_IDIOMA, 2026-12-20: toggle,
 * não página separada).
 *
 * Como funciona:
 *   1. O idioma vem SÓ da URL: `?lang=en`. Sem cookie nem localStorage, porque a política de
 *      privacidade promete que a página não grava nada no navegador (track.spec.mjs confere). Sem
 *      parâmetro é pt, inclusive para navegador em inglês: o default não muda por idioma do sistema.
 *      No modo EN, o script inline do <head> carrega assets/js/i18n-en.js de forma SÍNCRONA
 *      (document.write, mesma origem) e esconde o <body> até a troca, para o pt-BR não piscar.
 *      Quem fica em pt não baixa o dicionário.
 *   2. Este arquivo é o PRIMEIRO <script defer>: roda com o DOM ainda intacto, antes do motion.js
 *      quebrar os títulos em pedaços (data-motion="split") e antes de graph.js/fluxo.js escreverem
 *      os textos deles. A troca acontece uma vez só, no carregamento; o seletor recarrega a página.
 *   3. Unidade de tradução = BLOCO: o elemento mais externo que tem texto próprio (nó de texto
 *      direto com letra). A chave é o innerHTML dele, sem comentários e com espaços colapsados; o
 *      valor é o innerHTML em inglês. Atributos (alt, aria-label, title, placeholder), as metas de
 *      descrição e as strings do JS (via __I18N__.t) usam o próprio texto como chave.
 *   4. Bloco sem tradução fica em pt e entra em __I18N__.missing; a suíte (specs/i18n.spec.mjs)
 *      reprova se a lista não estiver vazia, e também reprova chave do dicionário que a página não
 *      tem mais (texto pt mudou e a tradução ficou para trás).
 *
 * Fora daqui: privacidade.html e as páginas do GitHub linkadas seguem em pt-BR.
 */
(function () {
  'use strict';

  var LETRA = /[A-Za-zÀ-ÿ]/;
  var ATRIBUTOS = ['alt', 'aria-label', 'title', 'placeholder'];
  var METAS = 'meta[name="description"], meta[property="og:description"], meta[name="twitter:description"]';
  var PULAR = { SCRIPT: 1, STYLE: 1, NOSCRIPT: 1, TEMPLATE: 1 };

  var html = document.documentElement;
  var lang = window.__NSDD_LANG__ === 'en' ? 'en' : 'pt';
  // { page: blocos/atributos/metas desta página, js: strings que os scripts pedem por __I18N__.t }
  var fonte = (lang === 'en' && window.__I18N_EN__) || null;
  if (lang === 'en' && !fonte) lang = 'pt';   // dicionário não carregou: fica tudo em pt, sem quebrar
  var dict = fonte ? fonte.page : null;
  var dictJs = fonte ? fonte.js : null;
  // Textos que ficam iguais em inglês (comando, nome próprio, rótulo técnico): listados para a suíte
  // distinguir "igual de propósito" de "esqueceram de traduzir".
  var manter = {};
  if (fonte && fonte.keep) fonte.keep.forEach(function (k) { manter[k] = 1; });

  function chave(s) {
    return String(s).replace(/<!--[\s\S]*?-->/g, '').replace(/\s+/g, ' ').trim();
  }

  function temTextoProprio(el) {
    for (var n = el.firstChild; n; n = n.nextSibling) {
      if (n.nodeType === 3 && LETRA.test(n.nodeValue)) return true;
    }
    return false;
  }

  // Blocos traduzíveis, na ordem do documento. `translate="no"` (marca, nomes) fica de fora.
  function blocos(raiz) {
    var out = [];
    (function andar(el) {
      for (var c = el.firstElementChild; c; c = c.nextElementSibling) {
        if (PULAR[c.tagName] || c.getAttribute('translate') === 'no') continue;
        if (temTextoProprio(c)) out.push(c); else andar(c);
      }
    })(raiz);
    return out;
  }

  var faltando = [];
  var usadas = {};

  // O que muda sozinho sem o texto mudar sai da chave: a versão (o /release reescreve os três
  // pontos de versão da página) e o número dos [data-conta] (integridade.spec os confere contra o
  // repositório). Viram {0}, {1}… na chave e no valor, e voltam com o número da página.
  var RX_VARIAVEL = /(\d+\.\d+\.\d+)|(data-conta="[^"]*"[^>]*>)(\d+)/g;

  function normaliza(k) {
    var vals = [];
    var n = k.replace(RX_VARIAVEL, function (m, ver, pre, num) {
      vals.push(ver || num);
      return (ver ? '' : pre) + '{' + (vals.length - 1) + '}';
    });
    return { k: n, vals: vals };
  }

  function traduz(pt) {
    var c = normaliza(chave(pt));
    var k = c.k;
    if (!dict || !LETRA.test(k)) return pt;
    if (manter[k]) { usadas[k] = 1; return pt; }
    if (Object.prototype.hasOwnProperty.call(dict, k)) {
      usadas[k] = 1;
      return dict[k].replace(/\{(\d+)\}/g, function (m, i) { return i < c.vals.length ? c.vals[i] : m; });
    }
    if (faltando.indexOf(k) < 0) faltando.push(k);
    return pt;
  }

  function aplicar() {
    blocos(document.body).forEach(function (el) {
      var pt = el.innerHTML;
      var en = traduz(pt);
      if (en !== pt) { el.innerHTML = en; el.setAttribute('data-i18n-done', ''); }
    });
    // Atributo DENTRO de um bloco já traduzido veio junto no innerHTML em inglês: não se procura de
    // novo (o do próprio bloco não está no innerHTML dele, então esse ainda passa por aqui).
    var comAtributo = document.body.querySelectorAll('[' + ATRIBUTOS.join('],[') + ']');
    Array.prototype.forEach.call(comAtributo, function (el) {
      if (el.parentElement && el.parentElement.closest('[data-i18n-done]')) return;
      ATRIBUTOS.forEach(function (a) {
        var v = el.getAttribute(a);
        if (v && LETRA.test(v)) { var en = traduz(v); if (en !== v) el.setAttribute(a, en); }
      });
    });
    Array.prototype.forEach.call(document.querySelectorAll(METAS), function (m) {
      var v = m.getAttribute('content');
      if (v) m.setAttribute('content', traduz(v));
    });
    document.title = traduz(document.title);
    // Link com versão em inglês do destino (ex.: README.en.md) troca o href no modo EN.
    Array.prototype.forEach.call(document.querySelectorAll('[data-href-en]'), function (a) {
      a.setAttribute('href', a.getAttribute('data-href-en'));
    });
    Array.prototype.forEach.call(document.querySelectorAll('[data-i18n-done]'), function (el) {
      el.removeAttribute('data-i18n-done');
    });
  }

  // O seletor: marca o idioma atual. O href (?lang=xx) já faz a troca; não há JS no clique.
  function marcarSeletor() {
    var links = document.querySelectorAll('[data-lang-link]');
    Array.prototype.forEach.call(links, function (a) {
      if (a.getAttribute('data-lang-link') === lang) a.setAttribute('aria-current', 'true');
      else a.removeAttribute('aria-current');
    });
  }

  try {
    if (dict) { html.lang = 'en'; aplicar(); }
  } finally {
    html.classList.remove('i18n-pending');
  }
  marcarSeletor();

  // Strings do JS. Frase com número no meio vira modelo: t('dos {n} agentes', { n: 12 }). A chave é
  // o modelo em pt; a suíte confere por varredura que todo T('...') literal tem tradução.
  function t(pt, vars) {
    var s = pt;
    // Valor null = o texto já está em inglês (descrição de skill de terceiro): fica como está, mas a
    // chave existe para a suíte saber que alguém olhou.
    if (dictJs && Object.prototype.hasOwnProperty.call(dictJs, pt)) s = dictJs[pt] == null ? pt : dictJs[pt];
    else if (lang === 'en' && LETRA.test(pt) && faltando.indexOf(pt) < 0) faltando.push(pt);
    if (vars) s = s.replace(/\{(\w+)\}/g, function (m, k) { return k in vars ? vars[k] : m; });
    return s;
  }

  window.__I18N__ = {
    lang: lang,
    t: t,
    missing: faltando,
    // Para a suíte: chaves do dicionário que nenhum texto da página pediu (tradução órfã).
    unused: function () {
      if (!dict) return [];
      return Object.keys(dict).concat(Object.keys(manter)).filter(function (k) { return !usadas[k]; });
    }
  };
})();
