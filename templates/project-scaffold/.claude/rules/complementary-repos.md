# Repositórios complementares — referência read-only (postura, opt-in)

Outros repositórios do usuário, registrados em `.claude/complementary-repos.psd1`, servem de
referência.

**O arquivo `.claude/complementary-repos.psd1` existe?**

- **Não** (default): nada a fazer. Não crie o arquivo; ele só nasce de `/complementary-repos add`.
- **Sim:** antes de consultar um repo do registro, **leia** `.claude/postures/complementary-repos.md`
  (ferramenta `Read`).

Valem mesmo sem ler a postura:

- **Read-only absoluto.** Nunca edite, crie ou apague nada num `Path` registrado ou no cache de clone.
  O hook `complementary-repo-guard` pede confirmação, mas não vê escrita por script ou com caminho em
  variável: a regra vale igual ali.
- **Nunca vendorizar.** Reimplemente no contexto local; não copie arquivo ou módulo inteiro.
- **Cite a origem** (repo + caminho) no código ou commit do que você adaptou.
