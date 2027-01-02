# Checklist de repertório do revisor

> Um revisor `fresh-context` do **mesmo modelo** não vê o que aquele modelo não vê: contexto novo troca a
> *memória*, não o *repertório*. Este arquivo é repertório que **não veio do modelo**. Leia antes de revisar.

## A regra de elevação — leia antes dos itens

**Falha silenciosa é divergência, mesmo quando o contrato não menciona a entrada.** Silenciosa =
dado descartado, truncado ou ignorado **sem erro e sem mensagem**, com código de saída de sucesso.

A pergunta não é *"o contrato pede isso?"* — é **"se isso acontecer em produção, alguém descobre?"**
Se a resposta é não, é `[FALHA]`, e o mínimo aceitável é falhar alto (erro claro), não acertar.

**E o escopo da mudança não é o escopo da revisão.** Defeito que você observou e que *preexiste* à
mudança sob revisão é `[FALHA]` com a nota "preexiste a esta mudança" — não `[n/v]`. Adiar é decisão
legítima de quem decide; `[n/v]` a toma sozinho e em silêncio, e o defeito sai da revisão sem que
ninguém tenha escolhido nada.

Achar não basta: testar a entrada, ver que ela some em silêncio com exit 0 e marcar `[n/v]` porque o
contrato não fala dela dá o mesmo resultado que não ter visto.

## Como usar

O revisor **lê este arquivo antes de revisar** e responde item por item **com execução**, não com
leitura de código. Item que você não conseguiu executar é `NÃO VERIFICADO` — nunca `ok`.

Formato da resposta — **o ID do item vem antes da descrição**, sempre:

```text
[ok]    IO-01  entrada com delimitador ';'  -> testado, 3 colunas detectadas
[FALHA] IO-02  arquivo em latin-1           -> UnicodeDecodeError sem tratamento (repro: ...)
[n/v]   EC-03  duas execuções simultâneas   -> não há caminho concorrente neste código
```

O ID não é enfeite: é o que permite perguntar, depois de N revisões, **qual item comprou achado e
qual não comprou** — ver §*Quando um item sai* no fim do arquivo. Achado que não cai em item nenhum
sai como `[FALHA] —` (travessão no lugar do ID); ele é o candidato natural a **virar** item novo.

### Como executar: bateria única — não um caso por vez

Levante **todas** as hipóteses antes de executar qualquer uma. Depois escreva **um único
script** que exercita todas de uma vez — cada caso no seu próprio `try/except`, imprimindo
`NOME | VEREDITO | evidência`, para que um caso que exploda não aborte os outros. Rode **uma
vez** e leia a saída inteira.

**Não há teto de quantas hipóteses levantar.** A instrução é sobre a *forma*, não sobre o
volume: teto numérico corta hipótese, e hipótese é o que compra check.

O custo de uma revisão está nas **idas e voltas**: cada chamada de ferramenta reenvia o contexto
acumulado. E o custo total **não é o custo do revisor**: revisão que acha mais gera correção maior.

**Este checklist é do projeto, não do framework.** Ele nasce genérico; quem o mantém é quem
descobre um ponto cego novo. Achou um defeito que passou por uma revisão? **A correção não termina
no código — termina com uma linha nova aqui.** É o único mecanismo do ciclo que acumula repertório
entre features.

**E a manutenção tem os dois sentidos.** Item entra por achado; **sai** por não comprar mais achado
nenhum — ver §*Quando um item sai*. Sem a saída, todo achado do projeto vira imposto permanente
cobrado de toda revisão futura.

---

## I/O de dados (arquivos, parsing, serialização)

- [ ] `IO-01` **Delimitador** não-padrão (`;`, `\t`, `|`) — detectado ou documentado como não-suportado?
- [ ] `IO-02` **Encoding** fora de UTF-8 (latin-1, cp1252) — erro legível, nunca traceback?
- [ ] `IO-03` **BOM** no início do arquivo — vaza para o nome do primeiro campo?
- [ ] `IO-04` **Quoting**: separador dentro de aspas, aspas escapadas, quebra de linha dentro do campo.
- [ ] `IO-05` **Linha vazia** (no meio e antes do EOF) — conta como registro?
- [ ] `IO-06` **Registro irregular**: menos/mais campos que o cabeçalho.
- [ ] `IO-07` **Arquivo degenerado**: 0 bytes, só cabeçalho, só uma linha.
- [ ] `IO-08` **Fim de linha** CRLF × LF.
- [ ] `IO-09` **Ordenação**: numérica vs lexicográfica (`"10" < "9"`) e data vs string.
- [ ] `IO-10` **Nulo × vazio × zero × `"NA"`** — o contrato distingue? O código distingue igual?

