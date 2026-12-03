# InvTec 4.0 — estado após a homologação documental (2026-12-03)

Consolidação local. Os fatos de produção vêm dos registros da sessão de homologação de 2026-12-03; o Supabase não foi consultado de novo.

## 1. Homologado em produção

- Migrations `20261126100000` (M26), `20261127100000` (M27), `20261128100000` (M1) e `20261128110000` (M2) aplicadas e verificadas (`M2_verificar.sql`: `falhas_m2: []`).
- Edge Function `inventario-registrar-documento` **v3 ACTIVE**; chave pública `edge-2026-1` e secrets configurados.
- Documentos oficiais **gerados no servidor e assinados** (RSA-2048): relatório PDF, exportação JSON e pacote de análise TXT; download confere SHA-256 e tamanho.
- Aprovação interna do PDF (só o `RELATORIO_GERAL` é aprovável); a aprovação re-verifica a assinatura.
- RPC antiga de 9 argumentos removida; documento oficial sem assinatura barrado por constraint.
- Teste autenticado pós-M2: **10/10**. Dados institucionais preservados (11.446 patrimônios, 2.162 movimentações, campanha GETEC intacta).

## 2. Ressalvas

1. Recusa de **assinatura falsa na escrita pela RPC**: provada só localmente (em produção a chamada parou antes, no Storage).
2. **Não homologados:** `CADERNO_EVIDENCIAS` e o fluxo pela interface (Android/Windows); também scanner, offline em aparelho e evidências.
3. A campanha de homologação é permanente, sem conferência física (6 bens não encontrados) e com autoaprovação permitida: não valida o processo institucional.
4. A confiança depende de proteger a chave privada (quem implanta funções no projeto a alcança) e o dono do banco. A assinatura não garante que o desenho do PDF esteja correto.
5. Sem backup da plataforma (plano Free) e sem ambiente de teste do Supabase.
6. Rollbacks de M1, M27 e M26 não são mais seguros: há documentos oficiais emitidos.
7. O aviso "PENDENTE: o gerador oficial ainda não foi homologado" foi retirado da aba Documentos em 2026-12-03 (só texto). Instalações geradas antes disso ainda o exibem.
8. Comentários de cabeçalho em `index.ts` e nas migrations ainda dizem "não implantada/não aplicada" (mantidos para preservar bytes implantados e SHA-256).
9. O defeito do teste `supabase/tests/inventario_assinatura_diferencial_test.mjs` (a mutação `byte` podia não alterar o byte) foi corrigido em 2026-12-03.
10. Na v3 antes da M2, 11/13 testes autenticados; as 2 divergências foram analisadas e não são defeito (`__proto__` barrado pelo Cloudflare antes da função;
    chave publishable como Bearer recebe 403 do banco, não 401).
11. `supabase/manual/inventario_edge_v1_rollback/index.ts` é igual à versão **2 da plataforma** (anterior à assinatura). Com a M2 aplicada, voltar para ela deixa de emitir documentos oficiais.

## 3. Versionamento (desde `eabd962`)

As quatro migrations M26–M2, `assinatura.ts`, `index.ts`, `ttf.ts`, `LICENSE-roboto.txt` e os rollbacks `supabase/manual/inventario_*_rollback*.sql` já estavam versionados.
O restante foi organizado em três commits na `main`:

| Commit | Conteúdo |
|---|---|
| 1. Servidor e geração documental | `supabase/functions/inventario-registrar-documento/{fonte_roboto,pdf_oficial}.ts`, `supabase/tools/gerar_fonte_roboto.mjs`, testes de autenticidade e diferencial RSA |
| 2. Implantação e documentação | `supabase/manual/implantacao/`, runbook e verificações, rollback da função, `docs/inventario-*.md`, `.gitignore` |
| 3. Aplicativo e Dashboard | `lib/`, `test/`, `pubspec.yaml`, migration e documento do Dashboard |

A correspondência entre o código local da função e a v3 publicada foi inferida por datas (arquivos sem alteração desde 2026-12-01; deploy em 2026-12-02), não por comparação com o Supabase.

Verificação local em 2026-12-03, antes dos commits: `flutter analyze` sem problemas; `flutter test` **2.939 aprovados, 10 pulados, 0 falhas**.
Suítes SQL em PostgreSQL 17 local descartável: autenticidade 157/0, assinatura RSA 16/0, diferencial 5/0 (cinco execuções), rollback de assinatura 25/0,
rollback de autenticidade 17/0, integridade do resultado 238/0, migração de integridade 34/0. As demais suítes de `supabase/tests/` não foram reexecutadas.

## 4. Higiene antes do commit

- Fora do Git por regra: `.env*`, `env/*.env`, `android/key.properties`, keystores, `certs/`, `dist/`, `local_test_data/`, `supabase/notas_internas/`, `*_preverificacao.sql`, `supabase/.temp/` e agora `**/supabase/.temp/`.
- Fora do repositório (manter fora): `%USERPROFILE%\invtec_chaves` (chave privada) e `%USERPROFILE%\invtec_backups` (scripts autenticados, resultados, backup da função).
- `supabase/manual/implantacao/.gitattributes` fixa LF: os SHA-256 dos LEIA-ME dependem disso.
- Os documentos citam o identificador do projeto Supabase, o ID da campanha de homologação e totais do acervo. Não são segredos, mas são informação institucional:
  em 2026-12-03 o repositório no GitHub estava **público** e o push foi retido até ele ser tornado privado.

## 5. Próximas tarefas

Qualquer registro novo em produção é **permanente** e exige autorização específica.

### 5.1 `CADERNO_EVIDENCIAS`
1. Local: gerar o caderno pelo app em teste e confirmar que passa nas checagens da função (PDF, `%%EOF`, marca `invtec-resultado:<hash>`).
2. Local: recusas (não-PDF, truncado, sem marca, marca de outro resultado, sem permissão) sem criar registro.
3. Medir o tamanho de um caderno com muitas fotos contra os limites reais (a função aceita até 150 MB; memória da Edge hospedada é bem mais restrita).
4. Produção, com autorização, na campanha de homologação: enviar uma vez; esperar `NAO_CERTIFICADO`, integridade confirmada, sem botão de aprovar; repetir (`repetida=true`); baixar e conferir SHA-256.

### 5.2 Interface Android e Windows
1. Conferir na interface que a aba Documentos não exibe mais o aviso "PENDENTE" (ressalva 7).
2. Depois do commit: definir a versão (hoje `1.5.0+17`) e gerar builds. No Android, atenção à assinatura: um APK de release não atualiza por cima de uma instalação assinada com chave de debug.
3. Sem novas escritas (campanha de homologação): login por perfil; integridade; "Gerar" PDF/JSON/TXT deve devolver "já existia"; baixar, salvar pelo seletor do sistema, abrir e conferir hash; situação documental e versões.
4. Permissões: perfil de consulta sem ações; mensagens sem rede, sessão expirada e salvamento cancelado.
5. Exportações locais: PDF rascunho, caderno, CSV, JSON, XLSX e prompt, claramente marcados como não oficiais.
6. Com campanha de teste nova (autorização): finalizar → gerar → devolver → nova revisão → submeter → aprovar com outro usuário.
7. Aparelho físico: scanner, fila offline, fechar o app com leituras pendentes, evidências com foto.

### 5.3 Pendências administrativas
- Guardar a chave privada em cofre e então remover a cópia local.
- Definir rotina de backup externo (plano Free).
- Tornar o repositório privado e avaliar o que já está público no histórico.