## Fronteira do sistema (CLI, API, entrada externa)

- [ ] `FR-01` **Exit code** ≠ 0 em erro; **stdout** limpo quando a saída é consumida por outro programa.
- [ ] `FR-02` **Traceback cru** nunca chega ao usuário.
- [ ] `FR-03` **Encoding do console** (Windows `cp1252`) — acento/emoji na saída derruba o processo?
- [ ] `FR-04` Caminho **inexistente**, caminho que é **diretório**, caminho **sem permissão**.
- [ ] `FR-05` Entrada vinda de **stdin/pipe** quando o contrato a menciona.

## Estado e concorrência

- [ ] `EC-01` **CWD**: o código escreve relativo ao diretório do processo? Quem garante qual é?
- [ ] `EC-02` Escrita **parcial** interrompida deixa arquivo válido ou corrompido?
- [ ] `EC-03` Duas execuções simultâneas sobre o mesmo destino.
- [ ] `EC-04` Operação **idempotente**: rodar duas vezes muda o resultado?

## Distribuição e consumo externo

> Só quando o artefato é **consumido de fora** — repositório público, pacote, template, imagem. As
> outras seções assumem "código que roda"; esta assume "coisa que um estranho clona e usa".

- [ ] `DI-01` **Licença**: existe arquivo? A API do host a **reconhece** (`gh api repos/<o>/<r>/license`)?
      Sem licença, o default legal é *todos os direitos reservados* — ninguém pode usar nem forkar.
- [ ] `DI-02` **O que o artefato NÃO licencia** está dito? (binário de terceiro que ele baixa, dado, marca)
- [ ] `DI-03` **Placeholder que virou mentira**: `<url-do-repo>`, `TODO`, `example.com`, caminho de exemplo.
      Algum deles um estranho copia, cola e falha?
- [ ] `DI-04` **Promessa cumprível por quem não é o autor**: servidor interno, branch privada, credencial,
      arquivo não versionado, variável de ambiente que só existe na sua máquina.
- [ ] `DI-05` **Histórico, não só a árvore de trabalho**: `git log --all -p` por segredo, token, IP e
      caminho de máquina pessoal. O `.gitignore` de hoje não fala sobre o commit de ontem.
- [ ] `DI-06` **Permissões e pinagem do CI**: `permissions:` mínimo, actions em versão suportada, nenhum
      secret exposto em log.
- [ ] `DI-07` **EOL e encoding dos arquivos novos** batem com as regras declaradas (`.gitattributes`)?
      Arquivo sem extensão costuma escapar de toda regra.

## O que o contrato não disse

> Onde a especificação cala, **alguém** decide — e quem decide é quem escreve o código, sem que
> ninguém tenha autorizado. Ausência de especificação vira restrição, e a restrição rejeita entrada
> que o contrato jamais proibiu.

- [ ] `CT-01` **Liste as decisões que o contrato deixou em aberto** — tipo de campo, ordem, limite, formato,
      *default*, o que fazer com o caso duplicado. Para cada uma: o código a fechou? Com que autoridade?
- [ ] `CT-02` Alguma dessas escolhas **rejeita entrada válida** segundo o contrato? Tipo mais estreito que o
      especificado (`int` num campo que o contrato só usa como chave) é a forma mais comum.
- [ ] `CT-03` O contrato **usa** um campo sem **tipar** — o código inferiu o tipo dos dados de exemplo?
      **Um exemplo não é uma especificação.**

Exemplo: o contrato usa `produto_id` como chave, o código fixa `INTEGER`, e a carga com SKU alfanumérico
é rejeitada inteira, em silêncio. A regra de elevação olha para o que **entra** e o contrato não previu;
esta seção, para o que o **implementador escolheu** quando a spec calou.

## O que a suíte verde não prova

- [ ] `SV-01` Existe cláusula do contrato **sem nenhum teste** que a cubra? (liste-as)
- [ ] `SV-02` Algum teste afirma apenas **o que o código faz** em vez do que o contrato pede?
- [ ] `SV-03` O teste **reprova** se você quebrar a linha que ele deveria proteger? (mute e confirme)
- [ ] `SV-04` Contagem de testes cresceu sem cobrir cláusula nova? (volume ≠ cobertura)
- [ ] `SV-05` **Algum comando saiu com 0 mas imprimiu `warning` / `deprecated` / `note`?** Exit code não é
      a saída — leia a saída. Verde com aviso é dívida com data de vencimento.

## Antes de aprovar

- [ ] Cada `[FALHA]` acima tem **reprodução executável** anexada.
- [ ] Cada `[n/v]` tem uma razão de **uma linha** — não é "não olhei".
- [ ] Se você não encontrou nada: diga **o que procurou**. "Aprovado" sem superfície declarada é
      indistinguível de não ter revisado.
- [ ] **A suíte não é a superfície.** "Rodei os testes e passaram" não responde à linha acima — é o
      trabalho de quem escreveu os testes, não o seu. Diga o que **você** leu e o que **você**
      executou além dela; se a suíte é mesmo o seu argumento, diga qual cláusula do contrato ela
      cobre. Suíte verde é **ausência de sinal, não sinal de ausência**: numa medição, **três de sete**
      revisores concluíram "não há defeito" porque ela passou.

> **Não duplica a seção `SV-`**: aquela olha para os testes; esta, para o que se pode concluir do verde.
>
> Esta seção **não tem ID** de propósito: ela não é repertório, é a forma da resposta. Nunca compra
> achado, então nunca é candidata a sair pela regra abaixo.

---

## Quando um item sai

Este arquivo **só cresce** — e crescer é o modo de falha dele. Cada item novo é lido por todo revisor
antes de toda revisão; um item que não compra achado é imposto cobrado em todas.

**O critério de saída não é o tamanho do arquivo**: cortar por volume corta o que funciona junto com o
que não funciona.

### O predicado (observável, e por isso é o ID que o torna possível)

Um item é **candidato a aposentadoria** quando, nas últimas **5 revisões em que foi aplicável**
(ou seja, ignorando os `[n/v]`), ele produziu **zero `[FALHA]`**.

Como contar — a resposta do revisor é transcrita na §*Revisão de repertório* do `BUILD_REPORT`, então
o histórico está no repositório e a agregação é um `grep`:

```powershell
# quantos [FALHA] cada item comprou, no histórico inteiro do projeto
Select-String -Path .claude/sdd/reports/*.md, .claude/sdd/archive/*/*.md -Pattern '^\[FALHA\]\s+(\S+)' |
  ForEach-Object { $_.Matches[0].Groups[1].Value } | Group-Object | Sort-Object Count -Descending
```

Item que não aparece na saída **e** já foi aplicável 5 vezes: candidato. Item que nunca foi aplicável
(só `[n/v]`) não é candidato por desuso — ele simplesmente **não é deste projeto**, e sai na hora, com
a razão "não há esse caminho aqui".

### O que fazer com o candidato

**Mova para §Aposentados, não apague.** Uma linha, com a contagem que o aposentou e a data. Aposentar
é hipótese sobre o futuro; apagar joga fora o motivo de tê-lo escrito.

**O que o traz de volta:** um achado real que ele teria pego. Aí ele volta para a seção de origem com
o ID **original** — IDs não são reciclados, nunca. Um `IO-04` aposentado deixa o `IO-04` reservado
para sempre; item novo pega o próximo número livre da seção.

### O que este instrumento NÃO mede — leia antes de confiar nele

Ele mede **item morto** (não acha nada). Ele **não** mede **item redundante** — o que acha só o que o
revisor acharia sem ele. Os dois se parecem no `grep` e são opostos: o redundante aparece com contagem
**alta**.

Separar exige um braço **sem** o checklist na mesma carga — isso é rodada de experimento, não revisão
de rotina, e custa como experimento. **Não aposente item por contagem alta**; a regra acima só
autoriza aposentar por contagem **zero**.

**E ele mede só o caminho que ESCREVE `BUILD_REPORT`.** O `grep` acima agrega a §*Revisão de
repertório*, que existe no artefato do ciclo SDD — e só ali. Uma revisão feita pelo `/review-diff` (que
devolve achados no chat) ou pelo `/doubt` (que devolve dúvidas) **não deixa rastro nenhum na
contagem**, por mais `[FALHA]` que tenha comprado. Consequência prática, e é a que morde: um item que
compra achado **só** nesses caminhos aparece com **zero** e seria aposentado por morto.

**Até haver onde transcrever fora do `BUILD_REPORT`, a contagem é uma amostra parcial**: confira os outros
caminhos antes de aposentar qualquer item.

## Aposentados

_(vazio — o primeiro item aposentado entra aqui com a contagem e a data que o aposentaram)_

| ID | Item | Aposentado em | Por quê |
|----|------|---------------|---------|
